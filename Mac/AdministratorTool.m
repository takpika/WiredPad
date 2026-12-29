#import <Foundation/Foundation.h>
#import <Security/Security.h>

// Runs a tool as root after macOS asks for an administrator's password, naming this app, and
// waits for it. Returns what the tool wrote, or nil with the reason in `status`, which is
// errAuthorizationCanceled when the user turned it down.
NSString *WiredPadRunAsAdministrator(NSString *tool, NSArray<NSString *> *arguments, NSString *prompt, OSStatus *status) {
    AuthorizationRef authorization = NULL;
    *status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment, kAuthorizationFlagDefaults, &authorization);
    if (*status != errAuthorizationSuccess) return nil;

    const char *path = tool.fileSystemRepresentation;
    AuthorizationItem right = { kAuthorizationRightExecute, strlen(path), (void *)path, 0 };
    AuthorizationRights rights = { 1, &right };
    const char *text = prompt.UTF8String;
    AuthorizationItem shown = { kAuthorizationEnvironmentPrompt, strlen(text), (void *)text, 0 };
    AuthorizationEnvironment environment = { 1, &shown };
    *status = AuthorizationCopyRights(authorization, &rights, &environment, kAuthorizationFlagInteractionAllowed
                                      | kAuthorizationFlagPreAuthorize | kAuthorizationFlagExtendRights, NULL);
    NSMutableData *output = nil;
    if (*status == errAuthorizationSuccess) {
        char *list[arguments.count + 1];
        for (NSUInteger index = 0; index < arguments.count; index++) list[index] = (char *)arguments[index].UTF8String;
        list[arguments.count] = NULL;
        FILE *pipe = NULL;
        // Deprecated in favor of a privileged helper that stays installed, which one copy does not need.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        *status = AuthorizationExecuteWithPrivileges(authorization, path, kAuthorizationFlagDefaults, list, &pipe);
#pragma clang diagnostic pop
        if (*status == errAuthorizationSuccess) {
            output = [NSMutableData data];
            char buffer[1024];
            size_t count;
            while ((count = fread(buffer, 1, sizeof buffer, pipe)) > 0) [output appendBytes:buffer length:count];
            fclose(pipe);
        }
    }
    AuthorizationFree(authorization, kAuthorizationFlagDestroyRights);
    return output ? [[NSString alloc] initWithData:output encoding:NSUTF8StringEncoding] ?: @"" : nil;
}
