import admin from "firebase-admin";
import { FieldValue } from "firebase-admin/firestore";
import { logger } from "firebase-functions";
import { onCallGenkit } from "firebase-functions/https";
import * as z from "zod";
import { ai } from "../utils/genkit";
import { currentAuthUID } from "../utils/currentAuthUID";
import { appAuthPolicy } from "../utils/authPolicy";
import { DataResponseSchema, ErrorResponseSchema } from "../../entity/response";
import { groupUserProfileDocumentID } from "../../entity/group_user_profile";

/** アカウントの削除の結果。OK は渡す値を持たない。再ログインが要る NG だけが statusCode を持つ。 */
const ResponseSchema = z.union([
  DataResponseSchema.extend({
    data: z.object({}),
  }),
  ErrorResponseSchema,
]);

/**
 * 最後のサインインからこの秒数を過ぎた呼び出しには再ログインを求める。
 * 5 分は、Firebase の公式ドキュメントが auth_time で直近のサインインを確かめる例の値に合わせた。
 * https://firebase.google.com/docs/auth/admin/manage-cookies
 */
const recentLoginSeconds = 5 * 60;

/**
 * 呼び出し元の ID トークンについて、削除の前に再ログインが要るかを返す。
 * クライアント SDK の削除は直近のサインインを求めるが、Admin SDK はサインインしていないユーザーも操作できるため、
 * ここで判定する。
 * https://firebase.google.com/docs/auth/flutter/manage-users
 * https://firebase.google.com/docs/auth/admin/manage-users
 * ゲスト (匿名) は再ログインする手段が無いため求めない。ゲストの ID トークンの identities が空であることは、
 * Auth エミュレーターの発行した ID トークンで確かめた。
 */
function requiresRecentLogin(
  token: admin.auth.DecodedIdToken | undefined,
): boolean {
  // identities が無い時も空と同じにゲストとして扱う。再ログインを求めると、手段の無いゲストが削除できなくなるため。
  if (!token || Object.keys(token.firebase.identities ?? {}).length === 0) {
    return false;
  }
  return Date.now() / 1000 - token.auth_time > recentLoginSeconds;
}

/** Firebase Authentication のユーザーを消す。既に消えている時は何もしない。 */
async function deleteAuthUser({ userID }: { userID: string }): Promise<void> {
  try {
    await admin.auth().deleteUser(userID);
  } catch (error) {
    if ((error as { code?: string }).code !== "auth/user-not-found") {
      throw error;
    }
  }
}

/**
 * グループのメンバーの一覧から本人を外し、本人の表示名の文書を消す。
 * 所属するグループはメンバーの一覧から探すため、片方だけが済むと、やり直しの時に表示名の文書を見つけられない。
 * 両方を 1 つのトランザクションで書く。
 */
async function leaveGroup({
  groupRef,
  userID,
}: {
  groupRef: FirebaseFirestore.DocumentReference;
  userID: string;
}): Promise<void> {
  await admin.firestore().runTransaction(async (transaction) => {
    transaction.update(groupRef, {
      memberUserIDs: FieldValue.arrayRemove(userID),
      updatedDateTime: FieldValue.serverTimestamp(),
      serverUpdatedDateTime: FieldValue.serverTimestamp(),
    });
    transaction.delete(
      groupRef
        .collection("userProfiles")
        .doc(groupUserProfileDocumentID({ groupID: groupRef.id, userID })),
    );
  });
}

/** 本人が所属する全グループから、本人を外す。 */
async function leaveAllGroups({ userID }: { userID: string }): Promise<void> {
  await Promise.all(
    (
      await admin
        .firestore()
        .collection("groups")
        .where("memberUserIDs", "array-contains", userID)
        .get()
    ).docs.map((groupDoc) => leaveGroup({ groupRef: groupDoc.ref, userID })),
  );
}

/**
 * 呼び出し元のアカウントと、本人の個人情報を持つ文書を削除するFunction。
 *
 * 消すのは、所属する全グループの本人の userProfiles の文書、users/{userID} の文書とその下のすべての
 * サブコレクション、Firebase Authentication のユーザー。所属する全グループの memberUserIDs からも本人を外す。
 * グループの共有のデータ (買い物リスト・アイテム・カテゴリ等) と groups の文書は、他のメンバーが使うため消さない。
 * 本人がオーナーのグループの ownerUserID も変えない。
 *
 * ## 検証用パラメータ例
 * ```json
 * {}
 * ```
 *
 * ## 制限
 * - 認証必須。Apple / Google と連携したアカウントは、直近のサインインが無いと statusCode 401 の NG を返し、
 *   何も消さない
 * - 冪等。途中で失敗しても認証のユーザーが最後まで残るため、同じ呼び出しをやり直すと残りが消える
 */
const deleteAccountFlow = ai.defineFlow(
  {
    name: "deleteAccount",
    inputSchema: z.object({}),
    outputSchema: ResponseSchema,
  },
  async () => {
    const uid = currentAuthUID();
    if (!uid) {
      return {
        result: "NG" as const,
        error: { message: "認証されていません" },
      };
    }

    if (requiresRecentLogin(ai.currentContext()?.auth?.token)) {
      return {
        result: "NG" as const,
        statusCode: 401,
        error: { message: "アカウントを削除するには、再ログインしてください" },
      };
    }

    try {
      const firestore = admin.firestore();
      const userRef = firestore.collection("users").doc(uid);
      await leaveAllGroups({ userID: uid });
      // 他の Function は users の文書が無ければ本人のデータを書かない (utils/userDocument.ts)。
      // 先に消すことで、この後に探すサブコレクションとグループに、本人のデータが新しく増えない。
      await userRef.delete();
      await firestore.recursiveDelete(userRef);
      // 1 回目に探した後から users の文書を消すまでの間に、別の端末で参加したグループから外す。
      await leaveAllGroups({ userID: uid });
      await deleteAuthUser({ userID: uid });

      return {
        result: "OK" as const,
        data: {},
      };
    } catch (error) {
      logger.error("deleteAccount failed", { uid, error });
      return {
        result: "NG" as const,
        error: { message: "アカウントの削除に失敗しました" },
      };
    }
  },
);

module.exports = onCallGenkit(
  {
    authPolicy: appAuthPolicy("deleteAccount"),
  },
  deleteAccountFlow,
);
