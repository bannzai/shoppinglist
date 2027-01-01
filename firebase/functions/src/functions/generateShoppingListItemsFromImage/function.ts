import admin from "firebase-admin";
import { FieldValue } from "firebase-admin/firestore";
import { getDownloadURL } from "firebase-admin/storage";
import { logger } from "firebase-functions";
import { onCallGenkit } from "firebase-functions/https";
import { toJsonSchema } from "genkit/schema";
import * as z from "zod";
import {
  ai,
  anthropicAPIKey,
  claudeGenerationConfig,
} from "../utils/genkit";
import { currentAuthUID } from "../utils/currentAuthUID";
import {
  missingUserErrorMessage,
  userDocumentExists,
} from "../utils/userDocument";
import { appAuthPolicy } from "../utils/authPolicy";
import { assertNotInMaintenance } from "../../lib/maintenance/firebase-functions-maintenance-guard";
import { readMaintenanceState } from "../utils/maintenance";
import {
  hasPremiumEntitlement,
  revenueCatSecretApiKey,
} from "../utils/premium";
import { DataResponseSchema, ErrorResponseSchema } from "../../entity/response";
import { UserAIUsageData } from "../../entity/ai_usage";
import { ShoppingListItemsSchema } from "../../entity/shopping_list_items";

const ResponseSchema = z.union([
  DataResponseSchema.extend({
    data: ShoppingListItemsSchema,
  }),
  ErrorResponseSchema,
]);

/**
 * 画像の最大バイトサイズ。
 * Claude API が受け取れる画像は base64 にした後で 10MB までで (https://platform.claude.com/docs/en/build-with-claude/vision)、
 * base64 は元の 4/3 倍になるため、元のバイト数ではその 3/4 にする。
 */
const maxImageBytes = 7_500_000;

/**
 * 写真の読み取りに使うモデル。手書きの字の読み取りは claudeModelName より正確。
 * 選定の根拠は documents/adr/0036-use-claude-haiku-for-ai-functions.md。
 */
const imageRecognitionModel = "anthropic/claude-sonnet-5-6";

/**
 * 写真の読み取りの生成の設定。
 * @genkit-ai/anthropic 0.8.0 はこのモデルを構造化出力に対応するモデルとして登録しておらず
 * (lib/models.js の KNOWN_MODELS)、output.schema だけでは Claude API に形が渡らないため、format で渡す。
 */
const imageRecognitionConfig = {
  ...claudeGenerationConfig,
  output_config: {
    ...claudeGenerationConfig.output_config,
    format: {
      type: "json_schema" as const,
      schema: {
        ...toJsonSchema({ schema: ShoppingListItemsSchema.strict() }),
        $schema: undefined,
      },
    },
  },
};

/** 無料ユーザーのAI画像認識月次上限。 */
const freeMonthlyImageRecognitionLimit = 5;

/** プレミアムユーザーのAI画像認識月次上限。 */
const premiumMonthlyImageRecognitionLimit = 50;

/** Firestore document IDに使える文字のみ許可（`/` を拒否）。 */
const firestoreIDPattern = /^[A-Za-z0-9_-]{1,128}$/;

/** 1つの買い物リストに保存する元画像の上限枚数（Issue #530 の仕様）。超過分は古い順に削除する。 */
const maxSourceImagesPerShoppingList = 5;

/** グループメンバーシップ検証用。 */
interface GroupData {
  memberUserIDs: string[];
}

/**
 * 画像の先頭のバイト列から MIME type を返す。Claude API が受け取れる JPEG・PNG・WebP 以外は null。
 * クライアントは元のファイルの拡張子から決めた mimeType を送るが、中身は常に JPEG に変換している。
 * Claude API には中身と一致する media_type を渡すため、申告値ではなく中身で決める。
 */
function detectImageMIMEType(imageBytes: Buffer): string | null {
  if (imageBytes.subarray(0, 3).equals(Buffer.from([0xff, 0xd8, 0xff]))) {
    return "image/jpeg";
  }
  if (imageBytes.subarray(0, 4).equals(Buffer.from([0x89, 0x50, 0x4e, 0x47]))) {
    return "image/png";
  }
  if (
    imageBytes.toString("latin1", 0, 4) === "RIFF" &&
    imageBytes.toString("latin1", 8, 12) === "WEBP"
  ) {
    return "image/webp";
  }
  return null;
}

/**
 * 手書きメモ画像から買い物リストアイテムを生成するFunction。
 *
 * ## 検証用パラメータ例
 * ```json
 * {
 *   "mimeType": "image/jpeg",
 *   "base64Image": "<base64エンコードされた画像データ>",
 *   "groupID": "group-id",
 *   "shoppingListID": "list-id"
 * }
 * ```
 *
 * ## 制限
 * - 認証必須。本人の users の文書が無い (アカウントを削除した) 時は NG を返し、利用回数を書かず AI も呼ばない
 * - 画像: JPEG/PNG/WebP、7.5MB以下
 * - 月次利用上限: 無料5回、プレミアム50回（UTC基準）
 * - groupID / shoppingListID（任意・両方セットで指定）: 指定すると生成に使った
 *   元画像を買い物リストに保存する（Issue #530）。グループメンバーのみ。
 *   保存済みの元画像が上限（5枚）を超えると古い順に削除される。
 */
const generateShoppingListItemsFromImageFlow = ai.defineFlow(
  {
    name: "generateShoppingListItemsFromImage",
    inputSchema: z.object({
      // 配布済みのクライアントが送る。画像の形式は中身から決めるため参照しない。
      mimeType: z.string(),
      base64Image: z.string(),
      // 元画像の保存先の買い物リスト。旧バージョンのクライアントは送らないため optional。
      groupID: z.string().regex(firestoreIDPattern).optional(),
      shoppingListID: z.string().regex(firestoreIDPattern).optional(),
    }),
    outputSchema: ResponseSchema,
  },
  async (input: {
    mimeType: string;
    base64Image: string;
    groupID?: string;
    shoppingListID?: string;
  }) => {
    const { base64Image, groupID, shoppingListID } = input;

    // 認証チェック（クライアントからの回避を防ぐため Function 側で強制）
    const uid = currentAuthUID();
    if (!uid) {
      return {
        result: "NG" as const,
        error: { message: "認証されていません" },
      };
    }

    // メンテナンス中は Claude を呼ぶ前に断る (利用回数も数えない)。
    // 状態を読めない時は通常どおり動かす (castle の service-maintenance-setup skill)
    await assertNotInMaintenance(readMaintenanceState);

    // 入力検証: 画像サイズ
    const imageBytes = Buffer.from(base64Image, "base64");
    if (imageBytes.length === 0 || imageBytes.length > maxImageBytes) {
      return {
        result: "NG" as const,
        error: { message: "画像サイズが制限を超えています" },
      };
    }

    // 入力検証: 画像の形式
    const imageMIMEType = detectImageMIMEType(imageBytes);
    if (imageMIMEType == null) {
      return {
        result: "NG" as const,
        error: { message: "画像形式がサポートされていません" },
      };
    }

    const firestore = admin.firestore();

    // 元画像の保存先が指定された場合は、AI利用回数を消費する前に
    // グループメンバーであることと対象リストの存在を検証する。
    if ((groupID == null) !== (shoppingListID == null)) {
      return {
        result: "NG" as const,
        error: { message: "groupID と shoppingListID は両方指定してください" },
      };
    }
    if (groupID != null && shoppingListID != null) {
      const groupDoc = await firestore
        .collection("groups")
        .doc(groupID)
        .get();
      const groupData = groupDoc.data() as GroupData | undefined;
      if (!groupData || !groupData.memberUserIDs.includes(uid)) {
        return {
          result: "NG" as const,
          error: { message: "グループのメンバーではありません" },
        };
      }

      const listDoc = await firestore
        .collection("groups")
        .doc(groupID)
        .collection("shoppingLists")
        .doc(shoppingListID)
        .get();
      if (!listDoc.exists) {
        return {
          result: "NG" as const,
          error: { message: "対象の買い物リストが存在しません" },
        };
      }
    }

    // サーバー管理データからプレミアム判定（クライアントの申告値は信用しない）
    const isPremium = await hasPremiumEntitlement(uid);
    const monthlyLimit = isPremium
      ? premiumMonthlyImageRecognitionLimit
      : freeMonthlyImageRecognitionLimit;

    const now = new Date();
    const yearMonth = now.toISOString().slice(0, 7);
    const aiUsageRef = firestore
      .collection("users")
      .doc(uid)
      .collection("aiUsage")
      .doc(yearMonth);

    // 上限判定とカウント更新は同一トランザクション内で実施
    // 冪等にしない理由: 月次利用上限を正確に適用するため、成功リクエストごとに1回だけ加算する必要がある。
    const limitCheckResult = await firestore.runTransaction(async (tx) => {
      if (!(await userDocumentExists({ transaction: tx, userID: uid }))) {
        return { isUserMissing: true as const };
      }
      const aiUsageDoc = await tx.get(aiUsageRef);
      const aiUsageData = aiUsageDoc.data() as UserAIUsageData | undefined;
      const used = aiUsageData?.imageRecognitionCount ?? 0;
      if (used >= monthlyLimit) {
        return { isLimitReached: true as const };
      }

      if (aiUsageDoc.exists) {
        tx.update(aiUsageRef, {
          imageRecognitionCount: FieldValue.increment(1),
          serverUpdatedDateTime: FieldValue.serverTimestamp(),
        });
      } else {
        tx.set(aiUsageRef, {
          id: yearMonth,
          userID: uid,
          imageRecognitionCount: 1,
          serverCreatedDateTime: FieldValue.serverTimestamp(),
          serverUpdatedDateTime: FieldValue.serverTimestamp(),
        });
      }
      return { isLimitReached: false as const };
    });

    if (limitCheckResult.isUserMissing) {
      return {
        result: "NG" as const,
        error: { message: missingUserErrorMessage },
      };
    }

    if (limitCheckResult.isLimitReached) {
      // 月次上限の発動を Cloud Logging から確認できるように記録する (Issue #524)。
      logger.warn("generateShoppingListItemsFromImage: monthly limit reached", {
        uid,
        yearMonth,
        monthlyLimit,
        isPremium,
      });
      return {
        result: "NG" as const,
        error: {
          message: `画像読み取りの月間利用回数（${monthlyLimit}回）に達しました`,
        },
      };
    }

    try {
      const parsedOutput = ShoppingListItemsSchema.safeParse(
        (
          await ai.generate({
            model: imageRecognitionModel,
            config: imageRecognitionConfig,
            prompt: [
              {
                media: {
                  url: `data:${imageMIMEType};base64,${imageBytes.toString("base64")}`,
                  contentType: imageMIMEType,
                },
              },
              {
                text: "この画像の手書きの箇条書きの買い物リストの内容を文字列の配列で出力してください。内容は買い物リストです",
              },
            ],
            output: {
              schema: ShoppingListItemsSchema,
              // 形は config の format で渡すため、プロンプトへの形の指示の追記を止める。
              constrained: false,
              instructions: false,
            },
          })
        ).output
      );
      if (!parsedOutput.success) {
        throw new Error("買い物リストの生成に失敗しました");
      }

      // 生成に使った元画像を買い物リストに保存する（Issue #530）。
      // 主目的のアイテム抽出を巻き添えにしないため、保存の失敗はログに残して
      // 抽出結果はそのまま返す。
      if (groupID != null && shoppingListID != null) {
        try {
          await saveSourceImage({ groupID, shoppingListID, uid, imageBytes });
        } catch (error) {
          logger.error(
            "generateShoppingListItemsFromImage: saveSourceImage failed",
            {
              uid,
              groupID,
              shoppingListID,
              errorName: error instanceof Error ? error.name : "unknown",
              errorMessage:
                error instanceof Error ? error.message : String(error),
            }
          );
        }
      }

      return {
        result: "OK",
        status: 200,
        data: parsedOutput.data,
      } as z.infer<typeof ResponseSchema>;
    } catch (error) {
      // 機密データ（base64Image / APIキー）はログに出力しない
      logger.error("generateShoppingListItemsFromImage failed", {
        uid,
        yearMonth,
        errorName: error instanceof Error ? error.name : "unknown",
        errorMessage: error instanceof Error ? error.message : String(error),
      });
      return {
        result: "NG",
        error: {
          message:
            error instanceof Error
              ? error.message
              : "買い物リストの生成に失敗しました",
        },
      } as z.infer<typeof ResponseSchema>;
    }
  }
);

module.exports = onCallGenkit(
  {
    authPolicy: appAuthPolicy("generateShoppingListItemsFromImage"),
    secrets: [anthropicAPIKey, revenueCatSecretApiKey],
  },
  generateShoppingListItemsFromImageFlow
);

/**
 * 「写真から追加」の元画像を Storage に保存し、メタデータを買い物リストの
 * sourceImages サブコレクションに作成する（Issue #530）。
 * 保存後、作成日時の新しい順で maxSourceImagesPerShoppingList 枚を超えた分
 * （古い元画像）をドキュメント・Storage ファイルともに削除する。
 *
 * 冪等ではない: 呼び出しごとに新しい sourceImageID を採番して保存する。
 * 同一画像の再送を判別する手段がなく、超過分の削除で総量を抑える設計のため。
 */
async function saveSourceImage({
  groupID,
  shoppingListID,
  uid,
  imageBytes,
}: {
  groupID: string;
  shoppingListID: string;
  uid: string;
  imageBytes: Buffer;
}): Promise<void> {
  const sourceImagesRef = admin
    .firestore()
    .collection("groups")
    .doc(groupID)
    .collection("shoppingLists")
    .doc(shoppingListID)
    .collection("sourceImages");
  const sourceImageRef = sourceImagesRef.doc();
  const storagePath = `groups/${groupID}/shoppingLists/${shoppingListID}/sourceImages/${sourceImageRef.id}.jpeg`;
  const file = admin.storage().bucket().file(storagePath);
  await file.save(imageBytes, {
    // クライアントは base64CompressImage で常に JPEG に圧縮して送るため固定。
    metadata: { contentType: "image/jpeg" },
  });
  // Admin SDK の file.save() は firebaseStorageDownloadTokens を生成しないため、
  // getDownloadURL を呼んでダウンロードトークンを生成しておく（uploadReceiptImage と
  // 同じ仕組み。これを省くとクライアントの getDownloadURL がトークン無し URL を返し
  // 画像が表示できない）。戻り値の URL は Firestore に保存せず、表示時にクライアントが
  // storagePath から都度取得する設計のため破棄する。
  // Storage Emulator では Admin SDK の getDownloadURL が
  // "Permission denied. No READ permission." で失敗する既知の制約があるためスキップする。
  // Emulator ではクライアント側の getDownloadURL がトークンを生成するため表示に支障はない。
  if (process.env.FUNCTIONS_EMULATOR !== "true") {
    await getDownloadURL(file);
  }
  await sourceImageRef.set({
    id: sourceImageRef.id,
    groupID,
    shoppingListID,
    userID: uid,
    storagePath,
    createdDateTime: FieldValue.serverTimestamp(),
    updatedDateTime: FieldValue.serverTimestamp(),
    serverCreatedDateTime: FieldValue.serverTimestamp(),
    serverUpdatedDateTime: FieldValue.serverTimestamp(),
  });

  // 上限を超えた古い元画像を削除する。Storage → Firestore の順で消し、
  // Storage 削除に失敗した場合はドキュメントを残して次回の保存時に再削除できるようにする。
  const snapshot = await sourceImagesRef
    .orderBy("createdDateTime", "desc")
    .get();
  for (const excessDoc of snapshot.docs.slice(maxSourceImagesPerShoppingList)) {
    const excessStoragePath = (excessDoc.data() as { storagePath?: string })
      .storagePath;
    if (excessStoragePath != null) {
      await admin
        .storage()
        .bucket()
        .file(excessStoragePath)
        .delete({ ignoreNotFound: true });
    }
    await excessDoc.ref.delete();
  }
}
