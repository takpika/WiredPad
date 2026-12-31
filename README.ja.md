<p align="center"><img src="docs/icon.png" width="128" alt=""></p>

<h1 align="center">WiredPad</h1>

<p align="center"><a href="README.md">English</a> | <b>日本語</b></p>

<p align="center"><a href="https://apps.apple.com/app/wiredpad/id6852442142"><img src="https://tools.applemediaservices.com/api/badges/download-on-the-app-store/black/ja-jp?size=250x83" height="54" alt="App Storeからダウンロード"></a></p>

<p align="center"><a href="https://github.com/takpika/WiredPad/releases/latest"><b>Mac用のWiredPadをダウンロード</b></a><br>iPad・iPhoneのアプリと、Mac用の無料アプリの両方が必要です。</p>

WiredPadは、USBまたはWi‑FiでつないだiPadやiPhoneを、Macのもう1つの画面として使うためのアプリです。Macの画面の下に[キーボードとトラックパッド](#キーボードとトラックパッド)を出せて、Apple Pencilも使えます。[Macの音](#音)も鳴らせます。一度ペアリングすれば、別のネットワークからもつながります。macOS 10.15以降で動きます。

macOS 27では、タッチスクリーンとしても使えます。macOS 27はタッチスクリーンからの直接タッチをAppKitアプリへ届けられるので、iPadに触れた指は、マウスのクリックではなく、最大10点のネイティブなマルチタッチとしてMacのアプリに届きます。MacをmacOS 27に上げると、そのままタッチが使えるようになります。

以下、特に区別しないかぎり、「iPad」にはiPhoneも含みます。

<p align="center"><img src="docs/images/ja-touch.jpg" width="800" alt="Macの画面を映したiPad。2本の指で写真を回している"></p>

WiredPadは、iPadの実解像度に合わせた仮想ディスプレイをMacに作り、HEVCまたはH.264のハードウェア処理でiPadへ映像を送ります。iPadを縦向きにしたりアプリのウィンドウの大きさを変えたりすると、Mac側の画面もその大きさに変わります。キーボード、トラックパッド、Pencilの操作はDriverKit拡張がMacへ返します。macOS 27では、タッチも、その画面に結び付いたデジタイザとして返します。iPad本体の音量ボタンもMacの音量キーとして使えます。

## ダウンロード

Mac版は[Releases](https://github.com/takpika/WiredPad/releases/latest)からダウンロードできます。Developer IDで署名し、Appleの公証を受けています。ディスクイメージを開いてWiredPadMacを「アプリケーション」へドラッグし、開いてください。必要な[許可](#許可)は初回セットアップで案内します。Intel搭載のMacではmacOS 10.15以降、Appleシリコン搭載のMacではmacOS 11.3以降が必要です。

iPad・iPhone版は[App Store](https://apps.apple.com/app/wiredpad/id6852442142)から入れられます。iPadOS 15・iOS 15以降が必要です。MacとiPadの版が違っていてもつながりますが、新しい機能を使うには両方を新しくしてください。

1台のMac（macOS 27.2と27.4 beta）と、iPadOS 26を搭載した第8世代iPadで動作を確認しました。実機のiPhoneは、短い時間つないで映像を送っただけで、タッチなどは確認していません。そのほかは仮想マシンで、iPadの代わりになるプログラムをつないで確認しました。AppleシリコンではmacOS 12.0.1・12.6・13.7.8・26.7.5・27.3.1、IntelではmacOS 10.15.7・11.7.11です。iPadOS 15・16とiOS 15・16を含め、ほかの機種やOSでは未検証です。

## 許可

WiredPadが求めるのは、お使いのmacOSで必要な許可だけです。macOSを上げても、前に許可したものはそのまま使えます。増えるのは、新しく必要になったものだけです。

| macOS | 使えるもの | 許可 |
| --- | --- | --- |
| 10.15〜14 | 画面、キーボード、トラックパッド、Apple Pencil、音量ボタン | WiredPadのドライバと、画面収録 |
| 15〜26 | 同じ | 加えて、ローカルネットワーク（Wi‑Fiで使う場合だけ） |
| 27以降 | 加えて、タッチ | 15〜26と同じ |

Bluetoothは任意で、許可するとWi‑Fiの経路の切り替えが速くなります。古いmacOSで[音](#音)を鳴らすには、ほかにも必要なものがあります。Touch IDでのsudoにはmacOS 14以降が必要です。

## 動作確認済みの機能

- 仮想画面上での最大10点のAppKit直接タッチ（macOS 27以降）。
- USBまたはWi‑Fi経由の映像転送。VideoToolboxによるハードウェア圧縮・復号、HiDPI、iPadの画面更新上限への対応。
- iPadの物理音量ボタンによるMac音量操作。
- iPadをMacの音の出力先にする機能。
- USBを優先し、ネットワーク経路は有線LAN・Wi‑Fi（ルーター経由）・AWDL（Appleのピアツーピア Wi‑Fi）のうち1本を待機させます。各リンクは100msごとに応答を確認し、応答の良いリンクを使います。Wi‑FiとAWDLに決まった優先順位はなく、定期的に（AWDL使用中は2分ごと）と、使用中の経路が普段より大きく遅くなったときに、もう一方を10秒間試して安定しているほうを残します。AWDLは動いている間Wi‑Fiネットワークを遅くするので、Wi‑FiはAWDLが止まっているときに測った値で判断します。Bluetoothを許可すると、iPadがWi‑Fiネットワークにつながったり離れたりしたことをBluetoothでMacに伝え、Macはすぐに経路を切り替えます。リンク自体はこれまでどおり暗号化されています。Wi‑Fi Awareは今のところiPad側だけの対応で、Mac以外のホスト向けです。macOSにはWi‑Fi AwareのAPIがなく、iPad側にもWi‑Fi Awareのエンタイトルメントと対応ハードウェアが必要です。USB接続中も裏でWi‑Fiの経路をつないでおき（流すのは応答確認だけで、映像は流しません）、ケーブルを抜き差ししてもフレームを落とさずに切り替わります。
- ペアリング。USBでつないだiPadは自動でペアリングされます。Wi‑Fiだけで使う場合は、メニューバーの「近くのデバイス」からiPadを選び、両方の画面に同じ6桁の番号が出ていることを確認します。
- 一度ペアリングすれば、別のネットワークからも使えます。外出先でアプリを開くと、自動でMacにつながります。Bonjourは同じネットワークの中にしか届かず、外にいるiPadをMacからは見つけられないので、前回の接続でMacから受け取ったアドレスを使って、iPadの側からMacを呼びます。iPadからMacへ届くネットワーク（両方がつながっているTailscaleなどのVPNや、同じ建物の中でルーターを挟んだ別のネットワークなど）と、Macがスリープしていないことが必要です。Macは41028番ポートで受けます。UDPを使い、UDPが通らないところではTCPを使います。ビットレートは回線に合わせて変わり（最低1Mbps、上は画質の差がほとんど見えなくなるところまで）、近くの経路が使えるようになるとすぐそちらへ移ります。画面が大きく動いている間は回線をいっぱいまで使うことがあり、モバイル回線で20Mbpsなら1分に約150MBです。iPadの「ペアリング済みのMac」では、名前やアドレスを自分で足すこともできます。
- iPadのロック解除後とUSB抜き差し後の自動映像復帰。
- WiredPadの配信中もこのMacのTouch IDで承認できるsudoと、iPadのTouch ID / Face IDで承認するSSHとsudo（sudoはmacOS 14以降）。設定画面でコマンドをコピーしてターミナルで実行すると、`/etc/pam.d/sudo_local`の先頭にPAMモジュールが入ります。もう一つのコマンドで取り除きます。macOSは`/etc/pam.d`の変更をターミナルのsudoにしか許さず、アプリからはできません。ソースフォルダの`sudo PAM/install.sh [uninstall]`でも同じことができます。Macには鍵は不要です。iPadで使うには、「診断と設定」の「Touch ID / Face IDでSSHとsudo」で「設定」を選ぶと、iPadで確認したあと、iPadのSecure EnclaveにこのMac用のP-256鍵を作ります。以後も使うたびに確認します。「SSHで使う」は`~/.ssh/config`の`IdentityAgent`をWiredPadのエージェント（`~/.wiredpad/agent.sock`）に向けます。iPadの接続中はiPadの鍵を出し、それ以外は元の行が指していたエージェントへそのまま渡します。オフにすると元に戻します。コピーした公開鍵はサーバに登録してください。鍵を作って入れると、sudoはMacとiPadの両方に同時に確認を出し、先に承認した方で進んで、もう一方の表示は消えます。Macでキャンセルすると両方とも取り消します。どちらも使えないときは、Mac標準の方法に進みます。
- 日本語・英語のUI。ほかの言語は`Resources/<language>.lproj`に追加できます。

## キーボードとトラックパッド

<p align="center">
  <img src="docs/images/ja-keyboard.jpg" width="49%" alt="縦に持ったiPad。上にMacの画面、下にキーボードとトラックパッド">
  <img src="docs/images/ja-laptop.jpg" width="49%" alt="ノートパソコンのように半分開いたiPhone Duo。折り目の上にMacの画面、下にキーボード">
</p>

iPadの接続中にMacのメニューバーの「キーボードとトラックパッド」を選ぶと、ノートパソコンのように、Macの画面の下にキーボードとトラックパッドを出せます。片方だけでも出せます。仮想ディスプレイはその上の空きに合わせて縮みます。表示しないときは、iPadの画面には何も足しません。

- キーボードの形（ANSI・ISO・JIS）は、iPadをつないだ時点で最後に打ったキーボードに合わせます。キーには、Macで今選んでいる配列で打てる文字を表示します。ショートカット、日本語入力、キーリピートはMac本来の動作です。iPhoneでは幅に収まらないので、記号の一部を省いています。
- トラックパッドは、ポインタの移動、タップでクリック、2本指のタップで右クリック、タップしてすぐもう一度触れ、そのまま滑らせるとドラッグができます。2本指でスクロールとピンチ、3本指でMission Controlとデスクトップの切り替えができます。軌跡の速さ、スクロールの速さ、ナチュラルなスクロールは、Macの設定に従います。
- iPhone Duoをノートパソコンのように半分開いて立てると、折り目の上にMacの画面、下にキーボードとトラックパッドが出ます。メニューで隠していても出ます。全部開くか閉じると、メニューで選んだ表示に戻ります。本のように半分開いたときは、メニューでキーボードやトラックパッドを出していれば、折り目の左にMacの画面、右にキーボードとトラックパッドが並びます。画面もキーも折り目をまたぎません。
- 高さがとても低い画面には、macOSがくっきりした2倍表示を用意しません。閉じたiPhone Duoや横向きのiPhoneでキーボードを出すと、Macの文字は小さくなります。

iPad（第8世代）とmacOS 27.4 beta、シミュレーターのiPadと仮想マシンのmacOS 27.3.1の、2つの組み合わせで動かしました。iPhone Duoは、表示をシミュレーターで、画面の大きさの切り替えを仮想マシンで確かめただけです。実機のiPhoneでは、キーボードとトラックパッドを確認していません。

## 音

iPadの接続中は、Macの音の出力先にiPadが加わります。システム設定やコントロールセンターの一覧で選ぶと、Macの音がiPadから出ます。WiredPadが出力先を切り替えることはありません。

| macOS | 音に必要なもの |
| --- | --- |
| 10.15〜12 | 音声ドライバと、マイクの許可 |
| 13〜14.1 | 音声ドライバ |
| 14.2以降 | なし（音声ドライバは任意） |

- 音声ドライバは、設定の「許可」で入れます。管理者のパスワードが必要で、入れるとき、Macの音が一度途切れます。入れると、Macの音量キーと音量バーでiPadの音量を変えられます。iPadの音量ボタンは、ほかの出力先のときと同じく、Macの音量キーとして働きます。同じ画面から削除できます。
- macOS 14.2以降で音声ドライバを入れていないときは、iPadの音量ボタンで音量を変えます。
- 音は、画面と同じく画面収録の許可の範囲でWiredPadが受け取ります。macOS 12まではこの許可に音が含まれないので、音声ドライバから受け取ります。そのとき、macOSがマイクの許可を求めます。マイクの音は使いません。受け取った音は、映像と同じ経路でiPadへ送ります。別のネットワークからの接続では、Opusで圧縮します。途中で失われても音が切れないように同じ部分を3回ずつ送り、合わせて約0.3Mbpsです。

## 重要な制約

- 仮想画面の生成とUUID取得に、非公開の`CGVirtualDisplay`と`CGSCopyDisplayUUID`を使います。OS更新で動かなくなる可能性があります。[Appleは配布申請するアプリに文書化されたAPIの使用を求めています](https://developer.apple.com/support/terms/apple-developer-program-license-agreement/)。そのため、Mac版はApp Storeにありません。
- 映像取得はScreenCaptureKitを使用します。macOS 12までは`CGDisplayStream`を使います。macOSの画面収録許可が必要で、新しいmacOSでは、接続中に画面共有の表示が出ます。
- 画面がキャプチャされている間、macOSの`SecurityAgent`は認証ダイアログのTouch IDを止めるので、WiredPadの配信中はパスワード入力になります。この対象から外せるのは私有エンタイトルメントだけなので、WiredPad側では避けられません。sudoのモジュールはLocalAuthenticationを直接呼んでこれを回避します。sudoについてはこの保護を手放すことになり、他のアプリが画面を収録している間もTouch IDが使えます。それでもセンサーに指を置く必要があり、コマンドを表示し、SSH接続中、`su`のあと、macOSの画面共有中は確認を出しません。システム設定などの他のダイアログは、パスワード入力のままです。
- Mac版を自分でビルドする場合、キーボードやタッチなどの入力には、Appleから付与されたDriverKitの権限、署名証明書、対応するプロビジョニングプロファイルが必要です。リポジトリ内のエンタイトルメントファイルだけでは権限を得られません。
- プロビジョニングプロファイルはリポジトリに含めていません。
- Wi‑Fiの通信は、ペアリングしたMacごとに別の事前共有鍵を使うTLSで暗号化します。ペアリング済みのMac以外は接続できません。別のネットワークからの呼び出しも同じ鍵を使い、TCPではTLS、UDPではDTLSで暗号化します。Macが41028番ポートを開くのはペアリング済みのiPadがあるときだけで、鍵を持たない相手はハンドシェイクより先へ進めません。USB用のポート41027はUSBトンネル経由の接続だけを受け付けます。ペアリングはiPadが待機画面を表示している間だけ受け付け、失敗が続くと一時停止します。鍵は各端末のキーチェーンに保存し、同期しません。第三者によるセキュリティ監査は受けていません。
- USB接続中も映像をWi‑Fiで並行して送るため、Wi‑Fiの帯域とバッテリーを多く使います。Wi‑Fiが弱いと、USBから切り替わる瞬間に数フレーム落ちることがあります。
- iPadの音量ボタンは音量値の変化と`MPVolumeView`で検出します。押下後と接続終了時にiPad音量を戻します。iPadOS更新後は再確認が必要です。
- iPadでの署名はiPadのアプリを開いて接続している間だけ使えます。sudoのモジュールは、毎回新しい乱数のチャレンジに対するiPadの署名を、rootしか変更できない`/Library/WiredPad/keys`の公開鍵で検証します。iPadのTouch ID / Face IDの登録を変えると鍵が使えなくなるので、設定し直してsudo用の鍵も入れ直してください。

## ソースからビルド

macOS 27.2とiPadOSのSDKを備えたXcode、[XcodeGen](https://github.com/yonaskolb/XcodeGen)、Apple Developerのチームと開発用権限が必要です。[DriverKit権限の申請方法](https://developer.apple.com/documentation/driverkit/requesting-entitlements-for-driverkit-development)を参照してください。MacホストのApp IDにはSystem Extension、DriverKit用App IDにはDriverKit・Transport HID・HID EventService・Family HID Deviceと、開発用にAllow Any UserClient Access (development)の権限が必要です。配布版には、MacホストのApp IDのUserClient Accessも必要です。これはAppleがドライバのIDを1つ決めて許可します。iPad版のApp IDも登録してください。

同梱するプロジェクトの`com.example.wiredpad`は署名に使わない仮IDです。共通ビルド設定`WIREPAD_BUNDLE_PREFIX`へ自分が管理する接頭辞（例: `com.yourname.wiredpad`）を指定すると、Mac・iPad・DriverKitのIDがそれぞれ`<prefix>.macos`、`<prefix>.ios`、`<prefix>.macos.driver`になります。個人のApp IDをリポジトリに書く必要はありません。登録済みIDが違う場合は、ビルドスクリプトへ`WIREPAD_HOST_BUNDLE_ID`と`WIREPAD_DRIVER_BUNDLE_ID`を渡せます。ドライバのIDはスクリプトがMacアプリのInfo.plistに書き込むので、2つのIDの形はそろえなくて構いません。

1. `xcodegen generate --spec project.yml`と`xcodegen generate --spec DriverKitPrototype/project.yml`でXcodeプロジェクトを生成します。署名なしビルドや参照用の汎用プロジェクトも同梱しています。
2. 自分の署名設定でMacアプリとドライバをビルドします。

   ```sh
   export WIREPAD_BUNDLE_PREFIX=com.yourname.wiredpad
   export WIREPAD_TEAM_ID=YOUR_TEAM_ID
   export WIREPAD_SIGNING_IDENTITY='Apple Development: Your Name (TEAM_ID)'
   ./DriverKitPrototype/build-bundled-app.sh
   ```

   開発用のプロファイルはXcodeが作ります。自分のものを使う場合は、名前を`WIREPAD_DRIVER_PROFILE`と`WIREPAD_HOST_PROFILE`に指定してください。開発版をiPadから操作できるのはmacOS 13以降だけです。配布版にこの制限はありません。

3. `WiredPad.xcodeproj`で`WiredPadPad`スキームと接続したiPadを選び、ビルド設定の`CODE_SIGNING_ALLOWED=YES`、自分のTeam、Mac版と同じ`WIREPAD_BUNDLE_PREFIX`を設定して実行します。iPadの登録済みIDに独自の接尾辞がある場合だけ`PRODUCT_BUNDLE_IDENTIFIER`をそのIDで上書きします。Xcodeが求めたらiPadの開発者モードを有効にします。
4. スクリプトが表示した署名済みMacアプリを開き、初回だけ、セットアップの画面でドライバを許可し、システム設定で承認します。iPadアプリを開いてUSB接続し、「このコンピュータを信頼」を許可します。Macアプリが自動で接続します。画面収録を求められたら許可します。

Appleアカウント不要のコンパイル確認:

```sh
xcodebuild -project WiredPad.xcodeproj -scheme WiredPadMac -destination 'generic/platform=macOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project WiredPad.xcodeproj -scheme WiredPadPad -destination 'generic/platform=iOS' CODE_SIGNING_ALLOWED=NO build
xcodebuild -project DriverKitPrototype/WiredPadDriverPrototype.xcodeproj -scheme WiredPadTouchDriver -destination 'generic/platform=DriverKit' CODE_SIGNING_ALLOWED=NO build
```

## 仕組み

Mac側が仮想ディスプレイを作り、その画面だけをScreenCaptureKitで取得します。VideoToolboxで圧縮した映像を`usbmuxd`のUSBトンネルまたはWi‑Fiで送り、iPad側が復号・表示します。iPadは同じ経路でタッチ位置と音量操作を返します。すべてのメッセージに番号を付け、相手が受信を確認するまで保持します。受信側は重複を捨てて順番を戻すので、USBとWi‑Fiの間を移っても欠けや重複は起きません。仮想の入力機器は、アプリの求めに応じてDriverKit拡張が作ります。キーボード、トラックパッド、Pencil、音量と明るさのキーのほか、macOS 27ではタッチスクリーンも作り、仮想画面のUUIDに関連付けます。キーボードはmacOSが普通のキーボードとして扱い、トラックパッドの入力はDriverKit拡張がスクロールやジェスチャのイベントに変えます。どのmacOSでも同じドライバを使うので、macOS 27に上げるとタッチも使えるようになります。

[DriverKitの詳細](DriverKitPrototype/README.md)と[Sidecar入力経路の調査記録](SIDECAR_ANALYSIS.md)も参照できます。調査記録は観測結果であり、Appleが保証するAPI仕様ではありません。

## ライセンス

[MIT](LICENSE)。Appleのフレームワーク、SDK、システムコンポーネントは含みません。
