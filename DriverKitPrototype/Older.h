#ifndef WiredPadOlder_h
#define WiredPadOlder_h

#include <DriverKit/IOService.h>
#include <DriverKit/IOUserClient.h>

// What DriverKit got after macOS 10.15, under the names its library exports. Linked weakly, each is
// null on a macOS that does not have it.
extern "C" {
/// `IOUserClient::CopyClientEntitlements`, from macOS 12, where it is there but tells nothing.
extern kern_return_t copyClientEntitlements(IOUserClient *client, OSDictionary **entitlements,
                                            OSDispatchMethod supermethod)
    __asm__("__ZN12IOUserClient22CopyClientEntitlementsEPP12OSDictionaryPFiP15OSMetaClassBase5IORPCE")
    __attribute__((weak_import));
/// `IOService::Terminate`, from macOS 11.
extern kern_return_t terminate(IOService *service, uint64_t options, OSDispatchMethod supermethod)
    __asm__("__ZN9IOService9TerminateEyPFiP15OSMetaClassBase5IORPCE") __attribute__((weak_import));
}

#endif
