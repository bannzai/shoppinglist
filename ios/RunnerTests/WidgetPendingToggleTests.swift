import XCTest

/// ウィジェットで押したチェックが、Firestore へ書き込めなかった時にアプリへ渡す一覧に残ることのテスト
class WidgetPendingToggleTests: XCTestCase {

  /// テストごとに空の UserDefaults を返す。App Group の本物の保存先には触れない。
  private func makeUserDefaults() -> UserDefaults {
    let suiteName = "widget-pending-toggle-\(UUID().uuidString)"
    addTeardownBlock { UserDefaults.standard.removePersistentDomain(forName: suiteName) }
    return UserDefaults(suiteName: suiteName)!
  }

  /// アプリが読む一覧を、押すたびに変わる id を除いて返す。一覧が保存されていない時は nil。
  private func pendingToggles(userDefaults: UserDefaults) throws -> [[String: String]]? {
    try storedToggles(userDefaults: userDefaults)?.map { $0.filter { $0.key != "id" } }
  }

  /// 保存されている一覧をそのまま返す。一覧が保存されていない時は nil。
  private func storedToggles(userDefaults: UserDefaults) throws -> [[String: String]]? {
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

  /// 重なって実行された切り替えも、一覧とキャッシュのどちらからも 1 件も失わない
  func testConcurrentFailedTogglesAreKept() async throws {
    let userDefaults = makeUserDefaults()
    userDefaults.set(
      String(decoding: try JSONEncoder().encode((0..<50).map {
        ShoppingListItemData(id: "item\($0)", message: "item", status: "unchecked", order: $0, color: nil)
      }), as: UTF8.self),
      forKey: "widget_items_g1_l1"
    )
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
    XCTAssertEqual(
      try JSONDecoder().decode(
        [ShoppingListItemData].self,
        from: Data(XCTUnwrap(userDefaults.string(forKey: "widget_items_g1_l1")).utf8)
      ).filter(\.isChecked).count,
      50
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

  /// 書き込みの途中で拡張が止められても失わないよう、書き込みの前に記録とキャッシュの更新が済んでいる
  func testToggleIsRecordedBeforeWrite() async throws {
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
      recordedDuringWrite = try? self.pendingToggles(userDefaults: userDefaults)
      cachedStatusesDuringWrite = userDefaults.string(forKey: "widget_items_g1_l1")
        .flatMap { try? JSONDecoder().decode([ShoppingListItemData].self, from: Data($0.utf8)) }?
        .map(\.status)
      return true
    }
    XCTAssertEqual(recordedDuringWrite, [record(itemID: "tea", currentStatus: "unchecked")])
    XCTAssertEqual(cachedStatusesDuringWrite, ["checked", "unchecked"])
  }

  /// 書き込みの途中で同じアイテムが 2 回押された時、書き込みは重ならず、最後に押した状態だけを後から書く
  func testWritesOfSameItemDoNotOverlapAndLastToggleIsWrittenLast() async throws {
    let userDefaults = makeUserDefaults()
    var writes: [String] = []
    var laterToggles: [Task<Void, Never>] = []
    await toggleWidgetItem(
      userDefaults: userDefaults,
      groupID: "g1",
      shoppingListID: "l1",
      itemID: "tea",
      currentStatus: "unchecked"
    ) {
      for (index, currentStatus) in ["checked", "unchecked"].enumerated() {
        laterToggles.append(Task {
          await toggleWidgetItem(
            userDefaults: userDefaults,
            groupID: "g1",
            shoppingListID: "l1",
            itemID: "tea",
            currentStatus: currentStatus
          ) {
            writes.append("later\(index)")
            return true
          }
        })
        // 押した順を固定する。書き込みが重なる実装なら、この間に後の書き込みが先に終わる。
        // 記録は書き込みを挟まずに終わるため 200 ミリ秒あれば足りる。足りない時は下の XCTAssertEqual が落ちる
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertEqual(
          try? self.pendingToggles(userDefaults: userDefaults),
          [self.record(itemID: "tea", currentStatus: currentStatus)]
        )
      }
      writes.append("first")
      return true
    }
    for laterToggle in laterToggles {
      await laterToggle.value
    }
    XCTAssertEqual(writes, ["first", "later1"])
    XCTAssertNil(try pendingToggles(userDefaults: userDefaults))
  }

  /// 前の書き込みを待つ間にアプリが 2 回目の切り替えを反映した時に、2 回目を書き込んだかを返す
  private func isLaterToggleWrittenAfterAppApplied(firstWriteSucceeds: Bool) async throws -> Bool {
    let userDefaults = makeUserDefaults()
    var laterToggle: Task<Void, Never>?
    var isLaterToggleWritten = false
    await toggleWidgetItem(
      userDefaults: userDefaults,
      groupID: "g1",
      shoppingListID: "l1",
      itemID: "tea",
      currentStatus: "unchecked"
    ) {
      laterToggle = Task {
        await toggleWidgetItem(
          userDefaults: userDefaults,
          groupID: "g1",
          shoppingListID: "l1",
          itemID: "tea",
          currentStatus: "checked"
        ) {
          isLaterToggleWritten = true
          return true
        }
      }
      // 後の切り替えの記録は書き込みを挟まずに終わるため、1 秒あれば足りる。足りない時は下の XCTAssertEqual が落ちる
      try? await Task.sleep(nanoseconds: 1_000_000_000)
      XCTAssertEqual(try? self.pendingToggles(userDefaults: userDefaults), [self.record(itemID: "tea", currentStatus: "checked")])
      if let laterToggleID = try? self.storedToggles(userDefaults: userDefaults)?.first?["id"] {
        userDefaults.set("[\"\(laterToggleID)\"]", forKey: "widget_applied_toggle_ids")
      }
      return firstWriteSucceeds
    }
    await laterToggle?.value
    return isLaterToggleWritten
  }

  /// 前の書き込みが失敗した時は、アプリが反映した切り替えを書き込まない。書くと、その後にアプリで変えた状態を巻き戻す
  func testToggleAppliedByAppWhileWaitingIsNotWritten() async throws {
    let isWritten = try await isLaterToggleWrittenAfterAppApplied(firstWriteSucceeds: false)
    XCTAssertFalse(isWritten)
  }

  /// 前の書き込みが成功した時は、アプリが反映した最後の状態を上書きしたかもしれないため、最後の切り替えを書き直す
  func testLastToggleIsRewrittenWhenFirstWriteSucceedsAfterAppApplied() async throws {
    let isWritten = try await isLaterToggleWrittenAfterAppApplied(firstWriteSucceeds: true)
    XCTAssertTrue(isWritten)
  }

  /// チェック済みのアイテムを押すと、キャッシュと重ねた表示のどちらも未チェックになる
  func testCheckedItemBecomesUnchecked() async throws {
    let userDefaults = makeUserDefaults()
    let items = [ShoppingListItemData(id: "tea", message: "Tea", status: "checked", order: 0, color: nil)]
    userDefaults.set(String(decoding: try JSONEncoder().encode(items), as: UTF8.self), forKey: "widget_items_g1_l1")
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "checked", succeeds: false)
    XCTAssertEqual(
      try JSONDecoder().decode(
        [ShoppingListItemData].self,
        from: Data(XCTUnwrap(userDefaults.string(forKey: "widget_items_g1_l1")).utf8)
      ).map(\.status),
      ["unchecked"]
    )
    XCTAssertEqual(
      itemsWithPendingToggles(items: items, userDefaults: userDefaults, groupID: "g1", shoppingListID: "l1").map(\.status),
      ["unchecked"]
    )
  }

  /// 同じ ID のアイテムでも、グループか買い物リストが違えば別の切り替えとして残す
  func testTogglesOfOtherGroupsAndListsAreKept() async throws {
    let userDefaults = makeUserDefaults()
    for (groupID, shoppingListID) in [("g1", "l1"), ("g2", "l1"), ("g1", "l2")] {
      await toggleWidgetItem(
        userDefaults: userDefaults,
        groupID: groupID,
        shoppingListID: shoppingListID,
        itemID: "tea",
        currentStatus: "unchecked"
      ) { false }
    }
    XCTAssertEqual(
      try pendingToggles(userDefaults: userDefaults)?.map { "\($0["groupID"] ?? "")/\($0["shoppingListID"] ?? "")" },
      ["g1/l1", "g2/l1", "g1/l2"]
    )
  }

  /// アプリが反映した切り替えは、次に押した時に一覧から除き、反映していない切り替えは残す
  func testTogglesAppliedByAppAreRemovedOnNextToggle() async throws {
    let userDefaults = makeUserDefaults()
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    let appliedToggleID = try XCTUnwrap(storedToggles(userDefaults: userDefaults)?.first?["id"])
    await toggle(userDefaults: userDefaults, itemID: "rice", currentStatus: "unchecked", succeeds: false)
    userDefaults.set("[\"\(appliedToggleID)\"]", forKey: "widget_applied_toggle_ids")
    await toggle(userDefaults: userDefaults, itemID: "milk", currentStatus: "unchecked", succeeds: false)
    XCTAssertEqual(try pendingToggles(userDefaults: userDefaults), [
      record(itemID: "rice", currentStatus: "unchecked"),
      record(itemID: "milk", currentStatus: "unchecked"),
    ])
  }

  /// Firestore から切り替える前の状態が返っても、書き込めていないチェックを重ねて出す。ほかのリストとアプリが反映済みの分は重ねない
  func testPendingTogglesAreShownOverFetchedItems() async throws {
    let userDefaults = makeUserDefaults()
    let items = ["tea", "rice"].map {
      ShoppingListItemData(id: $0, message: $0, status: "unchecked", order: 0, color: nil)
    }
    await toggle(userDefaults: userDefaults, itemID: "tea", currentStatus: "unchecked", succeeds: false)
    /// リストに重ねた後の状態を並び順に返す
    func statuses(groupID: String = "g1", shoppingListID: String) -> [String] {
      itemsWithPendingToggles(items: items, userDefaults: userDefaults, groupID: groupID, shoppingListID: shoppingListID)
        .map(\.status)
    }
    XCTAssertEqual(statuses(shoppingListID: "l1"), ["checked", "unchecked"])
    XCTAssertEqual(statuses(shoppingListID: "l2"), ["unchecked", "unchecked"])
    XCTAssertEqual(statuses(groupID: "g2", shoppingListID: "l1"), ["unchecked", "unchecked"])
    let appliedToggleID = try XCTUnwrap(storedToggles(userDefaults: userDefaults)?.first?["id"])
    userDefaults.set("[\"\(appliedToggleID)\"]", forKey: "widget_applied_toggle_ids")
    XCTAssertEqual(statuses(shoppingListID: "l1"), ["unchecked", "unchecked"])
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
