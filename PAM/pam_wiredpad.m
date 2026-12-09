// pam_wiredpad: sudo approved on the Mac and the iPad at once, by whichever answers first.
//
// The Mac's own pam_tid leaves it to SecurityAgent to ask, and SecurityAgent turns Touch ID off
// whenever anything captures the screen, which WiredPad always does. So this module asks
// LocalAuthentication itself, which has no such rule, for the same biometry policy pam_tid uses.
// That gives up a safeguard of macOS's, so it asks only where pam_tid could: in the login session
// of the user sudo authenticates, at the Mac, and not during remote Screen Sharing.
//
// With an iPad, it also sends a fresh random challenge, the user, and the command to the WiredPad
// app of the user sudo authenticates, over ~/.wiredpad/sudo.sock. The app has the iPad sign them
// with a key kept in its Secure Enclave, and the module checks the signature against the public
// key in /Library/WiredPad/keys/<user>.pub, which only root can change. There need be no such
// key: then only the Mac asks.
//
// Anything else, such as no answer within a minute or a bad signature, returns PAM_IGNORE, so the
// next method in the stack, pam_tid or the password, goes on as if this module were not there.

#import <Foundation/Foundation.h>
#import <LocalAuthentication/LocalAuthentication.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <bsm/audit.h>
#include <crt_externs.h>
#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <poll.h>
#include <pwd.h>
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/un.h>
#include <time.h>
#include <unistd.h>

#define KEY_DIRECTORY "/Library/WiredPad/keys"
#define TIMEOUT_SECONDS 60

static void tell(pam_handle_t *pamh, const char *text) {
    const struct pam_conv *conversation = NULL;
    if (pam_get_item(pamh, PAM_CONV, (const void **)&conversation) != PAM_SUCCESS || !conversation ||
        !conversation->conv) return;
    struct pam_message message = {PAM_TEXT_INFO, (char *)text};
    const struct pam_message *messages[] = {&message};
    struct pam_response *response = NULL;
    conversation->conv(1, messages, &response, conversation->appdata_ptr);
    if (response) {
        free(response->resp);
        free(response);
    }
}

static const char alphabet[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";

static char *base64(const UInt8 *bytes, size_t length) {
    char *text = calloc((length + 2) / 3 * 4 + 1, 1);
    if (!text) return NULL;
    char *out = text;
    for (size_t index = 0; index < length; index += 3) {
        UInt32 group = (UInt32)bytes[index] << 16;
        if (index + 1 < length) group |= (UInt32)bytes[index + 1] << 8;
        if (index + 2 < length) group |= bytes[index + 2];
        *out++ = alphabet[group >> 18 & 63];
        *out++ = alphabet[group >> 12 & 63];
        *out++ = index + 1 < length ? alphabet[group >> 6 & 63] : '=';
        *out++ = index + 2 < length ? alphabet[group & 63] : '=';
    }
    return text;
}

static CFDataRef copy_base64_decoded(const char *text) {
    CFMutableDataRef data = CFDataCreateMutable(NULL, 0);
    UInt32 group = 0;
    int bits = 0;
    for (const char *c = text; *c && *c != '='; c++) {
        const char *found = strchr(alphabet, *c);
        if (!found || !*c) {
            CFRelease(data);
            return NULL;
        }
        group = group << 6 | (UInt32)(found - alphabet);
        bits += 6;
        if (bits >= 8) {
            bits -= 8;
            UInt8 byte = (UInt8)(group >> bits);
            CFDataAppendBytes(data, &byte, 1);
        }
    }
    return data;
}

/// Whether `path` is root's and no one else can change it.
static int root_only(const char *path, int directory) {
    struct stat info;
    return lstat(path, &info) == 0 && info.st_uid == 0 && !(info.st_mode & (S_IWGRP | S_IWOTH)) &&
           (directory ? S_ISDIR(info.st_mode) : S_ISREG(info.st_mode));
}

/// The user's public key. It and every folder above it must be root's alone: anyone who could
/// rename one of them could put their own key in its place.
static SecKeyRef copy_public_key(const char *user) {
    char path[512];
    if (snprintf(path, sizeof(path), KEY_DIRECTORY "/%s.pub", user) >= (int)sizeof(path)) return NULL;
    if (!root_only("/", 1) || !root_only("/Library", 1) || !root_only("/Library/WiredPad", 1) ||
        !root_only(KEY_DIRECTORY, 1) || !root_only(path, 0)) return NULL;
    FILE *file = fopen(path, "r");
    if (!file) return NULL;
    char text[256] = {0};
    size_t length = fread(text, 1, sizeof(text) - 1, file);
    fclose(file);
    while (length > 0 && (text[length - 1] == '\n' || text[length - 1] == '\r' || text[length - 1] == ' ')) {
        text[--length] = 0;
    }
    CFDataRef raw = copy_base64_decoded(text);
    if (!raw) return NULL;
    const void *keys[] = {kSecAttrKeyType, kSecAttrKeyClass};
    const void *values[] = {kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeyClassPublic};
    CFDictionaryRef attributes = CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks,
                                                    &kCFTypeDictionaryValueCallBacks);
    SecKeyRef key = SecKeyCreateWithData(raw, attributes, NULL);
    CFRelease(attributes);
    CFRelease(raw);
    return key;
}

/// What sudo was asked to run, from its own arguments, on one line.
static void describe_command(char *buffer, size_t size) {
    buffer[0] = 0;
    int count = *_NSGetArgc();
    char **arguments = *_NSGetArgv();
    for (int index = 0; index < count && arguments[index]; index++) {
        if (index > 0) strlcat(buffer, " ", size);
        strlcat(buffer, arguments[index], size);
    }
    for (char *c = buffer; *c; c++) if (*c == '\n' || *c == '\r') *c = ' ';
}

static int write_all(int fd, const char *text) {
    size_t length = strlen(text), sent = 0;
    while (sent < length) {
        ssize_t result = write(fd, text + sent, length - sent);
        if (result <= 0) return -1;
        sent += (size_t)result;
    }
    return 0;
}

/// Whether someone is connected through macOS's Screen Sharing: its daemon runs only for a session.
static int remotely_controlled(void) {
    int capacity = proc_listallpids(NULL, 0) + 64;
    if (capacity <= 64) return 1;
    pid_t *processes = calloc((size_t)capacity, sizeof(pid_t));
    if (!processes) return 1;
    int count = proc_listallpids(processes, capacity * (int)sizeof(pid_t));
    int found = count <= 0;
    for (int index = 0; index < count && !found; index++) {
        char name[64] = {0};
        found = proc_name(processes[index], name, sizeof(name)) > 0 && strcmp(name, "screensharingd") == 0;
    }
    free(processes);
    return found;
}

/// Whether to ask for the Mac's Touch ID: not where pam_tid would not ask either, or where
/// macOS's rule about watched screens has a reason to stand. Called as root, to see every process.
static int mac_may_ask(pam_handle_t *pamh, const struct passwd *account) {
    const void *askpass = NULL;
    if (pam_get_data(pamh, "askpass-enabled", &askpass) == PAM_SUCCESS) return 0;
    // The login session must have the Mac's screen, so not SSH, and be the user's own: after su,
    // the finger on Touch ID would be someone else's.
    auditinfo_addr_t session = {0};
    if (getaudit_addr(&session, sizeof(session)) != 0 ||
        !(session.ai_flags & AU_SESSION_FLAG_HAS_GRAPHIC_ACCESS) ||
        session.ai_auid != account->pw_uid || getuid() != account->pw_uid || account->pw_uid == 0) {
        return 0;
    }
    return !remotely_controlled();
}

/// A context to ask for Touch ID with, or nil when it cannot ask now.
static LAContext *mac_context(void) {
    LAContext *context = [LAContext new];
    context.localizedFallbackTitle = @"";
    return [context canEvaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics error:NULL] ? context : nil;
}

/// What the Touch ID prompt says. Spaces are squeezed and both ends of a long command kept, so
/// a command cannot push what it really does out of sight.
static NSString *mac_reason(const char *command) {
    NSString *text = [[NSString alloc] initWithBytes:command length:strlen(command)
                                            encoding:NSUTF8StringEncoding] ?: @"sudo";
    NSArray<NSString *> *words = [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    text = [[words filteredArrayUsingPredicate:[NSPredicate predicateWithFormat:@"length > 0"]] componentsJoinedByString:@" "];
    const NSUInteger kept = 90;
    if (text.length > kept * 2 + 1) {
        text = [NSString stringWithFormat:@"%@…%@", [text substringToIndex:kept], [text substringFromIndex:text.length - kept]];
    }
    const char *language = getenv("LANG");
    return [(language && strncmp(language, "ja", 2) == 0 ? @"sudoで実行します: " : @"Run with sudo: ") stringByAppendingString:text];
}

/// Asks for Touch ID and returns the pipe the answer arrives on: 'Y', 'C' when the user
/// cancelled, or 'N'. The reply may come after this module has given up, so it owns the write end.
static int ask_mac(LAContext *context, NSString *reason) {
    int ends[2];
    if (pipe(ends) != 0) return -1;
    fcntl(ends[0], F_SETFD, FD_CLOEXEC);
    fcntl(ends[1], F_SETFD, FD_CLOEXEC);
    fcntl(ends[1], F_SETNOSIGPIPE, 1);
    int writeEnd = ends[1];
    [context evaluatePolicy:LAPolicyDeviceOwnerAuthenticationWithBiometrics localizedReason:reason
                      reply:^(BOOL success, NSError *error) {
        char answer = success ? 'Y' : error.code == LAErrorUserCancel ? 'C' : 'N';
        (void)write(writeEnd, &answer, 1);
        close(writeEnd);
    }];
    return ends[0];
}

/// Sends the iPad's request through the WiredPad app and returns the connection to read its
/// answer from, or -1.
static int ask_ipad(const struct passwd *account, const char *user, const char *command, const UInt8 *challenge) {
    int fd = socket(AF_UNIX, SOCK_STREAM, 0);
    if (fd < 0) return -1;
    fcntl(fd, F_SETFD, FD_CLOEXEC);
    struct sockaddr_un address = {.sun_family = AF_UNIX};
    int noSignal = 1;
    setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &noSignal, sizeof(noSignal));
    char *encoded = NULL;
    char request[2048];
    if (snprintf(address.sun_path, sizeof(address.sun_path), "%s/.wiredpad/sudo.sock",
                 account->pw_dir) >= (int)sizeof(address.sun_path) ||
        connect(fd, (struct sockaddr *)&address, sizeof(address)) != 0 ||
        !(encoded = base64(challenge, 32))) {
        close(fd);
        return -1;
    }
    int written = snprintf(request, sizeof(request), "WPSUDO2\n%s\n%s\n%s\n", encoded, user, command);
    free(encoded);
    if (written >= (int)sizeof(request) || write_all(fd, request) != 0) {
        close(fd);
        return -1;
    }
    return fd;
}

/// Whether `encoded` signs the same bytes the app had signed: a label, the user, the command,
/// then the challenge.
static int signature_valid(SecKeyRef key, const char *encoded, const char *user, const char *command,
                           const UInt8 *challenge) {
    CFDataRef signature = copy_base64_decoded(encoded);
    if (!signature) return 0;
    char header[1200];
    int headerLength = snprintf(header, sizeof(header), "WiredPad sudo v1\n%s\n%s\n", user, command);
    CFMutableDataRef message = CFDataCreateMutable(NULL, 0);
    int valid = 0;
    if (headerLength > 0 && headerLength < (int)sizeof(header)) {
        CFDataAppendBytes(message, (const UInt8 *)header, headerLength);
        CFDataAppendBytes(message, challenge, 32);
        valid = SecKeyVerifySignature(key, kSecKeyAlgorithmECDSASignatureMessageX962SHA256, message, signature, NULL);
    }
    CFRelease(message);
    CFRelease(signature);
    return valid;
}

/// Reads what the app sent. Returns 1 for a good signature; closes the connection and sets it to
/// -1 when no answer will come. A "WAIT" line comes first, with what to show while the iPad
/// asks, then the answer.
static int read_ipad(pam_handle_t *pamh, int *fd, char *buffer, size_t size, size_t *filled, SecKeyRef key,
                     const char *user, const char *command, const UInt8 *challenge) {
    ssize_t received = read(*fd, buffer + *filled, size - 1 - *filled);
    if (received < 0 && errno == EINTR) return 0;
    if (received > 0) *filled += (size_t)received;
    int valid = 0, finished = received <= 0;
    char *newline;
    while (!finished && (newline = memchr(buffer, '\n', *filled))) {
        *newline = 0;
        if (strncmp(buffer, "WAIT ", 5) == 0) {
            tell(pamh, buffer + 5);
        } else {
            valid = strncmp(buffer, "OK ", 3) == 0 && signature_valid(key, buffer + 3, user, command, challenge);
            finished = 1;
        }
        size_t used = (size_t)(newline + 1 - buffer);
        memmove(buffer, newline + 1, *filled - used);
        *filled -= used;
    }
    if (finished || *filled == size - 1) {
        close(*fd);
        *fd = -1;
    }
    return valid;
}

static int authenticate(pam_handle_t *pamh, const char *user, const struct passwd *account) {
    char command[1024];
    describe_command(command, sizeof(command));
    UInt8 challenge[32];
    arc4random_buf(challenge, sizeof(challenge));

    int macMayAsk = mac_may_ask(pamh, account);
    // First, as root: the app answers only root.
    SecKeyRef key = copy_public_key(user);
    int ipad = key ? ask_ipad(account, user, command, challenge) : -1;

    // Touch ID goes by the caller's effective user, and root has no fingers enrolled.
    uid_t root = geteuid();
    int asUser = macMayAsk && seteuid(account->pw_uid) == 0;
    LAContext *context = asUser ? mac_context() : nil;
    int mac = context ? ask_mac(context, mac_reason(command)) : -1;

    int result = PAM_IGNORE;
    char buffer[512];
    size_t filled = 0;
    time_t deadline = time(NULL) + TIMEOUT_SECONDS;
    while (result == PAM_IGNORE && (mac >= 0 || ipad >= 0)) {
        struct pollfd waits[2] = {{.fd = mac, .events = POLLIN}, {.fd = ipad, .events = POLLIN}};
        time_t left = deadline - time(NULL);
        if (left <= 0) break;
        int ready = poll(waits, 2, (int)left * 1000);
        if (ready < 0 && errno != EINTR) break;
        if (ready <= 0) continue;
        if (mac >= 0 && waits[0].revents) {
            char answer = 0;
            ssize_t received = read(mac, &answer, 1);
            if (received < 0 && errno == EINTR) continue;
            close(mac);
            mac = -1;
            if (answer == 'Y') result = PAM_SUCCESS;
            // Cancelling is an answer: the iPad should not go on asking.
            if (answer == 'C') break;
        }
        if (result == PAM_IGNORE && ipad >= 0 && waits[1].revents &&
            read_ipad(pamh, &ipad, buffer, sizeof(buffer), &filled, key, user, command, challenge)) {
            result = PAM_SUCCESS;
        }
    }

    // Takes down the prompt still up: the app sees the closed connection and cancels the iPad's.
    [context invalidate];
    if (mac >= 0) close(mac);
    if (ipad >= 0) close(ipad);
    if (key) CFRelease(key);
    if (asUser && seteuid(root) != 0) return PAM_SYSTEM_ERR;
    return result;
}

PAM_EXTERN int pam_sm_authenticate(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)flags; (void)argc; (void)argv;
    const char *user = NULL;
    if (pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || !user || strchr(user, '/') || strchr(user, '\n')) {
        return PAM_IGNORE;
    }
    struct passwd *account = getpwnam(user);
    if (!account || !account->pw_dir) return PAM_IGNORE;
    @autoreleasepool {
        return authenticate(pamh, user, account);
    }
}

PAM_EXTERN int pam_sm_setcred(pam_handle_t *pamh, int flags, int argc, const char **argv) {
    (void)pamh; (void)flags; (void)argc; (void)argv;
    return PAM_SUCCESS;
}
