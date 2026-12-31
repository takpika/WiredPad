<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

<h1 align="center">WiredPad</h1>

<p align="center"><b>English</b> | <a href="README.ja.md">日本語</a></p>

<p align="center"><a href="https://apps.apple.com/app/wiredpad/id6852442142"><img src="https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/en-us?size=250x83" height="54" alt="Download on the App Store"></a></p>

<p align="center"><a href="https://github.com/takpika/WiredPad/releases/latest"><b>Download WiredPad for Mac</b></a><br>You need both: the app on the iPad or iPhone, and the free app on the Mac.</p>

WiredPad turns an iPad or iPhone, connected by USB or Wi‑Fi, into another screen for your Mac. It shows a [keyboard and trackpad](#keyboard-and-trackpad) under the Mac's screen, passes Apple Pencil on, plays the [Mac's sound](#sound), and connects from another network once paired. It runs on macOS 10.15 and later.

On macOS 27 it is a touch screen as well. macOS 27 can deliver direct touches from a touch screen to AppKit apps, so your fingers on the iPad reach Mac apps as native multi-touch, up to ten contacts at once, not as mouse clicks. Touch turns on by itself when you update the Mac to macOS 27. Below, “iPad” means an iPhone as well, unless one of them is named on purpose.

<p align="center"><img src="docs/images/en-touch.jpg" width="800" alt="An iPad showing a Mac's screen, with two fingers turning a photo"></p>

WiredPad creates a virtual Mac display at the iPad's native resolution and streams it to the iPad with hardware HEVC or H.264. The display follows the iPad: turn it to portrait, or resize the app's window, and the Mac display takes the new size. A DriverKit extension sends back what you do on the keyboard, the trackpad, and with the Pencil, and on macOS 27 your touches, as a digitizer attached to that display. The iPad's volume buttons also work as Mac volume keys.

## Download

Get the Mac app from [Releases](https://github.com/takpika/WiredPad/releases/latest). It is signed with Developer ID and notarized by Apple. Open the disk image, drag WiredPadMac to Applications, and open it; the first-run setup walks you through the [permissions](#permissions). It needs macOS 10.15 or later on a Mac with Intel, or macOS 11.3 or later on one with Apple silicon.

The iPad and iPhone app is on the [App Store](https://apps.apple.com/app/wiredpad/id6852442142). It needs iPadOS 15 or iOS 15, or later. The two apps need not have the same version, but new features need the new version on both sides.

It has been run on one Mac, with macOS 27.2 and the 27.4 beta, and an iPad (8th generation) with iPadOS 26. A real iPhone has only been connected briefly and sent the picture; touch and the rest have not been checked there. The rest has been tested in virtual machines with a stand-in for the iPad: macOS 12.0.1, 12.6, 13.7.8, 26.7.5, and 27.3.1 on Apple silicon, and macOS 10.15.7 and 11.7.11 on Intel. Other devices and OS versions, among them iPadOS and iOS 15 and 16, have not been tested.

## Permissions

WiredPad asks only for what your version of macOS needs. After you update macOS, what you allowed before still counts, and only what is new is asked for.

| macOS | What works | Permissions |
| --- | --- | --- |
| 10.15–14 | Screen, keyboard, trackpad, Apple Pencil, volume buttons | WiredPad's driver and Screen Recording |
| 15–26 | The same | Also Local Network, for Wi‑Fi only |
| 27 and later | The same, and touch | The same as on 15–26 |

Bluetooth is optional and makes switching between Wi‑Fi links quicker. [Sound](#sound) needs more on older versions of macOS. sudo with Touch ID needs macOS 14 or later.

## What works

- Up to ten native AppKit direct touches on the virtual display, on macOS 27 and later.
- USB video with VideoToolbox hardware encoding and decoding, HiDPI, and the iPad's reported display refresh rate.
- Mac volume control using the iPad's physical volume buttons.
- The iPad as a sound output of the Mac.
- USB first, plus one network path standing by: wired LAN, Wi‑Fi (through the router) or AWDL (Apple peer-to-peer Wi‑Fi). Each link is checked every 100 ms, and the session uses the best one that responds well. Wi‑Fi and AWDL have no fixed order: now and then (every 2 minutes while on AWDL), and whenever the path in use becomes much slower than usual, the Mac tries the other one for 10 seconds and keeps the steadier one. Because AWDL slows the Wi‑Fi network while it runs, Wi‑Fi is judged only by measurements taken while AWDL is off. If Bluetooth is allowed, the iPad tells the Mac over it when it joins or leaves its Wi‑Fi network, so the Mac switches paths at once; the links themselves stay encrypted as before. Wi‑Fi Aware is only on the iPad side for now, for future hosts other than a Mac: macOS has no Wi‑Fi Aware API, and the iPad needs the Wi‑Fi Aware entitlement and supporting hardware. While USB is connected, a Wi‑Fi link stands by alongside it, carrying only link checks, not the video, so unplugging or plugging in the cable switches over without dropping frames.
- Pairing: an iPad connected by USB pairs automatically. For Wi‑Fi only, choose the iPad under **Nearby Devices** in the menu bar and confirm the same six-digit code on both devices.
- Works from other networks, once paired: open the app away from home and it connects to the Mac by itself. The iPad cannot be found from there, since Bonjour stays within one network, so the iPad calls the Mac instead, at the addresses the Mac gave it the last time they were connected. This needs a network that leads from the iPad to the Mac, such as a VPN both are on (Tailscale, for example) or a router between two networks in the same building, and a Mac that is awake. The Mac takes calls on port 41028, over UDP, or over TCP where UDP does not get through. The bit rate follows what the path carries, from 1 Mbps up to where more would hardly show, and the session moves to a nearby path as soon as there is one. A moving picture can take all of that, which over a phone line at 20 Mbps is about 150 MB a minute. A name or an address of your own can be added under **Paired Macs** on the iPad.
- Automatic video reconnection after locking the iPad or unplugging and reconnecting USB.
- SSH approved with Touch ID or Face ID on the iPad. On macOS 14 and later, sudo as well, or with this Mac's Touch ID even while WiredPad streams. For sudo, the settings copy a command to paste into Terminal; it puts a PAM module first in `/etc/pam.d/sudo_local`, and a second command takes it out. macOS lets only a terminal's sudo change `/etc/pam.d`, not the app. `sudo PAM/install.sh [uninstall]` from the source folder does the same. The Mac needs no keys. For the iPad, choose **Set Up** under **SSH and sudo** in Diagnostics & Settings; the iPad makes P-256 keys for this Mac in its Secure Enclave after you confirm there, and every later use asks again. **Use for SSH** points the `IdentityAgent` lines in `~/.ssh/config` at WiredPad's agent (`~/.wiredpad/agent.sock`), which offers the iPad's key while the iPad is connected and passes everything else on to the agent those lines named; turning it off restores them. Add the copied public key to your servers. With keys set up and installed, sudo asks the Mac and the iPad at once: the first to approve wins and the other prompt goes away. Cancelling on the Mac ends both. Without either, sudo falls back to the Mac's usual methods.
- English and Japanese app UI. Add another language under `Resources/<language>.lproj`.

## Keyboard and trackpad

<p align="center">
  <img src="docs/images/en-keyboard.jpg" width="49%" alt="An iPad held upright: the Mac's screen above, a keyboard and trackpad below">
  <img src="docs/images/en-laptop.jpg" width="49%" alt="iPhone Duo half open like a laptop, with the Mac's screen above the fold and the keyboard below">
</p>

While an iPad is connected, **Keyboard and Trackpad** in the Mac's menu bar menu shows a keyboard, a trackpad, or both under the Mac's screen, as on a laptop. The virtual display shrinks to the space above them, and nothing is added to the iPad's screen while they are hidden.

- The keyboard has the shape (ANSI, ISO, or JIS) of the one you last typed on when the iPad connected, and its keys show what the Mac's current layout types. Shortcuts, input methods, and key repeat are the Mac's own. On an iPhone, which is too narrow for all the keys, some symbols are left out.
- The trackpad moves the pointer, clicks with a tap, right-clicks with a two-finger tap, and drags when you tap, touch again, and slide. Two fingers scroll and pinch; three open Mission Control or switch desktops. The Mac's tracking speed, scrolling speed, and natural scrolling settings apply.
- An iPhone Duo standing half open like a laptop shows the Mac's screen above the fold and the keyboard and trackpad below it, even while they are hidden in the menu. Open it flat or close it, and it goes back to what the menu says. Held half open like a book, it puts the keyboard and trackpad, if they are on, beside the Mac's screen. Neither the screen nor the keys cross the fold.
- macOS has no sharp 2x mode for a very low screen, so with the keyboard on a closed iPhone Duo or an iPhone on its side, the Mac's text gets small.

This has been run on an iPad (8th generation) with macOS 27.4 beta, and with a simulated iPad and macOS 27.3.1 in a virtual machine. iPhone Duo has been run in the simulator only, and its display sizes in the virtual machine. On a real iPhone, the keyboard and trackpad have not been checked.

## Sound

While an iPad is connected, it is one of the Mac's sound outputs. Choose it in System Settings or Control Center, and the Mac's sound comes out of the iPad. WiredPad never switches the output itself.

| macOS | What sound needs |
| --- | --- |
| 10.15–12 | The audio driver, and the Microphone permission |
| 13–14.1 | The audio driver |
| 14.2 and later | Nothing. The audio driver is optional |

- Install the audio driver under **Permissions** in the settings. It needs an administrator's password, and the Mac's sound stops for a moment. The Mac's volume keys and slider then set the iPad's volume, and the iPad's volume buttons are the Mac's volume keys, as with any other output. The same pane removes the driver.
- Without the driver, on macOS 14.2 and later, the iPad's volume buttons set the volume.
- WiredPad takes the sound under the Screen Recording permission, as it does the screen. Before macOS 13 that permission does not cover sound, so it takes it from the audio driver, for which macOS asks for the Microphone permission. The microphone itself is not used. The sound goes to the iPad over the same links as the video. On a call from another network it is compressed with Opus and takes about 0.3 Mbps, with every moment sent three times in case some get lost.

## Important limitations

- `CGVirtualDisplay` and `CGSCopyDisplayUUID` are private macOS APIs. They can change or disappear in a system update. [Apple requires documented APIs for apps submitted for distribution](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/), so the Mac app is not on the App Store.
- Video capture uses ScreenCaptureKit, and `CGDisplayStream` before macOS 13. macOS requires Screen Recording permission, and newer versions show the screen-sharing indicator while streaming.
- While anything captures the screen, macOS's `SecurityAgent` turns off Touch ID in its dialogs, so with WiredPad streaming they ask for the password. Only private entitlements exempt a capture from this, so WiredPad cannot avoid it. The sudo module gets around it by asking LocalAuthentication itself, which gives up that safeguard for sudo: Touch ID also works there while another app records the screen. The module still needs a finger on the sensor, shows the command, and does not ask in SSH sessions, after `su`, or during macOS Screen Sharing. Other dialogs, such as those in System Settings, still ask for the password.
- If you build the Mac app yourself, all input needs Apple-granted DriverKit entitlements, signing certificates, and matching provisioning profiles. Your own App IDs and profiles are required. The entitlements in this repository do not grant access by themselves.
- The repository includes no provisioning profiles.
- Wi‑Fi traffic is encrypted with TLS using a separate pre-shared key for each paired Mac, so only paired Macs can connect. Calls from other networks use the same keys, with TLS over TCP and DTLS over UDP: the Mac opens port 41028 only when it has paired iPads, and a caller without a key gets no further than the handshake. The USB listener on port 41027 accepts only connections through the USB tunnel. Pairing is open only while the iPad shows its waiting screen and pauses after repeated failures. Keys stay in each device's Keychain and are not synced. This design has not had an independent security review.
- While on USB, the video is also sent over Wi‑Fi, which uses more Wi‑Fi bandwidth and battery. On weak Wi‑Fi the switch away from USB can still skip a few frames.
- Physical volume-button detection on iPad uses observed system-volume changes and `MPVolumeView`. It restores the iPad volume after each press and when the session ends. Recheck this behavior after iPadOS updates.
- Signing on the iPad works only while the iPad app is open and connected. The sudo module checks each iPad signature against a copy of the public key in `/Library/WiredPad/keys`, which only root can change, over a fresh random challenge. Changing the Touch ID or Face ID enrollment on the iPad makes its keys unusable; set them up again and reinstall the sudo key.

## Build from source

You need Xcode with the macOS 27.2 and iPadOS SDKs, [XcodeGen](https://github.com/yonaskolb/XcodeGen), an Apple Developer team, and the required development entitlements. [Apple explains how to request DriverKit entitlements](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development). The Mac host App ID needs System Extension; the DriverKit App ID needs DriverKit, Transport HID, HID EventService, Family HID Device, and, for development, Allow Any UserClient Access (development). A release also needs UserClient Access on the Mac host App ID, which Apple grants for one driver ID. Register an iPad App ID for development signing as well.

The checked-in projects use `com.example.wiredpad` as a non-signable placeholder. Set the shared `WIREPAD_BUNDLE_PREFIX` build setting to a prefix you control, such as `com.yourname.wiredpad`. Xcode then derives `<prefix>.macos`, `<prefix>.ios`, and `<prefix>.macos.driver`; no tracked source file needs a personal App ID. If your registered IDs differ, set `WIREPAD_HOST_BUNDLE_ID` and `WIREPAD_DRIVER_BUNDLE_ID` for the script, and use the matching iPad ID in Xcode. The script writes the driver ID into the Mac app's Info.plist, so the two IDs can be anything.

1. Generate the Xcode projects: `xcodegen generate --spec project.yml` and `xcodegen generate --spec DriverKitPrototype/project.yml`. Generated generic projects are also checked in for browsing and unsigned builds.
2. Build the Mac app and embedded driver with your own signing values:

   ```sh
   export WIREPAD_BUNDLE_PREFIX=com.yourname.wiredpad
   export WIREPAD_TEAM_ID=YOUR_TEAM_ID
   export WIREPAD_SIGNING_IDENTITY='Apple Development: Your Name (TEAM_ID)'
   ./DriverKitPrototype/build-bundled-app.sh
   ```

   Xcode makes the development profiles. To use your own, name them in `WIREPAD_DRIVER_PROFILE` and `WIREPAD_HOST_PROFILE`. A development build can be controlled from the iPad on macOS 13 and later only; a release build does not have this limit.

3. Open `WiredPad.xcodeproj`, select the `WiredPadPad` scheme and your connected iPad, then set `CODE_SIGNING_ALLOWED=YES`, your team, and `WIREPAD_BUNDLE_PREFIX` to the same prefix used for the Mac build. Build and run. If your registered iPad ID has a different suffix, override `PRODUCT_BUNDLE_IDENTIFIER` with that exact ID. Enable Developer Mode on the iPad if Xcode asks.
4. Run the signed Mac app printed by the script. Allow the driver once from the setup window and approve it in System Settings. Open the iPad app, connect USB, and trust the Mac. The Mac app connects automatically. Allow Screen Recording when prompted.

For compile-only checks that require no Apple account:

```sh
xcodebuild -project WiredPad.xcodeproj -scheme WiredPadMac -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project WiredPad.xcodeproj -scheme WiredPadPad -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project DriverKitPrototype/WiredPadDriverPrototype.xcodeproj -scheme WiredPadTouchDriver -destination 'generic/platform=DriverKit' CODE_SIGNING_ALLOWED=NO build
```

## How it works

The Mac app creates a virtual display and captures only that display with ScreenCaptureKit. VideoToolbox encodes the frames, and they go to the iPad through a USB tunnel from `usbmuxd` or over Wi‑Fi; the iPad app decodes and presents them. The iPad sends touch coordinates and volume steps back the same way. Every message is numbered and kept until the other side acknowledges it. The receiver drops duplicates and puts messages back in order, so a session moves between USB and Wi‑Fi without losing or repeating anything. The DriverKit extension makes the virtual input devices the app asks it for: keyboard, trackpad, Pencil, volume and brightness keys, and on macOS 27 the touch screen, which it attaches to the virtual display's UUID. macOS handles the keyboard like any other, and the extension turns the trackpad's reports into scroll and gesture events. The same driver is used on every macOS, so touch starts to work once the Mac runs macOS 27.

See [DriverKit details](DriverKitPrototype/README.md) and the [experimental Sidecar investigation](SIDECAR_ANALYSIS.md). That investigation records observations, not a supported Apple API contract.

## License

[MIT](LICENSE). Apple frameworks, SDKs, and system components are not included.
