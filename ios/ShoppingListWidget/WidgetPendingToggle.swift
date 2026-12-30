import Foundation

/// Firestore へ書き込めたことをまだ確かめていない切り替えの一覧を置く UserDefaults のキー。
/// 値は groupID・shoppingListID・itemID・currentStatus (押す前の状態) を持つ辞書の JSON の配列で、アプリ (lib/features/home_widget/pending_widget_toggles.dart) が読む。
private let widgetPendingToggleKey = "widget_pending_toggle"

/// 一覧の読み取りから書き込みまでを直列にするロック。続けて押された切り替えは同じプロセスで重なって実行されるため、
/// 直列にしないと後の書き込みが前の 1 件を消す。
private let widgetPendingToggleLock = NSLock()

/// 一覧を読み、change で変えた結果を書き戻す。以前の版が書いた 1 件だけの辞書など、配列として読めない値は空の一覧として扱う。
private func updatePendingToggles(userDefaults: UserDefaults, change: (inout [[String: String]]) -> Void) {
    widgetPendingToggleLock.lock()
    defer { widgetPendingToggleLock.unlock() }
    var pendingToggles = userDefaults.string(forKey: widgetPendingToggleKey)
        .flatMap { try? JSONDecoder().decode([[String: String]].self, from: Data($0.utf8)) } ?? []
    change(&pendingToggles)
    guard !pendingToggles.isEmpty, let encoded = try? JSONEncoder().encode(pendingToggles) else {
        userDefaults.removeObject(forKey: widgetPendingToggleKey)
        return
    }
    userDefaults.set(String(decoding: encoded, as: UTF8.self), forKey: widgetPendingToggleKey)
}

/// ウィジェットのキャッシュにあるアイテムの状態を、currentStatus から切り替えた後の状態にする。
private func toggleCachedItemStatus(userDefaults: UserDefaults, groupID: String, shoppingListID: String, itemID: String, currentStatus: String) {
    let key = "widget_items_\(groupID)_\(shoppingListID)"
    guard let jsonString = userDefaults.string(forKey: key),
          var items = try? JSONDecoder().decode([ShoppingListItemData].self, from: Data(jsonString.utf8)),
          let index = items.firstIndex(where: { $0.id == itemID }) else { return }
    items[index].status = currentStatus == "checked" ? "unchecked" : "checked"
    if let encoded = try? JSONEncoder().encode(items) {
        userDefaults.set(String(decoding: encoded, as: UTF8.self), forKey: key)
    }
}

/// アイテムの切り替えを writeToFirestore で書き込み、書き込めなかった切り替えをアプリが後で反映できるように UserDefaults に残す。
///
/// writeToFirestore は書き込めた時に true を返す。書き込みの途中で拡張のプロセスが止められても切り替えを失わないよう、
/// 書き込みの前に記録し、書き込めた時に消す。同じアイテムの記録は最後に押した 1 件だけを持つ。
func toggleWidgetItem(
    userDefaults: UserDefaults,
    groupID: String,
    shoppingListID: String,
    itemID: String,
    currentStatus: String,
    writeToFirestore: () async -> Bool
) async {
    let pendingToggle = [
        "groupID": groupID,
        "shoppingListID": shoppingListID,
        "itemID": itemID,
        "currentStatus": currentStatus,
    ]
    updatePendingToggles(userDefaults: userDefaults) { pendingToggles in
        pendingToggles.removeAll {
            $0["groupID"] == groupID && $0["shoppingListID"] == shoppingListID && $0["itemID"] == itemID
        }
        pendingToggles.append(pendingToggle)
    }
    toggleCachedItemStatus(
        userDefaults: userDefaults,
        groupID: groupID,
        shoppingListID: shoppingListID,
        itemID: itemID,
        currentStatus: currentStatus
    )
    if await writeToFirestore() {
        updatePendingToggles(userDefaults: userDefaults) { pendingToggles in
            // 書き込みを待つ間に同じアイテムがもう一度押された時は、後の記録を残す
            pendingToggles.removeAll { $0 == pendingToggle }
        }
    }
}
