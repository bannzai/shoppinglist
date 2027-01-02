# 0036. URL の読み取りとカテゴリ分けに Claude Haiku 5.5、写真の読み取りに Claude Sonnet 5.6 を使う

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
| `claude-sonnet-5-6` | $2 | $10 |

出典: https://ai.google.dev/gemini-api/docs/pricing 、 https://platform.claude.com/docs/en/about-claude/pricing

## Decision
URL の読み取りとカテゴリ分けは `claude-haiku-5-5`、写真の読み取りは `claude-sonnet-5-6` にし、GenKit の Anthropic プラグイン (`@genkit-ai/anthropic`) から呼ぶ。

- 写真の読み取りだけ上位のモデルにする。手書きの写真を正しく読めた割合が、`claude-haiku-5-5` では今までの Gemini より下がり、`claude-sonnet-5-6` では上がった (下の「実測」)。1 回の料金は Gemini の約 10 倍だが、本番の直近 30 日の回数 (13 回) では月 約 $0.06 で、owner がこの料金で使うと決めた (2027-01-02)
- 写真の読み取りも GenKit の `ai.generate` と構造化出力にそろえ、Google の SDK と一時ファイルのアップロードをなくす
- `effort` は `low` にする。Haiku 5.5 は思考が既定で有効で `effort` の既定は `medium` (https://platform.claude.com/docs/en/build-with-claude/effort )。抽出と分類は軽い作業のため下げる。写真の読み取りでは、Sonnet 5.6 を `medium` に上げても正しく読めた語は増えなかった
- 写真の形式は、クライアントの申告ではなく中身の先頭のバイト列で決める。クライアントは中身を常に JPEG に変換し、`mimeType` は元のファイルの拡張子から決めて送る。Claude API は申告と中身が違う写真を 400 で断る (実測: 中身が JPEG の写真を `image/png` として送ると `The image was specified using the image/png media type, but the image appears to be a image/jpeg image`)
- 受け付ける写真の大きさの上限を、10MB から下げる。Claude API の上限は base64 にした後の大きさで決まる (値と計算は `generateShoppingListItemsFromImage/function.ts` の `maxImageBytes`)。クライアントは長い辺 1000 ピクセルの JPEG に縮めてから送るため、アプリからの写真は上限に届かない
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

手書きの写真 4 枚 (英語・イタリア語・ドイツ語・インドネシア語の計 48 語) を 2 回ずつ読み取り、延べ 96 語のうち正しく読めた数を比べた。Claude の行は、Flow が送る本文のモデルと `effort` だけを差し替えて Claude API を直接呼んだ結果で、Gemini の行は開発環境の Function を呼んだ結果。

| モデル | 正しく読めた語 | 1 回の料金の平均 |
|---|---|---|
| `claude-haiku-5-5`・`effort: low` | 66 | $0.00024 |
| `claude-haiku-5-5`・`effort: medium` | 75 | $0.00040 |
| `claude-haiku-5-5`・`effort: high` | 80 | $0.00054 |
| `claude-sonnet-5-6`・`effort: low` | 92 | $0.0047 |
| `claude-sonnet-5-6`・`effort: medium` | 91 | $0.0047 |
| `gemini-3.1-flash-lite` (開発環境の従来の実装) | 85 | 約 $0.0005 (トークン数を取得できないため見積もり) |

写真のモデルを決めた後、2027-01-02 に、写真の Flow を Firebase Emulator の中で `claude-sonnet-5-6`・`effort: low`・`output_config.format` で実行し、すべて成功した。

| 入力 | 結果 | 入力 / 出力トークン | 料金 |
|---|---|---|---|
| 印字の日本語 4 件・3 件 | すべて一致 | 1311 / 33、1311 / 29 | $0.0030、$0.0029 |
| 手書きのドイツ語 18 語 | 17 語が一致 | 1239 / 422 | $0.0067 |
| 手書きのインドネシア語 13 語 (崩れた字) | 11 語が一致 | 1455 / 566 | $0.0086 |
| 無地 | 空配列で成功 | 905 / 29 | $0.0021 |

手書きの日本語の写真は確かめていない。

## Consequences
- Google の前払い残高に依存しなくなる。Claude の利用枠が切れると 3 つの機能がすべて止まる
- 送信先が Anthropic に変わるため、プライバシーポリシー (`docs/PrivacyPolicy.md`) を本番の切り替えより先に公開する
- 読み取りの精度が足りない時は、`URL_RECOGNITION_MODEL`・`CATEGORIZE_MODEL` の環境変数で上位のモデルに変えられる。`@genkit-ai/anthropic` 0.8.0 が構造化出力に対応するモデルとして登録していないモデル (`claude-sonnet-5-6` 等) にする時は、写真の読み取りと同じく形を `output_config.format` で渡す
