import FirebaseAuth
import FirebaseCore
import FirebaseFirestore
import Foundation

/// 共有 Keychain の利用者の読み直しを直列にするロック。timeline の取得とトグルの intent は同じプロセスで重なって呼ぶため。
private let widgetCurrentUserLock = NSLock()

/// アプリでサインイン中の利用者の uid を返す。サインインしていない時は nil。
///
/// Firebase Auth が共有 Keychain から利用者を読むのは useUserAccessGroup を呼んだ時だけ
/// ( https://github.com/firebase/firebase-ios-sdk/blob/12.19.3/FirebaseAuth/Sources/Swift/Auth/Auth.swift#L1483-L1493 )で、
/// 拡張のプロセスが動いている間にアプリでサインイン・サインアウトしても currentUser は変わらない。そのため、Keychain の利用者と違う時に読み直す。
private func currentUserID() -> String? {
    widgetCurrentUserLock.lock()
    defer { widgetCurrentUserLock.unlock() }
    let auth = Auth.auth()
    do {
        if try auth.getStoredUser(forAccessGroup: widgetKeychainAccessGroup)?.uid != auth.currentUser?.uid {
            try auth.useUserAccessGroup(widgetKeychainAccessGroup)
        }
    } catch {
        print("[FirestoreService] stored user reload failed: \(error)")
    }
    return auth.currentUser?.uid
}

/// ユーザーが所属するグループの買い物リスト一覧を取得
@available(iOS 17.0, *)
func fetchFirestoreShoppingLists() async -> [ShoppingListEntity] {
    guard let userID = currentUserID(), let app = FirebaseApp.app() else { return [] }
    return await withWidgetFirestore(app: app) { db in
        do {
            let groupsSnapshot = try await db
                .collection("groups")
                .whereField("memberUserIDs", arrayContains: userID)
                .getDocuments()

            var entities: [ShoppingListEntity] = []
            for groupDoc in groupsSnapshot.documents {
                let groupData = groupDoc.data()
                let groupID = groupDoc.documentID
                let groupName = groupData["name"] as? String ?? ""

                let listsSnapshot = try await db
                    .collection("groups/\(groupID)/shoppingLists")
                    .getDocuments()

                for listDoc in listsSnapshot.documents {
                    let listData = listDoc.data()
                    entities.append(ShoppingListEntity(
                        id: listDoc.documentID,
                        name: listData["name"] as? String ?? "",
                        groupID: groupID,
                        groupName: groupName
                    ))
                }
            }
            return entities
        } catch {
            return []
        }
    }
}

/// 指定した買い物リストのアイテムを取得
func fetchFirestoreItems(groupID: String, shoppingListID: String) async -> [ShoppingListItemData] {
    guard currentUserID() != nil,
          let app = FirebaseApp.app(),
          let collectionPath = widgetItemsCollectionPath(groupID: groupID, shoppingListID: shoppingListID) else { return [] }
    return await withWidgetFirestore(app: app) { db in
        do {
            let snapshot = try await db
                .collection(collectionPath)
                .order(by: "order", descending: false)
                .limit(to: 20)
                .getDocuments()

            return snapshot.documents.compactMap { doc -> ShoppingListItemData? in
                let data = doc.data()
                guard let message = data["message"] as? String,
                      let status = data["status"] as? String,
                      let order = data["order"] as? Int else { return nil }
                return ShoppingListItemData(
                    id: doc.documentID,
                    message: message,
                    status: status,
                    order: order,
                    color: data["color"] as? String
                )
            }
        } catch {
            return []
        }
    }
}

/// アイテムのステータスを切り替え。groupID・shoppingListID はアイテムを取得したリストの ID を渡す。
/// 書き込めた時に true を返す。ID が不正な時・サインインしていない時・文書が存在しない時・オフラインの時は false を返す。
func toggleFirestoreItemStatus(groupID: String, shoppingListID: String, itemID: String, currentStatus: String) async -> Bool {
    guard currentUserID() != nil,
          let app = FirebaseApp.app(),
          let documentPath = widgetItemDocumentPath(groupID: groupID, shoppingListID: shoppingListID, itemID: itemID) else { return false }
    let newStatus = currentStatus == "checked" ? "unchecked" : "checked"
    return await withWidgetFirestore(app: app) { db in
        do {
            try await updateWidgetItemStatus(firestore: db, documentPath: documentPath, status: newStatus)
            return true
        } catch {
            return false
        }
    }
}
