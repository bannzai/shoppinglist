# 0036. 写真・URL の読み取りとカテゴリ分けに Claude Haiku 5.5 を使う

## Status
Accepted (supersedes [[0020-gemini-2.5-flash-for-image-and-url-recognition]])

## Context
写真の読み取り (`generateShoppingListItemsFromImage`)・URL の読み取り (`generateShoppingListItemsFromURL`)・カテゴリ分け (`categorizeShoppingListItems`) は Gemini が処理していた。

- 2027-01-01、開発環境の写真の読み取りが `402 Payment Required (Your prepayment credits are depleted)` で失敗した (Issue #891)
- 使っていた `gemini-3.1-flash-lite` は 2027-05-07 に提供が終わる予定 (https://ai.google.dev/gemini-api/docs/deprecations )
- owner が「本番と開発の両方を Claude に変える」と決めた。料金には owner の Claude のプランに付く毎月の API クレジットを使う

100 万トークンの料金 (2027-01-01 時点):

| モデル | 入力 | 出力 |
|---|---|---|
| `gemini-3.1-flash-lite` (今まで) | $0.25 | $1.50 |
| `claude-haiku-5-5` (10 万トークンまでの依頼) | $0.10 | $0.50 |

出典: https://ai.google.dev/gemini-api/docs/pricing 、 https://platform.claude.com/docs/en/about-claude/pricing

## Decision
3 つの Functions のモデルを `claude-haiku-5-5` にし、GenKit の Anthropic プラグイン (`@genkit-ai/anthropic`) から呼ぶ。

- 写真の読み取りも GenKit の `ai.generate` と構造化出力にそろえ、Google の SDK と一時ファイルのアップロードをなくす
- `effort` は `low` にする。Haiku 5.5 は思考が既定で有効で `effort` の既定は `medium` (https://platform.claude.com/docs/en/build-with-claude/effort )。抽出と分類は軽い作業のため下げる
- 写真の形式は、クライアントの申告ではなく中身の先頭のバイト列で決める。クライアントは中身を常に JPEG に変換し、`mimeType` は元のファイルの拡張子から決めて送る。Claude API は申告と中身が違う写真を 400 で断る (実測: 中身が JPEG の写真を `image/png` として送ると `The image was specified using the image/png media type, but the image appears to be a image/jpeg image`)
- HEIC・HEIF は受け付けない。Claude API が対応する形式に無く (https://platform.claude.com/docs/en/build-with-claude/vision )、クライアントは JPEG しか送らない

### 実測
2027-01-01 に、Firebase Emulator の中で 3 つの Flow を `claude-haiku-5-5`・`effort: low` で実行し、すべて成功した。

| 入力 | 結果 | 入力 / 出力トークン | 料金 |
|---|---|---|---|
| 写真: 印字の日本語 4 件・3 件 | すべて一致 | 1312 / 33、1312 / 29 | 各 $0.00015 |
| 写真: 手書きのドイツ語 18 語 | 9 語が一致 | 1240 / 138 | $0.00019 |
| 写真: 手書きのインドネシア語 (崩れた字) | 誤読と、写真に無い品目がある | 1456 / 169 | $0.00023 |
| URL: レシピのページ 1 件 | 材料 6 件が一致 | 30201 / 83 | $0.0031 |
| カテゴリ分け: 6 件・100 件 | すべて分類 | 554 / 151、1532 / 2474 | $0.00013、$0.0014 |

Gemini (`gemini-3.1-flash-lite`) は同じ日に `402 Your prepayment credits are depleted` で呼べず、同じ写真での比較はしていない。手書きの日本語の写真も確かめていない。

## Consequences
- Google の前払い残高に依存しなくなる。Claude の利用枠が切れると 3 つの機能がすべて止まる
- 送信先が Anthropic に変わるため、プライバシーポリシー (`docs/PrivacyPolicy.md`) を本番の切り替えより先に公開する
- 読み取りの精度が足りない時は、`URL_RECOGNITION_MODEL`・`CATEGORIZE_MODEL` の環境変数か `claudeModelName` で上位のモデルに変えられる
