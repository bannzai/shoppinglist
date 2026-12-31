# 連絡を受けて、外部のサービスから利用者 1 人分のデータを削除する手順

`docs/AccountDeletion.md` と `docs/PrivacyPolicy.md` は、連絡による削除を受け付けると利用者に約束している。その約束のうち、Slack・Google Analytics・Firebase Crashlytics・RevenueCat に送信済みの情報を削除する手順と、できない範囲を書く。アプリのデータベース (Firestore) と写真 (Storage) の削除は、この手順書の範囲に含めない。

各サービスの仕様は 2026-12-31 に公式の文書を読んで確かめた。**実際の利用者のデータで削除を実行したことは無い。** 「未確認」と書いた点は、公式の文書に記載が見つからなかったか、試していない。

## 結論

| サービス | 1 人分の削除 | 要る識別子 | 完了までの時間 |
| --- | --- | --- | --- |
| Slack | できる | Firebase Authentication のユーザー ID と、お問い合わせの ID (Firestore の `inquiries` の文書の ID) | 時間の記載は無い |
| Google Analytics | できる | ユーザー ID | 最長 63 日 |
| Firebase Crashlytics | できる (v1alpha の API) | ユーザー ID | 通常 24 時間以内 |
| RevenueCat | できる | ユーザー ID | 非同期。時間の記載は無い |

4 つとも手段があるため、約束から外すサービスは無い。ただし、どれも識別子が分からなければ削除できない。識別子と結び付いていない情報も削除できない (下の「削除できない情報」)。

## 1. 識別子を特定する

アプリは `lib/features/resolver/auth.dart` で、Firebase Authentication のユーザー ID を RevenueCat (`Purchases.logIn`)・Crashlytics (`setUserIdentifier`)・Analytics (`setUserId`) に渡している。3 つのサービスで使う識別子はこの 1 つ。アプリには、利用者が自分のユーザー ID を見る画面が無い。

| 連絡の状況 | 特定の方法 |
| --- | --- |
| アプリの「お問い合わせ」から届いた | `inquiries` の文書と Slack の通知に、ユーザー ID とお問い合わせの ID が入っている (`firebase/functions/src/functions/submitInquiry/function.ts`)。ゲストもこの方法で特定できる |
| アカウントの削除の前に、メールで届いた | Firebase Authentication のユーザーをメールアドレスで探す。見つからない時 (ゲスト、登録と違うアドレスからの連絡、Apple の「メールを非公開」) は、アプリの「お問い合わせ」から送ってもらう |
| アカウントの削除の後に、メールで届いた | 同じメールアドレスの `inquiries` の文書があれば、その `userID` を使う。バージョン 1.0 のアプリで削除した人と、削除の後に別の端末から情報が再び保存された人は、`users/{userID}/privates` の文書が残っているため、その `email` でも探せる。`firebase/firestore.indexes.json` に `privates` を横断して検索する索引は無いため、全件を読んで `email` を比べる |
| 上のどれでも見つからず、有料プランを購入していた | ストアの注文の番号を聞き、RevenueCat で探す。RevenueCat は App User ID・Transaction ID・Email Attribute・Order ID (iOS のみ。In-App Purchase Key の設定が要る) の完全一致で顧客を探せる ( https://www.revenuecat.com/docs/dashboard-and-metrics/customer-lists )。本番のプロジェクトにこの設定があるかは未確認 |

アカウントが残っておらず、どの方法でも見つからない時は、ユーザー ID が分からないため 4 つのサービスのどれからも削除できない。その旨を返信する。

`inquiries` の `email` は利用者が入力した値で、本人のものかを確かめていない。連絡元のメールアドレスと一致することと、本人からの請求であることを確かめてから削除する。

### 同じ人の別のユーザー ID を探す

1 人が複数のユーザー ID を持つことがある。ゲストで使った後に使用済みの Apple / Google アカウントへサインインし直すと、ユーザー ID が変わる (`lib/features/settings/components/account_link_section.dart`)。前のユーザー ID で送った情報は、4 つのサービスに残る。

- 同じメールアドレスの `inquiries` を全件見て、別の `userID` が無いかを確かめる
- 受け付けの返信で、ゲストで使ったことと、アカウントを作り直したことがあるかを聞く
- 見つかったユーザー ID ごとに、下の「サービスごとの手順」を行う。あったはずなのに特定できない分は、削除できないことを返信する

### お問い合わせの見落としを防ぐ

`submitInquiry` は、Slack への通知に失敗してもお問い合わせを保存し、利用者には成功を返す。失敗したお問い合わせは `inquiries` の `slackNotified` が `false` になるだけで、知らせる仕組みは無い。このため `docs/AccountDeletion.md` では、7 日を過ぎても返信がない時はメールで連絡するよう案内している。

- 削除の連絡を受けたら、7 日以内に受け付けたことを返信する
- 削除の連絡を処理する時は、`inquiries` を `slackNotified == false` で検索し、届いていない削除の連絡が他に無いかも見る

## 2. 削除の順番

1. 利用者がアカウントを削除したことを確かめる。アプリを使い続けると、`Purchases.logIn`・`setUserId`・`setUserIdentifier` が再び呼ばれ、同じユーザー ID の情報がまた送られる。アカウントが残っている時は、先にアプリから削除してもらうよう返信する。連絡から 30 日の期限までに削除されなければ、残っていても 3 と 4 を行い、使い続けた分は再び送られることを伝える
2. 有料プランを契約中なら、先にストアで解約してもらう。解約されない時も、連絡から 30 日の期限までに 3 と 4 を行い、定期購入と請求はストアで続くため本人が解約する必要があることを伝える。RevenueCat の顧客を削除しても、ストアの定期購入は解約されない ( https://www.revenuecat.com/docs/dashboard-and-metrics/customer-profile )
3. Google Analytics・Crashlytics・RevenueCat から削除する
4. Slack から削除する。お問い合わせの ID で探すため、Firestore の `inquiries` の文書より先に消す

## 3. サービスごとの手順

### Slack

本人が送ったお問い合わせの通知と、そのスレッドに添付した `inquiry_snapshot_<お問い合わせの ID>.json` を削除する。ほかの人の添付に本人の情報が入っていれば、それも削除する。どちらも、お問い合わせの Bot が投稿したもの。

- 本人が送ったものの探し方: `inquiries` をユーザー ID で検索して全件の ID を出し、お問い合わせのチャンネルをその ID で検索する。続けて、チャンネルをユーザー ID でも検索する。通知は Firestore への保存より先に送るため、保存に失敗したお問い合わせは Slack にだけ残る。担当者がスレッドに返信やメモを書いていれば、それも消す
- ほかの人が送ったものの探し方: 添付の写しには、送った人が入っているグループの全員の表示名とユーザー ID が入る (`firebase/functions/src/entity/snapshot.ts`)。`inquiries` の全件を読み、`snapshotJson` に請求した人のユーザー ID を含むものを選ぶ (`snapshotJson` は JSON を 1 つの文字列にしたもので、ユーザー ID との完全一致の条件では選べない)。該当するお問い合わせは、添付のファイルだけを消し (同じ写しは Firestore の `snapshotJson` にも残る)、ほかの人の通知の本文は残す。チャンネルの添付のうち、ファイル名の ID が `inquiries` に無いものは、ファイルを開いてユーザー ID を含むかを確かめる
- 画面で消す: ワークスペースのオーナーと管理者は、チャンネル内のメンバーのメッセージを削除できる。削除したメッセージは復元できない ( https://slack.com/help/articles/202395258-Edit-or-delete-messages )。Bot の投稿にも当てはまるかは、この文書に記載が無く未確認。ファイルは、オーナーと管理者が、パブリックチャンネルと自分が参加しているプライベートチャンネルのものを削除できる ( https://slack.com/help/articles/218159688 )
- API で消す: `chat.delete` は、Bot token では「その Bot が投稿したメッセージ」だけを削除できる。スコープは `chat:write` ( https://docs.slack.dev/reference/methods/chat.delete )。ファイルは `files.delete` で削除する ( https://docs.slack.dev/reference/methods/files.delete )。スコープの `files:write` は、アプリとしてファイルをアップロード・編集・削除する権限 ( https://docs.slack.dev/reference/scopes/files.write )。どちらのスコープも、今の投稿と添付が使っているもの (`firebase/functions/src/functions/utils/slack.ts`)。通知の `ts` とファイルの ID は保存していないため、Slack の画面のリンクから取る
- 親のメッセージを消すと、スレッドの返信とファイルも消えるかは未確認。通知とファイルを別々に消し、両方が消えたことを見て確かめる
- フリープランでは、メッセージとファイルは 90 日か 1 年の設定した期間で削除される ( https://slack.com/help/articles/203457187-Customize-data-retention-in-Slack )。使っているワークスペースのプランと設定、表示されなくなった古い通知を手で消せるかは未確認

### Google Analytics

- 画面で消す: 「探索」の「ユーザー エクスプローラ」で、「有効なユーザー ID」がユーザー ID と一致する行を選び、ユーザーを削除するアイコンを押す。プロパティの編集者以上の役割が要る。探索には 24 時間以内に表示されなくなり、63 日以内に完全に削除される。取り消しはできない ( https://support.google.com/analytics/answer/9283607 )
- API で消す: `POST https://analyticsadmin.googleapis.com/v1alpha/properties/<プロパティ ID>:submitUserDeletion` に `{"userId": "<ユーザー ID>"}` を送る。`https://www.googleapis.com/auth/analytics.edit` のスコープが要る。要求を受け付けた時刻より前のデータが対象になる ( https://developers.google.com/analytics/devguides/config/admin/v1/rest/v1alpha/properties/submitUserDeletion )
- BigQuery に書き出したデータが、この操作で消えるかは未確認。本番の Firebase プロジェクトの BigQuery にデータセットは 0 件 (2026-12-31 に `bq ls` で確認) のため、今は対象が無い。書き出しを始めたら、この手順に BigQuery の削除を足す

### Firebase Crashlytics

- API で消す: `DELETE https://firebasecrashlytics.googleapis.com/v1alpha/projects/<プロジェクト番号>/apps/<Firebase のアプリ ID>/users/<ユーザー ID>/crashReports` を、本文を空にして送る。iOS と Android はアプリ ID が別のため、それぞれに送る。通常 24 時間以内に、そのユーザー ID のクラッシュの記録がすべて削除される。`https://www.googleapis.com/auth/cloud-platform` か `https://www.googleapis.com/auth/firebase` のスコープが要る ( https://firebase.google.com/docs/reference/crashlytics/rest/v1alpha/projects.apps.users/deleteCrashReports )
- 要る IAM の権限はこの文書に記載が無く、手元の認証情報で通るかも未確認。v1alpha のため、形が変わることがある
- API が使えない時は、Firebase のサポートに依頼する。公式の文書が、ユーザー ID に結び付いた記録の削除の窓口としてサポートを挙げている ( https://firebase.google.com/docs/crashlytics/flutter/customize-crash-reports )
- 削除しなくても、クラッシュの記録と識別子は 90 日保持された後、削除の処理が始まる ( https://firebase.google.com/support/privacy )

### RevenueCat

- 画面で消す: 顧客をユーザー ID で探し、顧客のページの下部の「Manage」から削除する。購入の履歴も消える。公式の文書は、画面か API での削除で顧客のデータがすべて消え、GDPR の消去の請求に足りるとしている ( https://www.revenuecat.com/docs/dashboard-and-metrics/customer-profile )。新しい API キーは要らない
- API で消す: v2 の `DELETE https://api.revenuecat.com/v2/projects/<プロジェクト ID>/customers/<ユーザー ID>`。`customer_information:customers:read_write` の権限を持つキーが要る ( https://www.revenuecat.com/docs/api-v2/customer )。今あるキーがこの権限を持つかは未確認
- 削除は非同期。v2 の Get a customer が 404 を返せば完了している。v1 の Get or Create Customer は、顧客がいないと作ってしまうため、確認に使わない (出典は上の顧客のページの文書)

## 削除できない情報

- ユーザー ID と結び付いていない記録。アプリはインスタンスの ID を保存していないため、本人の記録を探せない
  - Google Analytics: ユーザー ID を設定しても、記録済みのイベントには影響しない ( https://firebase.google.com/docs/analytics/userid )。一方、同じセッションの中でサインインした時は、サインインの前のイベントもそのユーザー ID に関連付くとする文書もある ( https://support.google.com/analytics/answer/9213390 )。関連付いたイベントが、ユーザー ID での削除で消えるかは未確認。ユーザー ID と仮名の ID を対応付ける機能は提供されていない ( https://support.google.com/analytics/answer/9283607 )
  - Firebase Crashlytics: 削除の API は、指定したユーザー ID に関連付いた記録だけを消す (出典は上の API の文書)。ユーザー ID を渡す前のクラッシュの記録に、後から ID が付くかは未確認
- 識別子を特定できない人の情報 (上の「識別子を特定する」)

`docs/AccountDeletion.md` と `docs/PrivacyPolicy.md` の約束は、この 2 つを除いた範囲で書いている。
