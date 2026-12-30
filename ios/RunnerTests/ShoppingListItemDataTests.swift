import XCTest

/// ウィジェットに出す行と「済み/全体」の件数が、入力用の空行を除いたアプリの画面の件数と合うことのテスト
class ShoppingListItemDataTests: XCTestCase {

  /// 確かめる値に関わらない項目を固定したアイテムを返す
  private func item(id: String, message: String, status: String) -> ShoppingListItemData {
    ShoppingListItemData(id: id, message: message, status: status, order: 0, color: nil)
  }

  func testBlankItemsAreExcludedFromRowsAndCounts() {
    let content = widgetListContent(
      storedItems: [
        item(id: "blankFirst", message: "", status: "unchecked"),
        item(id: "milk", message: "牛乳", status: "checked"),
        item(id: "blankChecked", message: " \u{3000}\n\t", status: "checked"),
        item(id: "bread", message: " パン ", status: "unchecked"),
        item(id: "blankLast", message: " ", status: "unchecked"),
      ],
      showCheckedItems: true
    )
    XCTAssertEqual(content.items.map(\.id), ["milk", "bread"])
    XCTAssertEqual(content.items.map(\.message), ["牛乳", " パン "])
    XCTAssertEqual(content.doneCount, 1)
    XCTAssertEqual(content.totalCount, 2)
  }

  func testCountsIncludeCheckedItemsHiddenFromRows() {
    let content = widgetListContent(
      storedItems: [
        item(id: "milk", message: "牛乳", status: "checked"),
        item(id: "bread", message: "パン", status: "unchecked"),
        item(id: "blank", message: "", status: "unchecked"),
      ],
      showCheckedItems: false
    )
    XCTAssertEqual(content.items.map(\.id), ["bread"])
    XCTAssertEqual(content.doneCount, 1)
    XCTAssertEqual(content.totalCount, 2)
  }

  func testOnlyBlankItemsOrNoItemsAreEmpty() {
    for storedItems in [[], [item(id: "blank", message: "", status: "unchecked")]] {
      let content = widgetListContent(storedItems: storedItems, showCheckedItems: true)
      XCTAssertTrue(content.items.isEmpty)
      XCTAssertEqual(content.doneCount, 0)
      XCTAssertEqual(content.totalCount, 0)
    }
  }
}
