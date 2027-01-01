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
- 写真の形式は、クライアントの申告ではなく中身の先頭のバイト列で決める。クライアントは中身を常に JPEG に変換し、`mimeType` は元のファイルの拡張子から決めて送る。申告と中身が違う画像を Claude API がどう扱うかは公式の文書に記述が無く未確認のため、一致させて渡す
- HEIC・HEIF は受け付けない。Claude API が対応する形式に無く (https://platform.claude.com/docs/en/build-with-claude/vision )、クライアントは JPEG しか送らない

### 実測
読み取りの結果・トークン数・1 回あたりの料金は未計測。Gemini (`gemini-3.1-flash-lite`) は 2027-01-01 に手元のキーで呼んでも `402 Your prepayment credits are depleted` で、同じ写真での比較ができない。

## Consequences
- Google の前払い残高に依存しなくなる。Claude の利用枠が切れると 3 つの機能がすべて止まる
- 送信先が Anthropic に変わるため、プライバシーポリシー (`docs/PrivacyPolicy.md`) を本番の切り替えより先に公開する
- 読み取りの精度が足りない時は、`URL_RECOGNITION_MODEL`・`CATEGORIZE_MODEL` の環境変数か `claudeModelName` で上位のモデルに変えられる
