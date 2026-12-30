import Foundation

/// ウィジェットが扱う買い物リストのアイテム。UserDefaults のキャッシュの JSON の 1 要素でもある。
struct ShoppingListItemData: Identifiable, Codable {
    let id: String
    let message: String
    var status: String
    let order: Int
    let color: String?

    var isChecked: Bool {
        status == "checked"
    }
}

/// Firestore と UserDefaults のキャッシュから、ウィジェットに出す行と「済み/全体」の件数を返す。
/// キャッシュを使うのは、Firestore から 1 件も読めなかった時 (firestoreItems が空) だけ。
/// 入力用の空行 (message が空白だけ) は、アプリの画面の件数 (Flutter 側 shoppingListItemMetrics) と同じく行にも件数にも含めない。
/// 空行しか無いリストは Firestore から読めているので、キャッシュに切り替えず空のリストとして返す。
/// 件数は、完了済みを行に出さない設定 (showCheckedItems が false) でも完了済みを含めて数える。
func widgetListContent(
    firestoreItems: [ShoppingListItemData],
    cachedItems: @autoclosure () -> [ShoppingListItemData],
    showCheckedItems: Bool
) -> (items: [ShoppingListItemData], doneCount: Int, totalCount: Int) {
    let namedItems = (firestoreItems.isEmpty ? cachedItems() : firestoreItems)
        .filter { !$0.message.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    return (
        items: showCheckedItems ? namedItems : namedItems.filter { !$0.isChecked },
        doneCount: namedItems.filter { $0.isChecked }.count,
        totalCount: namedItems.count
    )
}
