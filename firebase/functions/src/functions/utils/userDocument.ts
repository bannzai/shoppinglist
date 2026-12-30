import admin from "firebase-admin";

/** 本人の users の文書が無い時に、書き込みを止めた Function が返すエラーの文言。 */
export const missingUserErrorMessage =
  "アカウントが見つかりません。サインインし直してください";

/**
 * 本人の `users/{userID}` の文書があるかを、書き込みと同じトランザクションの中で読む。
 *
 * アカウントを削除した後も、発行済みの ID トークンは期限まで使えるため、削除した人の文書を作り直さないように
 * 書き込みの前に確かめる。deleteAccount は users の文書を先に消してから残りを探すため、トランザクションは
 * 「文書を消す前に確定し、後の削除で消える」か「文書が無いのを見て書かない」のどちらかになる
 * (トランザクションの直列化: https://firebase.google.com/docs/firestore/transaction-data-contention )。
 *
 * `npm run genkit:start` (package.json が GENKIT_ENV=dev を渡す) の検証用のユーザーは users の文書を持たないため、
 * 文書があるものとして扱う。
 */
export async function userDocumentExists({
  transaction,
  userID,
}: {
  transaction: FirebaseFirestore.Transaction;
  userID: string;
}): Promise<boolean> {
  if (process.env.GENKIT_ENV === "dev") {
    return true;
  }
  return (
    await transaction.get(admin.firestore().collection("users").doc(userID))
  ).exists;
}
