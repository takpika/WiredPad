# App Store 掲載情報の案（iPad・iPhone 版 0.1）

App Store Connect に登録済み。審査には未提出。画像は `shots/`（作る: render.py、上げる: upload.py）。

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
・端末の音量ボタンでMacの音量を調整
・SSHとsudoを、手元のTouch IDやFace IDで承認

■ 接続
・USBケーブルでつなぐだけで自動的に接続
・Wi‑Fiでも接続でき、ケーブルを抜いてもそのまま継続
・Wi‑Fiの通信は、ペアリングしたMacとの間で暗号化

■ 必要なもの
・Appleシリコンを搭載したMac（macOS 27.2以降）
・Mac用のWiredPad（無料）。次のページからダウンロードできます
https://github.com/takpika/WiredPad/releases/latest

このアプリだけでは使えません。データの収集は行いません。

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
- Change the Mac's volume with the device's volume buttons
- Approve SSH and sudo with Touch ID or Face ID on the device

CONNECTING
- Plug in a USB cable and it connects by itself
- Works over Wi-Fi too, and carries on when you unplug the cable
- Wi-Fi traffic is encrypted between your device and the Mac you paired

WHAT YOU NEED
- A Mac with Apple silicon and macOS 27.2 or later
- WiredPad for Mac, free from:
https://github.com/takpika/WiredPad/releases/latest

This app does not work on its own. It collects no data.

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

No account is needed.

Local Network: finds the paired Mac over Wi-Fi. Bluetooth: tells the Mac when the device joins or leaves a Wi-Fi network, so that the connection moves at once. Face ID: approves SSH and sudo with a key in the Secure Enclave, only if the user sets it up.
