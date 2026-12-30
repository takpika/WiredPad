#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#import "WiredPadMac-Bridging-Header.h"

// Opening WiredPad at login on macOS 12, which has no SMAppService. In C, since the constants for
// the ends of the list are small numbers in place of items, and Swift retains them.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/// The list, and WiredPad's item in it if there is one. The caller releases both.
static LSSharedFileListRef copyList(LSSharedFileListItemRef *found) {
    *found = NULL;
    LSSharedFileListRef list = LSSharedFileListCreate(NULL, kLSSharedFileListSessionLoginItems, NULL);
    if (!list) return NULL;
    NSArray *items = CFBridgingRelease(LSSharedFileListCopySnapshot(list, NULL));
    for (id item in items) {
        LSSharedFileListItemRef reference = (__bridge LSSharedFileListItemRef)item;
        NSURL *url = CFBridgingRelease(LSSharedFileListItemCopyResolvedURL(
            reference, kLSSharedFileListNoUserInteraction | kLSSharedFileListDoNotMountVolumes, NULL));
        if ([url.URLByStandardizingPath isEqual:NSBundle.mainBundle.bundleURL.URLByStandardizingPath]) {
            *found = (LSSharedFileListItemRef)CFRetain(reference);
            break;
        }
    }
    return list;
}

BOOL WiredPadOpensAtLogin(void) {
    LSSharedFileListItemRef item;
    LSSharedFileListRef list = copyList(&item);
    BOOL on = item != NULL;
    if (item) CFRelease(item);
    if (list) CFRelease(list);
    return on;
}

void WiredPadSetOpensAtLogin(BOOL on) {
    LSSharedFileListItemRef item;
    LSSharedFileListRef list = copyList(&item);
    if (list && on && !item) {
        item = LSSharedFileListInsertItemURL(list, kLSSharedFileListItemLast, NULL, NULL,
                                             (__bridge CFURLRef)NSBundle.mainBundle.bundleURL, NULL, NULL);
    } else if (list && !on && item) {
        LSSharedFileListItemRemove(list, item);
    }
    if (item) CFRelease(item);
    if (list) CFRelease(list);
}

#pragma clang diagnostic pop
