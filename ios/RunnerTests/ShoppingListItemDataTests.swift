import XCTest

/// ウィジェットに出す行と「済み/全体」の件数が、入力用の空行を除いたアプリの画面の件数と合うことのテスト
class ShoppingListItemDataTests: XCTestCase {

  /// 確かめる値に関わらない項目を固定したアイテムを返す
  private func item(id: String, message: String, status: String) -> ShoppingListItemData {
    ShoppingListItemData(id: id, message: message, status: status, order: 0, color: nil)
  }

  /// 空白だけの行は位置と状態に関わらず除き、残す行の名前と並びは変えない
  func testBlankItemsAreExcludedFromRowsAndCounts() {
    let content = widgetListContent(
      firestoreItems: [
        item(id: "blankFirst", message: "", status: "unchecked"),
        item(id: "milk", message: "牛乳", status: "checked"),
        item(id: "blankChecked", message: " \u{3000}\n\t", status: "checked"),
        item(id: "bread", message: " パン ", status: "unchecked"),
        item(id: "blankLast", message: " ", status: "unchecked"),
      ],
      cachedItems: [],
      showCheckedItems: true
    )
    XCTAssertEqual(content.items.map(\.id), ["milk", "bread"])
    XCTAssertEqual(content.items.map(\.message), ["牛乳", " パン "])
    XCTAssertEqual(content.doneCount, 1)
    XCTAssertEqual(content.totalCount, 2)
  }

  /// 完了済みを行に出さない設定でも、件数には完了済みを含める
  func testCountsIncludeCheckedItemsHiddenFromRows() {
    let content = widgetListContent(
      firestoreItems: [
        item(id: "milk", message: "牛乳", status: "checked"),
        item(id: "bread", message: "パン", status: "unchecked"),
        item(id: "blank", message: "", status: "unchecked"),
      ],
      cachedItems: [],
      showCheckedItems: false
    )
    XCTAssertEqual(content.items.map(\.id), ["bread"])
    XCTAssertEqual(content.doneCount, 1)
    XCTAssertEqual(content.totalCount, 2)
  }

  /// Firestore に空行しか無い時は、キャッシュに残る古い品物を出さず、空のリストにする
  func testOnlyBlankFirestoreItemsDoNotFallBackToCache() {
    let content = widgetListContent(
      firestoreItems: [item(id: "blank", message: "", status: "unchecked")],
      cachedItems: [item(id: "cachedMilk", message: "牛乳", status: "checked")],
      showCheckedItems: true
    )
    XCTAssertTrue(content.items.isEmpty)
    XCTAssertEqual(content.doneCount, 0)
    XCTAssertEqual(content.totalCount, 0)
  }

  /// Firestore から 1 件も読めない時はキャッシュを使い、キャッシュの空行も除く
  func testCacheIsUsedWithoutBlankItemsWhenFirestoreReturnsNothing() {
    let content = widgetListContent(
      firestoreItems: [],
      cachedItems: [
        item(id: "cachedBlank", message: "", status: "unchecked"),
        item(id: "cachedMilk", message: "牛乳", status: "checked"),
      ],
      showCheckedItems: true
    )
    XCTAssertEqual(content.items.map(\.id), ["cachedMilk"])
    XCTAssertEqual(content.doneCount, 1)
    XCTAssertEqual(content.totalCount, 1)
  }

  /// Firestore にもキャッシュにもアイテムが無い時は、行も件数も空になる
  func testNoItemsAreEmpty() {
    let content = widgetListContent(firestoreItems: [], cachedItems: [], showCheckedItems: true)
    XCTAssertTrue(content.items.isEmpty)
    XCTAssertEqual(content.doneCount, 0)
    XCTAssertEqual(content.totalCount, 0)
  }
}
