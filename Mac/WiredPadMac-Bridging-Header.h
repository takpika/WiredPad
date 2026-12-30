#import <Foundation/Foundation.h>
#include <stdint.h>
#include "../DriverKitPrototype/DriverCalls.h"

uint32_t WiredPadCreateDisplay(uint32_t width, uint32_t height, uint32_t screenWidth, uint32_t screenHeight, uint32_t room, uint32_t logicalWidth, uint32_t logicalHeight, uint32_t refreshRate, uint32_t pixelsPerInch, uint32_t serial, BOOL hdr, BOOL wideColor);
BOOL WiredPadResizeDisplay(uint32_t width, uint32_t height, uint32_t logicalWidth, uint32_t logicalHeight, uint32_t refreshRate);
void WiredPadDestroyDisplay(void);
const char *WiredPadDisplayError(void);
const char *WiredPadCopyDisplayUUID(uint32_t displayID);
int WiredPadNativeBrightnessCapability(uint32_t displayID);
int WiredPadReplugDisplay(uint32_t displayID);
int WiredPadConnectUSB(uint16_t port);
const char *WiredPadUSBError(void);
NSString *WiredPadRunAsAdministrator(NSString *tool, NSArray<NSString *> *arguments, NSString *prompt, OSStatus *status);
NSData *WiredPadTouchReportDescriptor(void);
NSData *WiredPadPenReportDescriptor(void);
NSData *WiredPadTrackpadReportDescriptor(void);

/// WiredPad in the list in Users & Groups, for macOS 12.
BOOL WiredPadOpensAtLogin(void);
void WiredPadSetOpensAtLogin(BOOL on);

// IOKit's power source registration. IOPSKeys.h documents it; IOPowerSources.h leaves it out.
#include <IOKit/IOReturn.h>
#include <CoreFoundation/CoreFoundation.h>
typedef struct OpaqueIOPSPowerSourceID *IOPSPowerSourceID;
IOReturn IOPSCreatePowerSource(IOPSPowerSourceID *outPS);
IOReturn IOPSSetPowerSourceDetails(IOPSPowerSourceID whichPS, CFDictionaryRef details);
IOReturn IOPSReleasePowerSource(IOPSPowerSourceID whichPS);
