import Foundation

/// Firestore へ書き込めたことをまだ確かめていない切り替えの一覧を置く UserDefaults のキー。書くのはウィジェットだけ。
/// 値は id (押した操作ごとに一意)・groupID・shoppingListID・itemID・currentStatus (押す前の状態) を持つ辞書の JSON の配列で、
/// アプリ (lib/features/home_widget/pending_widget_toggles.dart) が読む。
private let widgetPendingToggleKey = "widget_pending_toggle"

/// アプリが Firestore に反映した切り替えの id の JSON の配列を置く UserDefaults のキー。書くのはアプリだけ。
/// UserDefaults はプロセスをまたいで読み取りから書き込みまでを排他できないため、1 つの値を両方から書くと、同時に書いた時に片方が消える。
private let widgetAppliedToggleIDsKey = "widget_applied_toggle_ids"

/// 切り替えの一覧とアイテムのキャッシュの、それぞれの読み取りから書き込みまでを直列にするロック。
/// 続けて押された切り替えは同じプロセスで重なって実行されるため、直列にしないと後の書き込みが前の 1 件を消す。
private let widgetPendingToggleLock = NSLock()

/// widgetItemLastWrites の読み書きを直列にするロック。
private let widgetItemLastWritesLock = NSLock()

/// アイテムごとの、最後に押した切り替えの id と、その Firestore への書き込み。同じアイテムの書き込みが重なると、先に押した方が
/// 後から成功して最後の状態を巻き戻すため、前の書き込みを待つのに使う。キーはグループ・買い物リスト・アイテムの ID をつないだパス。
/// task の値は、この切り替えか、これが飛ばされた時は前の切り替えを、このプロセスが書き込めたかどうか。
private var widgetItemLastWrites: [String: (toggleID: String, task: Task<Bool, Never>)] = [:]

/// 押す前の状態から、押した後の状態を返す。
func toggledItemStatus(currentStatus: String?) -> String {
    currentStatus == "checked" ? "unchecked" : "checked"
}

/// 一覧のうち、アプリがまだ反映していない切り替えを返す。
/// 以前の版が書いた 1 件だけの辞書など、配列として読めない値は空の一覧として扱う。
private func loadPendingToggles(userDefaults: UserDefaults) -> [[String: String]] {
    let appliedToggleIDs = userDefaults.string(forKey: widgetAppliedToggleIDsKey)
        .flatMap { try? JSONDecoder().decode(Set<String>.self, from: Data($0.utf8)) } ?? []
    return (userDefaults.string(forKey: widgetPendingToggleKey)
        .flatMap { try? JSONDecoder().decode([[String: String]].self, from: Data($0.utf8)) } ?? [])
        .filter { !appliedToggleIDs.contains($0["id"] ?? "") }
}

/// アプリがまだ反映していない切り替えの一覧を、change で変えた結果に書き換える。
private func updatePendingToggles(userDefaults: UserDefaults, change: (inout [[String: String]]) -> Void) {
    widgetPendingToggleLock.lock()
    defer { widgetPendingToggleLock.unlock() }
    var pendingToggles = loadPendingToggles(userDefaults: userDefaults)
    change(&pendingToggles)
    guard !pendingToggles.isEmpty, let encoded = try? JSONEncoder().encode(pendingToggles) else {
        userDefaults.removeObject(forKey: widgetPendingToggleKey)
        return
    }
    userDefaults.set(String(decoding: encoded, as: UTF8.self), forKey: widgetPendingToggleKey)
}

/// Firestore から読んだリストのアイテムに、まだ書き込めていない切り替えを重ねて返す。
///
/// オフラインの時の getDocuments はメモリのキャッシュから切り替える前の状態を返すことがあり
/// ( https://firebase.google.com/docs/firestore/manage-data/enable-offline )、そのまま出すと押したチェックが元に戻って見える。
func itemsWithPendingToggles(
    items: [ShoppingListItemData],
    userDefaults: UserDefaults,
    groupID: String,
    shoppingListID: String
) -> [ShoppingListItemData] {
    let pendingToggles = loadPendingToggles(userDefaults: userDefaults)
        .filter { $0["groupID"] == groupID && $0["shoppingListID"] == shoppingListID }
    return items.map { item in
        guard let pendingToggle = pendingToggles.first(where: { $0["itemID"] == item.id }) else { return item }
        var toggledItem = item
        toggledItem.status = toggledItemStatus(currentStatus: pendingToggle["currentStatus"])
        return toggledItem
    }
}

/// ウィジェットのキャッシュにあるアイテムの状態を、currentStatus から切り替えた後の状態にする。
private func toggleCachedItemStatus(userDefaults: UserDefaults, groupID: String, shoppingListID: String, itemID: String, currentStatus: String) {
    widgetPendingToggleLock.lock()
    defer { widgetPendingToggleLock.unlock() }
    let key = "widget_items_\(groupID)_\(shoppingListID)"
    guard let jsonString = userDefaults.string(forKey: key),
          var items = try? JSONDecoder().decode([ShoppingListItemData].self, from: Data(jsonString.utf8)),
          let index = items.firstIndex(where: { $0.id == itemID }) else { return }
    items[index].status = toggledItemStatus(currentStatus: currentStatus)
    if let encoded = try? JSONEncoder().encode(items) {
        userDefaults.set(String(decoding: encoded, as: UTF8.self), forKey: key)
    }
}

/// アイテムの切り替えを writeToFirestore で書き込み、書き込めなかった切り替えをアプリが後で反映できるように UserDefaults に残す。
///
/// writeToFirestore は書き込めた時に true を返す。書き込みの途中で拡張のプロセスが止められても切り替えを失わないよう、
/// 書き込みの前に記録し、書き込めた時に消す。同じアイテムの記録は最後に押した 1 件だけを持つ。
/// 同じアイテムの書き込みは 1 つずつ行い、待つ間にもう一度押された切り替えと、待つ間にアプリが反映した切り替えは書き込まない。
/// ただし前の書き込みが成功した時は、アプリが反映した最後の状態を前の状態で上書きしたかもしれないため、反映済みでも書き込む。
func toggleWidgetItem(
    userDefaults: UserDefaults,
    groupID: String,
    shoppingListID: String,
    itemID: String,
    currentStatus: String,
    writeToFirestore: @escaping () async -> Bool
) async {
    let pendingToggleID = UUID().uuidString
    updatePendingToggles(userDefaults: userDefaults) { pendingToggles in
        pendingToggles.removeAll {
            $0["groupID"] == groupID && $0["shoppingListID"] == shoppingListID && $0["itemID"] == itemID
        }
        pendingToggles.append([
            "id": pendingToggleID,
            "groupID": groupID,
            "shoppingListID": shoppingListID,
            "itemID": itemID,
            "currentStatus": currentStatus,
        ])
    }
    toggleCachedItemStatus(
        userDefaults: userDefaults,
        groupID: groupID,
        shoppingListID: shoppingListID,
        itemID: itemID,
        currentStatus: currentStatus
    )
    _ = await widgetItemLastWritesLock.withLock {
        let itemPath = "\(groupID)/\(shoppingListID)/\(itemID)"
        let previousWriteTask = widgetItemLastWrites[itemPath]?.task
        let writeTask = Task {
            let isPreviousWritten = await previousWriteTask?.value ?? false
            let isLastToggle = widgetItemLastWritesLock.withLock { widgetItemLastWrites[itemPath]?.toggleID == pendingToggleID }
            let isPending = loadPendingToggles(userDefaults: userDefaults).contains { $0["id"] == pendingToggleID }
            guard isLastToggle, isPending || isPreviousWritten else { return isPreviousWritten }
            guard await writeToFirestore() else { return false }
            updatePendingToggles(userDefaults: userDefaults) { pendingToggles in
                pendingToggles.removeAll { $0["id"] == pendingToggleID }
            }
            return true
        }
        widgetItemLastWrites[itemPath] = (toggleID: pendingToggleID, task: writeTask)
        return writeTask
    }.value
}
