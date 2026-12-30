import AppIntents
import Foundation
import WidgetKit

@available(iOS 17, *)
struct ToggleItemIntent: AppIntent {
    static var title: LocalizedStringResource = "アイテムのチェック切り替え"

    @Parameter(title: "Group ID")
    var groupID: String

    @Parameter(title: "Shopping List ID")
    var shoppingListID: String

    @Parameter(title: "Item ID")
    var itemID: String

    @Parameter(title: "Current Status")
    var currentStatus: String

    init() {
        self.groupID = ""
        self.shoppingListID = ""
        self.itemID = ""
        self.currentStatus = ""
    }

    init(groupID: String, shoppingListID: String, itemID: String, currentStatus: String) {
        self.groupID = groupID
        self.shoppingListID = shoppingListID
        self.itemID = itemID
        self.currentStatus = currentStatus
    }

    func perform() async throws -> some IntentResult {
        if let userDefaults = UserDefaults(suiteName: widgetAppGroupId) {
            await toggleWidgetItem(
                userDefaults: userDefaults,
                groupID: groupID,
                shoppingListID: shoppingListID,
                itemID: itemID,
                currentStatus: currentStatus
            ) {
                await toggleFirestoreItemStatus(
                    groupID: groupID,
                    shoppingListID: shoppingListID,
                    itemID: itemID,
                    currentStatus: currentStatus
                )
            }
        }

        WidgetCenter.shared.reloadAllTimelines()
        return .result()
    }
}
