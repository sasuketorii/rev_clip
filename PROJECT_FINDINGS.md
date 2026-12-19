# Project findings

## 2026-09-25 FIRST-RUN-P1: 画面収録一覧への未登録

`RCPermissionsPreferencesController.openSettings` → `RCOCRCoordinator.openScreenRecordingSettings` は設定URLを開くだけだった。初回のセットアップから進むと権限要求APIを一度も実行しない。OCR実行時の独自アラート経路だけが要求を実行しており、導線が不一致だった。共通入口で未許可時に `CGRequestScreenCaptureAccess` を実行してから設定を開く。ページ表示だけでは要求しない。`project.yml`へ画面取得の利用目的も追加する。

## 2026-09-25 FIRST-RUN-P2: 初回認識の失効と処理中表示

Coordinatorは初回を含め一律10秒でチケットを取消し、Visionが戻るまで `workerBusy` を保持する。初期化が10秒を越えると、後から認識できてもコピーせず、その間の再試行は「前の処理を終了しています」になる。さらに認識器は対応言語照会の後に取消対象requestを登録していた。初期化中の取消が実requestに届かない区間が存在した。

初回成功までは上限60秒、以降10秒に分け、requestは言語照会前に取消セルへ登録する。アイドル時のウォームアップや並行Visionの増殖は追加しない。Appleの処理が戻る前にbusyだけを解除する変更は、CPU・メモリの無制限増加になるため行わない。

このMacの新プロセス合成試験では最初426ms、以後中央値130msだった。ユーザー端末の初期化時間は未取得であり、10秒超が実端末で起きたという直接証拠ではない。コード上の失敗条件と遅延注入の再現を、実端末の観測と区別する。OS内部の処理が永久に戻らない場合の強制中断はプロセス内Vision APIでは保証できない。

## 2026-09-25 FIRST-RUN-P3: 開発文書の競合検出ポリシー

`FASTER_OCR_DEVELOPMENT.md`の不変条件8は他アプリ設定を一切読まないと記載していたが、現行のCleanShot X専用アダプターと矛盾していた。現行の限定的な例外を `DEVELOPMENT_HANDOFF.md` に参照させ、無制限に他アプリ設定を読む許可にはしない。

## 2026-09-25 FIRST-RUN-P4: 実機のOS権限登録の限界

署名した新規bundle IDで製品の権限ページを表示し、未許可表示とボタンからのCGRequest呼出をTCCログで確認した。しかしこのMacでは設定一覧に追加されず、ScreenCaptureKitの列挙による要求でも解消しなかった。Revclipを一切読み込まない最小のDeveloper ID署名アプリでも `CGRequestScreenCaptureAccess()` はfalseとなり、OSの許可ダイアログが現れなかった。この環境でのOS側登録完了は未確認で、ソース修正の成功として扱わない。非公開API・TCC DB変更や他アプリの権限リセットは使用しない。Appleの公開API以外への置換は、この対照実験では裏付けられなかった。

## 2026-09-25 MACOS27-P1: 純正範囲選択とOCRの二重起動

macOS 27.0 (26A428)、起動中Revclip 0.2.4/build62で調査。利用者の症状は「⌘⇧2で純正の範囲選択が先に出て、Esc後にRevclipの範囲選択が見える」。実測でTextSniper (PID4878)が子プロセス `screencapture -i` (PID65897)を起動し、出力先もTextSniperのデータ領域だった。TextSniperの `KeyboardShortcuts_keyboardShortcut` は carbonKeyCode=19 / carbonModifiers=768、RevclipのOCR設定も19/768で一致した。Revclipの同時刻ログもhotkey受信とScreenCaptureKit呼出を示す。純正UIの起動元はTextSniperであり、OS標準キーの新規割り当てとする証拠はない。OS更新前との差分や、更新が競合を顕在化させた理由は未確定。

`CopySymbolicHotKeys` は成功し、有効な⌘⇧2一致は0件。CleanShot Xの限定したLAVA設定にも一致なし。これらだけでは他アプリ起動の否定にならない。現行競合検出はCleanShot X専用でTextSniperを検出しない。利用者の明示依頼でTextSniperを終了し、アプリ本体をゴミ箱へ移動。プロセスとアプリケーション配置の消失を確認し、利用者から「できてた」と動作確認を受領した。これは二重起動の解消確認であり、先行する新規インストール権限登録問題の受入とは別。ローカル証拠は `.local/macos27-shortcut/`。

## 2026-09-25 OCR-STALL-P1: 競合解消後の待機表示

23:07の利用者画像で「前の処理を終了しています」が再発。起動中は0.2.4/build62で、TextSniper競合とは別事象。実機ログでは23:07:07.789に154×30のTextRecognition処理が始まり、23:07:37.956に同じ処理スレッドの後続ログとANE/e5rtエラーが出ている。約30秒の間隔は旧版の10秒上限を超えるが、非公開エラーの内容やその間の待機箇所までは確定できない。23:08の3秒sampleではVisionの実行中スタックはなく、採取時点の永久ハングは証明されなかった。

公開DMGの署名とGatekeeper検証後、このMacの本体を0.2.5へ更新・再起動した。データ・設定は維持。証拠は `.local/ocr-stall/`。更新後の利用者操作結果は確認中で、根本解消とはまだ扱わない。

## 2026-12-19 Revclip 0.2.8（ビルド67）の配信と実機でのOCR

[公開版](https://github.com/sasuketorii/rev_clip/releases/tag/v0.2.8)の対象は `84e3c8062b944b8681afb61ab13d5f3336ec8cc3`。[署名・公証・配信](https://github.com/sasuketorii/rev_clip/actions/runs/50493621370)の後、公開DMGと更新フィードを照合した。Appleシリコンの実機で、インストール済みの実行ファイルが配布版と一致し、アプリの署名検証に成功した。

日英OCRの検出モデル、認識モデル、文字辞書はアプリ内の `Contents/Resources/RevclipOCR` にあり、配布版で3点ともパージ可能属性がオフだった。Appleシリコンで言語補正をオフにし、日英を指定するか、日本語または英語を優先する自動設定にすると同梱モデルを使う。ほかの設定やIntelではApple Visionを使う。

更新後の起動から4回の認識が連続で成功した。`OCRWorker` の処理時間は順に1.164秒、0.408秒、0.584秒、1.463秒。画面の範囲選択やコピーにかかる時間は含まない。BuhoCleanerのクイックスキャンによる削除完了時刻を特定できなかったため、削除直後の初回所要時間は未確認。
