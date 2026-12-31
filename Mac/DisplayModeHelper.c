#include <CoreGraphics/CoreGraphics.h>
#include <CoreFoundation/CoreFoundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <stdbool.h>
#include <unistd.h>

int main(int argc, char **argv) {
    if (argc != 6) return 2;
    CGDirectDisplayID display = (CGDirectDisplayID)strtoul(argv[1], NULL, 10);
    size_t width = (size_t)strtoul(argv[2], NULL, 10);
    size_t height = (size_t)strtoul(argv[3], NULL, 10);
    size_t logicalWidth = (size_t)strtoul(argv[4], NULL, 10);
    size_t logicalHeight = (size_t)strtoul(argv[5], NULL, 10);
    CFStringRef key = kCGDisplayShowDuplicateLowResolutionModes;
    CFBooleanRef value = kCFBooleanTrue;
    CFDictionaryRef options = CFDictionaryCreate(NULL, (const void **)&key, (const void **)&value,
                                                 1, &kCFTypeDictionaryKeyCallBacks,
                                                 &kCFTypeDictionaryValueCallBacks);
    // macOS 12 waits for itself forever if the question below is a program's first about displays.
    CGMainDisplayID();
    // A display that has just appeared has no size until macOS has looked up what it saved for
    // these displays together. Until then, macOS 10.15 saves in the place of what it has for the
    // Mac's own displays alone, which would lose their resolution when this one goes, and macOS 11
    // loses this display's place and mirroring.
    if (__builtin_available(macOS 12, *)) {
    } else {
        for (int i = 0; i < 60 && CGDisplayBounds(display).size.width <= 1; ++i) usleep(50000);
    }
    // While it mirrors another display, macOS gives it a resolution to go with that one's. With
    // any other, macOS would not mirror again when the display is gone and comes back.
    if (CGDisplayMirrorsDisplay(display) != kCGNullDirectDisplay) {
        printf("mirror\n");
        return 0;
    }
    for (int attempt = 0; attempt < 30; ++attempt) {
        CFArrayRef modes = CGDisplayCopyAllDisplayModes(display, options);
        if (modes) {
            for (int pass = 0; pass < 2; ++pass) {
                for (CFIndex i = 0; i < CFArrayGetCount(modes); ++i) {
                    CGDisplayModeRef mode = (CGDisplayModeRef)CFArrayGetValueAtIndex(modes, i);
                    if (CGDisplayModeGetPixelWidth(mode) != width ||
                        CGDisplayModeGetPixelHeight(mode) != height) continue;
                    bool hidpi = CGDisplayModeGetWidth(mode) == logicalWidth &&
                                 CGDisplayModeGetHeight(mode) == logicalHeight;
                    bool native = CGDisplayModeGetWidth(mode) == width &&
                                  CGDisplayModeGetHeight(mode) == height;
                    if ((pass == 0 && !hidpi) || (pass == 1 && !native)) continue;
                    CGDisplayConfigRef config = NULL;
                    if (CGBeginDisplayConfiguration(&config) != kCGErrorSuccess) continue;
                    CGError configured = CGConfigureDisplayWithDisplayMode(config, display, mode, NULL);
                    // For good, as in System Settings: macOS then has the mirroring and the
                    // arrangement at this size, for when the display is gone and comes back.
                    CGError completed = configured == kCGErrorSuccess
                        ? CGCompleteDisplayConfiguration(config, kCGConfigurePermanently)
                        : CGCancelDisplayConfiguration(config);
                    if (configured == kCGErrorSuccess && completed == kCGErrorSuccess) {
                        printf("%s\n", CGDisplayModeGetWidth(mode) < width ? "hidpi" : "native");
                        CFRelease(modes);
                        CFRelease(options);
                        return 0;
                    }
                }
            }
            CFRelease(modes);
        }
        usleep(100000);
    }
    CFRelease(options);
    fprintf(stderr, "No native-pixel display mode found\n");
    return 1;
}
