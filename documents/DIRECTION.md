---
status: launched          # evaluating | building | launched | pivoting | retiring | retired
decision_date: 2027-01-05 # 次の判定日 (YYYY-MM-DD)。判定のたびに cycle_days 後へ進める
cycle_days: 14            # 判定の周期 (7 または 14)
veto_wait_hours: 12       # 公開後の無人ループの拒否権の待ち時間 (既定 12)
daily_issue_cap: 3        # 1 日に生成してよい改善 issue の上限 (意味の門。既定 3)
launched_at: 2026-08-20   # 公開日 (YYYY-MM-DD)。App Store の初回公開日
---

# 方向性: shoppinglist (買い物リスト - 家族と共有)

## 仮説

家族やルームメイトと買い物を分担している人・複数の店舗を使い分けている人が、「何を買うか」を LINE で聞いたりメモを写真で送ったりする共有の手間と買い忘れに困っている。グループで共有できる買い物リストと、店内の動線に合わせたカテゴリ順のソートでそれを解消する。最初は自動で作られる個人用グループでメモのように使い、必要になったら共有する 2 段階で広げ、プレミアム (RevenueCat) で収益化する (出典: `documents/PROJECT.md` 7〜21 行、`ios/fastlane/metadata/ja/description.txt`)。

## 判定基準

| 指標 | 計測元 (skill / コマンド) | 継続のしきい値 | 打ち切り条件 | 転換の条件 |
| --- | --- | --- | --- | --- |
| 直近14日の★1〜2レビュー数 | appstore-research skill: `bash ~/.agents/skills/appstore-research/scripts/fetch-reviews.sh 6739724511 --country jp --pages 1` の出力で `date` が直近 14 日かつ `rating` が 2 以下の行数 | <= 1 | >= 3 x2 | 低評価の内容が共有 (招待・同期) に集中していたら、共有の導線の作り直しを最優先の改善 issue にする |
| 直近14日のFATALクラッシュissue数 | firebase-crashlytics-triage skill: `bash ~/.agents/skills/firebase-crashlytics-triage/scripts/crashlytics.sh top-issues --app-id <iOS の app ID> --days 14 --error-types FATAL` の topIssues の行数 (prod の plist はリポジトリに無いため、`firebase apps:list --project shoppinglist-prod-857bb` で iOS の app ID を取って渡す) | <= 5 | > 30 x2 | 上位 issue のイベント数が 1 件で 100 を超えていたら、機能追加より先にその修正 issue を出す |
| 直近14日のFATALクラッシュissue数 (Android) | 上と同じコマンドで `--app-id` に `firebase apps:list --project shoppinglist-prod-857bb` の ANDROID の app ID を渡した topIssues の行数 | <= 5 | > 30 x2 | 上の iOS の行と同じ |
| 直近14日の新規顧客数 | `bash ~/.agents/skills/product-loop/scripts/read-dashboard-metric.sh --repo bannzai/shoppinglist --metric new_customers --field new_customers --days 14 --agg sum` の `VALUE` | >= 10 | < 5 x2 | 新規顧客が続いているのに有料化が 1 件も起きなければ、paywall の導線の見直しを改善 issue にする |

「直近14日の新規顧客数」は、`VALUE` をそのまま使わず、公開前の版から来た端末を除いた値で判定する (分け方は「決めたこと」の 2027-01-01 の行)。

平均評価は 2026-09-29 時点で 0 件のため判定基準に入れない。10 件を超えたら agent が `>= 4.0` / `< 3.5 x2` の行を足す。

## 必要な機能

- [x] 買い物リストの作成・チェック・並べ替え・複製・メモ・色分け・TTL による自動非表示
- [x] グループの作成・URL 招待・メンバー管理・デフォルトグループ
- [x] 店舗ごと・カテゴリごとの整理とカテゴリ順のソート
- [x] 写真・URL からのアイテム抽出と AI のカテゴリ分け、レシート保存
- [x] ホーム画面ウィジェット、リスト更新のプッシュ通知、お問い合わせ (Slack)
- [x] プレミアムの paywall (RevenueCat)
- [ ] 店舗の近くで知らせるリマインダーの公開 (実装済みだがコンパイル時のフラグで非表示。`documents/adr/0032`)
- [ ] iOS の App Check を DeviceCheck から App Attest へ移行 (#594)
- [x] ストアの評価依頼の導線 (OS 標準の in-app review を、アイテムを買ったにチェックした累計 10 回で 1 回だけ出す。#651、PR #659。iOS は 1.0.1 で公開済み、Android は 1.0.1 を 2026-12-30 に配信開始)

## デザインの方向

既存アプリのため Claude Design のモックは無い。現行の画面 (`documents/design-handoff-v2-*.md` で検証した v2 デザイン) を正とする。

## 決めたこと

| 日付 | 場面 | 決めたこと | 決めた人 |
| --- | --- | --- | --- |
| 2026-09-29 | 既存アプリへの後付け | 下書きを agent が作成。bannzai が直すか黙認する。しきい値は 2026-09-29 時点の実測 (評価 0 件、直近 14 日の ★1〜2 レビュー 0 件、直近 14 日の FATAL issue 0 件) を基準に「現状維持なら継続、明確に落ちたら打ち切り」で置いた | agent |
| 2026-10-11 | 無人ループ | Google Play の製品ページ (`https://play.google.com/store/apps/details?id=com.bannzai.shoppinglist`) が HTTP 200 で公開済みと実測したため、Android の FATAL クラッシュ issue 数を iOS と同じしきい値で判定基準に足した (2026-10-11 の実測 0 件) | agent |
| 2026-10-11 | 無人ループ | 公開 52 日で評価 0 件・レビュー 0 件のため、OS 標準の評価依頼を出す導線を改善 issue にした (#651)。依頼のタイミングは「アイテムを買ったにチェックした累計 10 回」とし、回数は定数で後から変えられるようにする | agent |
| 2026-10-11 | 無人ループ | 1.0 以降にマージされた改善 (PR #623・#643 等) のリリースは見送った。配布ワークフロー `flutter-deploy` が承認済みと同じ version 1.0.0 で TestFlight に拒否される (#650) こと、release-app skill の QA ゲートが root `unverified` と 11 feature `changed` で fail すること、iPhone Duo 対応 (#640) が進行中であることが理由。#650 のマージ後に QA ゲートを通してからリリースする | agent |
| 2026-10-12 | 無人ループ | リリースを再び見送った。#650 (version 1.0.1) と #640 (iPhone Duo) はマージ済みだが、QA ゲートが root `unverified`・11 feature `changed`・QA.md 無し 7 件で fail し、評価依頼の導線 (#651) が未マージで買い物リストの再 QA をもう一度やり直すことになるため。QA.md 無し 7 件は root QA.md の「QA 対象外」が箇条書きでゲートの表の書式と合っていないのが原因で、書式の修正を #655 にした。#651・#655 のマージ後に release-app skill の run-qa を 1 回で行う | agent |
| 2026-10-13 | 判定日 | 継続。判定基準の 3 行すべてが継続のしきい値内 (直近 14 日の ★1〜2 レビュー 0 件、FATAL クラッシュ issue は iOS 0 件・Android 0 件。`documents/loop/metrics-2026-10-13.json`)。ストアの公開版が 1.0 のままで評価 0 件のため、指標は「問題が起きていない」ことしか示しておらず、利用の有無は読めない。次の判定日 2026-10-27 までに 1.0.1 (評価依頼の導線を含む) をリリースし、ダウンロード数・課金の計測キーが入れば行を足す | agent |
| 2026-10-15 | 無人ループ | リリースを再び見送り、run-qa にも着手しなかった。マシンの負荷は下がった (load average 16.8) が、「ユーザー作業の一覧」#657 の確認の未チェック 2 件のうち「本番配布のビルドでレビューを送信できる」はリリース後にしか確かめられず、残る限りリリースに進めないため。QA を先に済ませても #657 の扱いが決まるまでに main の変更で QA がやり直しになる。bannzai がこの項目をリリース後の確認に移すか不要と判断した次の実行で、release-app の run-qa から進める。クラッシュの 2 指標はこのマシンの `firebase login` が外れて UNMEASURED (記録 issue #649 の 2026-10-15 のコメント) | agent |
| 2026-10-27 | 判定日 | 継続。判定基準の 3 行すべてが継続のしきい値内 (値は `documents/loop/metrics-2026-10-27.json`)。iOS の FATAL クラッシュ issue はどちらもウィジェット拡張の Firestore の後始末によるもので、修正を #718 で無人実装中。上位の issue のイベント数が転換の条件 (1 件で 100 超) に近づいているため、次の判定日までに #718 を含む版をリリースできるかを優先して見る。ストアの公開版は 1.0 のままで、リリースは「ユーザー作業の一覧」#657 の扱いが決まるまで止まっている | agent |
| 2026-11-16 | 無人実装 (#781) | Siri・ショートカットからのアイテムの追加は、端末がロックされていても実行できる (`authenticationPolicy` を `.alwaysAllowed` と明示)。料理中や運転中など手が使えない時に声だけで追加するのが目的のため。ロック中に持ち主以外が追加でき、返答に買い物リストの名前が出ることは、買い物リストの内容がセンシティブでない (`.claude/rules/firestore-rules-simplicity.md`) ことから受け入れた。`.requiresAuthentication` に変えればロックの解除を求める形に戻せる | agent |
| 2026-11-16 | 無人実装 (#781) | Siri・ショートカットからのアイテムの追加で、issue に無かった 3 点を決めた。(1) 名前は前後の空白と改行を落として書き込む。(2) オフラインの時は書き込みを溜めず、Firestore のエラーを返す (買い物リストがサーバーにあることを確かめてから書くため。溜めた書き込みは intent のプロセスが終わると消える)。(3) 追加できた時は「<名前>を<リスト名>に追加しました」を返し、ホーム画面のウィジェットを更新する。どれもコードの変更だけで変えられる | agent |
| 2026-12-27 | 無人実装 (#783) | 2026-11-16 に決めた「オフラインの時は書き込みを溜めず、Firestore のエラーを返す」(#781) を変えず、前提にした Firebase iOS SDK の挙動の出典を足した。サーバーを指定した読み取りは、サーバーに届かないとエラーになる ( https://github.com/firebase/firebase-ios-sdk/blob/12.19.3/Firestore/Source/Public/FirebaseFirestore/FIRFirestoreSource.h#L36-L41 )。メモリキャッシュに溜めた書き込みは、アプリの再起動をまたいで残らない ( https://github.com/firebase/firebase-ios-sdk/blob/12.19.3/Firestore/Source/Public/FirebaseFirestore/FIRLocalCacheSettings.h#L118-L119 )。どちらも SDK 12.19.3 のヘッダーの記述で、端末をオフラインにした実測はしていない | agent |
| 2026-12-28 | 判定日 | 継続 (判定日は 2026-11-10。ループが 2026-11-02 を最後に止まっていたため、この日に判定した)。判定基準の 3 行すべてが継続のしきい値内 (値は `documents/loop/metrics-2026-11-10.json`)。転換の条件 (上位 issue のイベント数が 1 件で 100 超) には iOS のウィジェット拡張のクラッシュが当たったままだが、修正 (#718、PR #722) は main にあり、発生しているのは公開版の 1.0.0 のため、修正 issue を重ねずリリースで届ける。リリースが進まない原因は、このリポジトリに GitHub Release・タグが 1 つも無く、週次リリース確認がリリース候補を出さないこと (`build-report.sh` の実行で確認)。公開済みの 1.0.0 の GitHub Release を作る issue を出し、次の週次リリース確認からリリース候補が出るようにする | agent |
| 2026-12-30 | 無人実装 (#854) | アカウントの削除を Functions に移す時に、issue に無かった 4 点を決めた。(1) 消した人がオーナーだったグループのオーナーは変えない (残ったメンバーがグループ名の変更とメンバーを外す操作をできないのは、今までと同じ)。(2) Apple / Google と連携したアカウントには、最後のサインインから 5 分を過ぎると再ログインを求める (Firebase のクライアント SDK の削除が直近のサインインを求めていた挙動を保つため)。(3) ゲストには再ログインを求めない (手段が無く、今までも求められなかったため)。(4) AI の機能の利用回数と有料プランの状態も消す (確認の画面が「ユーザー情報がすべて削除されます」と約束しているため)。どれもコードの変更だけで変えられる | agent |
| 2026-12-30 | PR #857 の確認 | アカウントを削除した人を、所属する全グループのメンバーの一覧からも外す。表示名だけを消すと、グループの人数に数えられたまま残り、オーナーも画面から外せなくなるため。外した人のカテゴリは、ほかのメンバーの取り込み元の候補にも出なくなる (データは残る) | owner |
| 2026-12-30 | 無人実装 (#859) | アカウントを削除した後に本人の文書を作り直さないようにする時に、issue に無かった 4 点を決めた。(1) 本人の `users` の文書が無い時は、`createGroup` もグループを作らない (この処理も `users` の文書を作るため、ほかの処理だけ止めても文書が戻る)。(2) サーバーの処理が書き込みを止めた時は「アカウントが見つかりません。サインインし直してください」をエラーとして返す。(3) アプリが認証のユーザーの有無を問い合わせられない時 (通信エラー) は、文書を作らず、サインアウトもせずに、今まで文書の作成に失敗した時と同じく起動中の画面のままにする (開き直すとやり直せる)。(4) アプリを開いたままの間に本人の文書が消えた時は、消えた時と、その後アプリを前面に戻すたびに認証のユーザーの有無を問い合わせ、無ければサインアウトしてサインインの画面に戻す。無いと分かるまでは起動中の画面のままにする (文書が消えた時点では削除の処理の途中で認証のユーザーが残っていることがあり、時間を決めて問い合わせ続けるより、本人が次に使う時に確かめれば足りるため)。どれもコードの変更だけで変えられる | agent |
| 2026-12-31 | 無人ループ | 週次リリース確認 (`weekly-release-check:2026-12-30`) で owner が「進める」を選んだ提案 P-2026-10-27-1 のとおり、判定基準に「直近14日の新規顧客数」の行を足した。レビューとクラッシュの 3 行は「問題が起きていない」ことしか示さず、利用の有無を読めないため。反映した日の実測は継続のしきい値を下回り、打ち切り条件には当たらない。このまま次の判定日 2027-01-05 を迎えると、転換か継続かを agent が判断する | owner |
| 2026-12-31 | 無人実装 (#858) | 連絡による削除の約束に、Slack・Google Analytics・Firebase Crashlytics・RevenueCat に送信済みの情報を含めたままにする。4 つとも 1 人分を削除する手段が公式の文書にあることを確かめ、手順を `documents/user-data-deletion-request.md` に書いた。ユーザー ID を特定できない場合と、ユーザー ID と結び付いていない情報は約束から除き、アカウントを削除する前にアプリの「お問い合わせ」から連絡するよう案内する。30 日は、削除の操作を行うまでの期限とする (Google Analytics の完全な削除に最長 63 日かかるため)。公開済みの 30 日の約束を守るため、アカウントの削除や有料プランの解約を案内しても期限までに行われない時も、外部のサービスの削除を行う。お問い合わせの Slack への通知の失敗を知らせる仕組みが無いため、受け付けの返信を 7 日以内に行い、7 日を過ぎても返信がない時はメールで連絡するよう案内する。文書の変更だけで変えられる | agent |
| 2026-12-31 | PR #872 の確認 | iPhone のホーム画面のウィジェットで付けたチェックを Firestore に書き込めなかった時は、後で送り直さず、ウィジェットを押す前の表示のままにする。確かめた原因は通信の失敗ではなく、サインインの前に起動したウィジェットの拡張が未サインインのまま動き続けることで、送り直しは原因の修正に要らず、古いチェックが後から届いてアプリでの変更を上書きする順序を作るため | owner |
| 2027-01-01 | 無人ループ | 判定基準の「直近14日の新規顧客数」は、公開前の版から来た端末を `VALUE` から除いて判定する。App Store の審査や TestFlight の端末は利用者ではないため。1.0.1 の公開 (2026-12-31 00:23 UTC) の前日に新規顧客が跳ね、その大半が、まだ公開していない 1.0.1 の iOS アプリから来ていた (RevenueCat の新規顧客を最初の版で分けて実測。審査と TestFlight のどちらの端末かは確かめていない)。除く前は継続のしきい値を満たすが、除くと下回り、打ち切り条件には当たらない。分け方は `rc api GET '/projects/<project_id>/charts/customers_new?start_date=<開始日>&end_date=<終了日>&resolution=0&segment=first_app_version'` (`<project_id>` は dashboard の `services/shoppinglist/service.json`。`rc charts show --filter` は値が変わらず使えない) で、版ごとの公開日 (UTC) より前の日の分を引く。開始日と終了日は、`VALUE` が合計した 14 日と同じにする。公開日は iOS は App Store の公開日 (`https://itunes.apple.com/lookup?id=6739724511&country=jp` の `currentVersionReleaseDate`。過去の版は GitHub Release の日付)、Android は Google Play の製品版に出した日 (記録 issue #649) を使い、どちらの OS から来たかは `segment=first_app_id` で確かめる (今回引いた日の分はすべて iOS)。公開日当日の分は、この日ごとの値では公開の前と後を分けられないため、引かずに数える。2026-12-19 のストアの画像の施策の前後比較にも同じ端末が混ざるため、同じ分を引いて読む。読み方だけの決定で、いつでも戻せる | agent |

## agent に任せること

文書に無い問いはすべて。RevenueCat の課金指標 (MRR・有効な購読・売上・新規顧客等) は bannzai/dashboard が日次で集めており、手元の API key 無しで `bash ~/.agents/skills/product-loop/scripts/read-dashboard-metric.sh --repo bannzai/shoppinglist --metric <指標> --field <列>` で読める (2026-10-27 に `STATUS=ok` を実測)。判定基準への行の追加は週次の承認に回す (`documents/loop/pending-proposals.md`)。App Store のダウンロード数・インプレッションは、aso-analytics-explorer skill が読める Sales and Reports ロールの App Store Connect API キー (`ASC_SALES_AND_REPORT_*`) が入った時に agent が判定基準へ足す (2026-10-11 時点の配布用キー `ASC_API_KEY_*` は Analytics Reports に 403 を返すことを実測)。Android は Google Play で公開済み (2026-10-11 実測) で、Google Play のレビューは castle の skill で取れるようになった時に行を足す。
