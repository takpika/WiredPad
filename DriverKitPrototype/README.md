# WiredPad touch driver

This HIDDriverKit event service matches the WiredPad virtual ten-contact touchscreen (vendor ID 22352, product ID 1). It converts 62-byte reports to native digitizer touch events and associates the service with the virtual display's ID and UUID.

It also matches the WiredPad Pencil (product ID 3) and the WiredPad Trackpad (product ID 4). The Mac app works out the trackpad's gestures and sends one report for each step; the driver turns them into the events macOS's own trackpads produce. Numbers are little-endian, and the lengths include the report ID.

| Report | Bytes | Contents | Event |
| --- | --- | --- | --- |
| 4 | 6 | buttons, x and y as 16-bit counts | relative pointer |
| 5 | 11 | phase, momentum phase, x and y in 16.16 fixed point | scroll |
| 6 | 6 | phase, amount in 16.16 fixed point | magnify |
| 7 | 11 | phase, direction (1 sideways, 2 up and down), progress and leaving speed in 16.16 fixed point | Dock swipe |

macOS ignores an up or down swipe whose first report has no progress, and takes back every swipe whose end does not carry a speed, even if that speed is zero.

The source compiled with the macOS 27.2 DriverKit SDK and worked in one signed development setup. You must request your own DriverKit, HID EventService, and Transport HID entitlements from Apple. The host app also needs HID Virtual Device and System Extension entitlements. The checked-in entitlement files describe the capabilities but do not grant them. See [Apple's DriverKit entitlement process](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development).

`build-bundled-app.sh` builds the driver and Mac host using the signing values described in the top-level [README](../README.md), embeds the driver in the app, and verifies the final signature. The default Xcode projects support unsigned compile checks only.
