# App Store 掲載情報の案（iPad・iPhone 版）

キーワードは 0.1 と 0.2 で同じ。0.2 で、説明に新機能の4行（キーボード、iPhone Duo、音、別のネットワーク）を足し、キーボードとトラックパッドの画像を各機種の2枚目に足した。画像は `shots/`（作る: render.py、上げる: upload.py）。

## 日本語

**名前**: WiredPad
（使われていたら: WiredPad - Mac用タッチディスプレイ）

**サブタイトル**: iPadやiPhoneをMacのタッチ画面に

**説明**

WiredPadは、iPadやiPhoneをMacのタッチディスプレイとして使えるアプリです。Macの画面を手元に映し、指やApple Pencilで直接操作できます。

■ できること
・Macのアプリを、マウスの代わりではなく本物のマルチタッチで操作（最大10本の指）
・Apple Pencilでの書き込み（iPadとiPhone Duo）
・端末の向きに合わせて、縦でも横でも画面いっぱいに表示
・Macの画面の下に、キーボードとトラックパッドを表示
・iPhone Duoを半分開いて立てると、上にMacの画面、下にキーボードとトラックパッド
・Macの音を端末から再生
・端末の音量ボタンでMacの音量を調整
・SSHとsudoを、手元のTouch IDやFace IDで承認

■ 接続
・USBケーブルでつなぐだけで自動的に接続
・Wi‑Fiでも接続でき、ケーブルを抜いてもそのまま継続
・一度ペアリングすれば、VPNなどでMacに届く別のネットワークからも自動的に接続
・Wi‑Fiの通信は、ペアリングしたMacとの間で暗号化

■ 必要なもの
・Appleシリコンを搭載したMac（macOS 27.2以降）
・Mac用のWiredPad（無料）。次のページからダウンロードできます
https://github.com/takpika/WiredPad/releases/latest

このアプリだけでは使えません。データの収集は行いません。

**新機能（0.2）**

・別のネットワークからもMacに接続（一度ペアリングすれば、VPNなどでMacに届く場所から自動でつながります）
・Macの画面の下に、キーボードとトラックパッドを表示
・iPadやiPhoneを、Macの音の出力先に
・iPhone Duoを半分開いて立てると、上にMacの画面、下にキーボードとトラックパッド
・Wi‑Fiでの画質を改善

新しい機能を使うには、Mac用のWiredPadも0.2に更新してください。

**キーワード**: 外部ディスプレイ,サブディスプレイ,2画面,デュアルモニター,液タブ,ペン,USB,マルチタッチ,画面拡張,モニター

## English (U.S.)

**Name**: WiredPad

**Subtitle**: A touch screen for your Mac

**Description**

WiredPad turns your iPad or iPhone into a touch display for your Mac. Your Mac's screen appears on it, and you work in it directly with your fingers or Apple Pencil.

WHAT IT DOES
- Real multi-touch in Mac apps, up to ten fingers, not mouse clicks
- Write and draw with Apple Pencil on iPad and iPhone Duo
- Fills the screen in portrait or landscape
- A keyboard and trackpad below the Mac's screen
- iPhone Duo, half open: the Mac's screen above, keyboard and trackpad below
- Plays the Mac's sound on the device
- Change the Mac's volume with the device's volume buttons
- Approve SSH and sudo with Touch ID or Face ID on the device

CONNECTING
- Plug in a USB cable and it connects by itself
- Works over Wi-Fi too, and carries on when you unplug the cable
- Once paired, connects by itself from other networks that can reach the Mac, such as over a VPN
- Wi-Fi traffic is encrypted between your device and the Mac you paired

WHAT YOU NEED
- A Mac with Apple silicon and macOS 27.2 or later
- WiredPad for Mac, free from:
https://github.com/takpika/WiredPad/releases/latest

This app does not work on its own. It collects no data.

**What's New (0.2)**

- Connects to your Mac from other networks. Once paired, it does so by itself wherever it can reach the Mac, such as over a VPN
- A keyboard and trackpad below the Mac's screen
- Your iPad or iPhone as the Mac's sound output
- iPhone Duo, half open: the Mac's screen above, keyboard and trackpad below
- Sharper picture over Wi-Fi

For the new features, update WiredPad for Mac to 0.2 as well.

**Keywords**: second display,external monitor,extend,multitouch,pencil,tablet,usb,screen,dual,drawing

## 共通

- カテゴリ: ユーティリティ（副: 仕事効率化）
- 価格: 無料
- 配信: 中国を除く174の国と地域
- 年齢: 該当する内容なし
- App のプライバシー: データの収集なし
- サポート URL: https://github.com/takpika/WiredPad
- プライバシーポリシー URL: https://github.com/takpika/WiredPad/blob/main/PRIVACY.md

## 審査メモ（英語）

WiredPad is a companion to a free Mac app and needs a Mac to show anything beyond its waiting screen.

To test:
1. On a Mac with Apple silicon and macOS 27.2 or later, download WiredPad from https://github.com/takpika/WiredPad/releases/latest (signed with Developer ID and notarized), move it to Applications and open it.
2. Follow the first-run setup. Allow Screen Recording, and allow the touch driver in System Settings when asked.
3. Open WiredPad on the iPad or iPhone, connect it to the Mac with a USB cable and tap Trust. The Mac's display appears on it by itself.
4. Touch, scroll and pinch in any Mac app on that display.

New in 0.2 (all with WiredPad for Mac 0.2 from the same page):
- Keyboard and trackpad: while the device is connected, click WiredPad in the Mac's menu bar and choose Keyboard and Trackpad. They appear below the Mac's screen.
- Sound: choose the device in the Mac's sound output list. The Mac's sound then plays from it. The app does not use the microphone.
- Other networks: after pairing once, the app connects to the Mac by itself when it can reach it from another network, for example over a VPN. It uses no server of ours.

No account is needed.

Local Network: finds the paired Mac over Wi-Fi. Bluetooth: tells the Mac when the device joins or leaves a Wi-Fi network, so that the connection moves at once. Face ID: approves SSH and sudo with a key in the Secure Enclave, only if the user sets it up.
