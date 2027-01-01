import { genkit } from "genkit";
import { anthropic } from "@genkit-ai/anthropic";
import { defineSecret } from "firebase-functions/params";

/** Claude API の API キー。Claude を呼ぶ Functions は onCallGenkit の secrets に指定する。 */
export const anthropicAPIKey = defineSecret("ANTHROPIC_API_KEY");

/**
 * 写真・URL の読み取りとカテゴリ分けに使うモデル。
 * 選定の根拠は documents/adr/0036-use-claude-haiku-for-ai-functions.md。
 */
export const claudeModelName = "anthropic/claude-haiku-5-5";

/** Claude を呼ぶ時の生成の設定。 */
export const claudeGenerationConfig = {
  // 思考と回答の合計の上限。上限の 100 件のカテゴリ分けが途中で切れず、
  // @anthropic-ai/sdk がストリーミングなしの呼び出しを断る大きさ (client.js の
  // calculateNonstreamingTimeout で約 21,333) より小さくする。
  maxOutputTokens: 16000,
  // 抽出と分類は軽い作業のため最小にする。
  output_config: { effort: "low" as const },
};

export const ai = genkit({
  plugins: [
    // 全 Functions がこのファイルを読み込むが、ANTHROPIC_API_KEY が環境変数に入るのは
    // secrets に指定した Functions の実行時だけ。キーが無いとプラグインは初期化で例外を投げるため、
    // その時は false (呼び出しの時までキーを求めない) を渡す。
    anthropic({ apiKey: process.env.ANTHROPIC_API_KEY || false }),
  ],
});
