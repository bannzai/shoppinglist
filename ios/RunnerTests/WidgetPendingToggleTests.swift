import XCTest

/// ウィジェットで押したチェックが、Firestore へ書き込めなかった時にアプリへ渡す一覧に残ることのテスト
class WidgetPendingToggleTests: XCTestCase {

  /// テストごとに空の UserDefaults を返す。App Group の本物の保存先には触れない。
  private func makeUserDefaults() -> UserDefaults {
    let suiteName = "widget-pending-toggle-\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
    return UserDefaults(suiteName: suiteName)!
  }

  /// アプリが読む一覧を返す。一覧が保存されていない時は nil。
  private func pendingToggles(userDefaults: UserDefaults) throws -> [[String: String]]? {
    try userDefaults.string(forKey: "widget_pending_toggle")
      .map { try JSONDecoder().decode([[String: String]].self, from: Data($0.utf8)) }
  }

  /// リスト l1 のアイテムを押し、Firestore への書き込みの成否を succeeds にする
  private func toggle(userDefaults: UserDefaults, itemID: String, currentStatus: String, succeeds: Bool) async {
    await toggleWidgetItem(
      userDefaults: userDefaults,
      groupID: "g1",
      shoppingListID: "l1",
      itemID: itemID,
      currentStatus: currentStatus
    ) { succeeds }
  }

  /// 一覧の 1 件の形
  private func record(itemID: String, currentStatus: String) -> [String: String] {
    ["groupID": "g1", "shoppingListID": "l1", "itemID": itemID, "currentStatus": currentStatus]
  }

  /// 書き込みに失敗した状態で続けて押した 2 品が、どちらも残る
  func testAllFailedTogglesAreKept() async throws {
    let userDefaults = makeUserDefaults()
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    await toggle(userDefaults: userDefaults, itemID: "rice", currentStatus: "checked", succeeds: false)
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [
      record(itemID: "tea", currentStatus: "unchecked"),
      record(itemID: "rice", currentStatus: "checked"),
    ])
  }

  /// 重なって実行された切り替えも 1 件も失わない
  func testConcurrentFailedTogglesAreKept() async throws {
    let userDefaults = makeUserDefaults()
    await withTaskGroup(of: Void.self) { group in
      for index in 0..<50 {
        group.addTask {
          await self.toggle(userDefaults: userDefaults, itemID: "item\(index)", currentStatus: "unchecked", succeeds: false)
        }
      }
    }
    XCTAssertEqual(
      Set(try XCTUnwrap(pendingToggles(userDefaults: userDefaults)).compactMap { $0["itemID"] }),
      Set((0..<50).map { "item\($0)" })
    )
  }

  /// 書き込めた切り替えは残らず、前に失敗したほかのアイテムの記録は残る
  func testSucceededToggleIsRemovedAndOthersRemain() async throws {
    let userDefaults = makeUserDefaults()
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    await toggle(userDefaults: userDefaults, itemID: "rice", currentStatus: "unchecked", succeeds: true)
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [record(itemID: "tea", currentStatus: "unchecked")])
    // 前に失敗した同じアイテムを押し直して書き込めたら、古い記録が後から新しい状態を上書きしない
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "checked", succeeds: true)
    XCTAssertNil(try pendingToggles(userDefaults: userDefaults))
  }

  /// 同じアイテムを続けて押した時は、最後の 1 件だけが残る
  func testLastToggleOfSameItemWins() async throws {
    let userDefaults = makeUserDefaults()
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "checked", succeeds: false)
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [record(itemID: "tea", currentStatus: "checked")])
  }

  /// 書き込みの途中で拡張が止められても失わないよう、書き込みの前に記録とキャッシュの更新が済んでいる。
  /// 途中で同じアイテムがもう一度押された時は、先の書き込みが成功しても後の記録を消さない
  func testToggleIsRecordedBeforeWriteAndLaterToggleSurvives() async throws {
    let userDefaults = makeUserDefaults()
    userDefaults.set(
      #"[{"id":"tea","message":"Tea","status":"unchecked","order":0},{"id":"rice","message":"Rice","status":"unchecked","order":1}]"#,
      forKey: "widget_items_g1_l1"
    )
    var recordedDuringWrite: [[String: String]]?
    var cachedStatusesDuringWrite: [String]?
    await toggleWidgetItem(
      userDefaults: userDefaults,
      groupID: "g1",
      shoppingListID: "l1",
      itemID: "tea",
      currentStatus: "unchecked"
    ) {
      recordedDuringWrite = try? pendingToggles(userDefaults: userDefaults)
      cachedStatusesDuringWrite = userDefaults.string(forKey: "widget_items_g1_l1")
        .flatMap { try? JSONDecoder().decode([ShoppingListItemData].self, from: Data($0.utf8)) }?
        .map(\.status)
      await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "checked", succeeds: false)
      return true
    }
    XCTAssertEqual(recordedDuringWrite, [record(itemID: "tea", currentStatus: "unchecked")])
    XCTAssertEqual(cachedStatusesDuringWrite, ["checked", "unchecked"])
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [record(itemID: "tea", currentStatus: "checked")])
  }

  /// 以前の版が書いた 1 件だけの辞書が残っていても、新しい切り替えを記録できる
  func testLegacySingleRecordIsReplaced() async throws {
    let userDefaults = makeUserDefaults()
    userDefaults.set(
      #"{"groupID":"g1","shoppingListID":"l1","itemID":"old","currentStatus":"unchecked"}"#,
      forKey: "widget_pending_toggle"
    )
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [record(itemID: "tea", currentStatus: "unchecked")])
  }
}
