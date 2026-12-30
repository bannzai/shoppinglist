import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:collection/collection.dart';
import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';
import 'package:shoppinglist/entity/group_shopping_list_item.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/utils/logger/error.dart';

part 'pending_widget_toggles.g.dart';

/// iOS のウィジェットが Firestore へ書き込めたことを確かめられなかったチェックの切り替えを、アプリから Firestore に反映する。
class ApplyPendingWidgetToggles {
  /// 切り替えの一覧のキー。書くのは ios/ShoppingListWidget/WidgetPendingToggle.swift。Android のウィジェットは書かない。
  static const _pendingTogglesKey = 'widget_pending_toggle';

  /// 反映した切り替えの id の配列のキー。書くのはこの class だけで、ウィジェットが読んで一覧から除く。
  static const _appliedToggleIDsKey = 'widget_applied_toggle_ids';

  /// 切り替えごとにグループが違い得るため、グループの ID から [GroupDatabase] を引く関数で受け取る。
  final GroupDatabase Function({required String groupID}) groupDatabase;

  ApplyPendingWidgetToggles({required this.groupDatabase});

  /// まだ反映していない切り替えをすべて書き込みに出し、反映したものとして記録する。切り替え後の状態を書くため、重ねて呼んでも結果は変わらない。
  ///
  /// サーバーへの書き込みの完了は待たない。オフラインの間は完了せず、書き込みは Firestore の SDK が端末に保存して後で送るため
  /// ( iOS では既定で有効: https://firebase.google.com/docs/firestore/manage-data/enable-offline )。
  /// 完了まで記録を待つと、その間にアプリで変えたチェックを次の呼び出しが巻き戻す。
  Future<void> call() async {
    final widgetToggles = await _load();
    final appliedToggleIDs = jsonDecode(
      await HomeWidget.getWidgetData<String>(_appliedToggleIDsKey) ?? '[]',
    );
    final pendingToggles =
        widgetToggles
            .whereNot((toggle) => appliedToggleIDs.contains(toggle['id']))
            .toList();
    if (pendingToggles.isEmpty) {
      return;
    }
    for (final pendingToggle in pendingToggles) {
      unawaited(_write(pendingToggle: pendingToggle));
    }
    // 読んだ一覧にある id だけを保存する。ウィジェットが一覧から除いた id はもう照合に要らず、残すと増え続ける。
    await HomeWidget.saveWidgetData<String>(
      _appliedToggleIDsKey,
      jsonEncode([for (final toggle in widgetToggles) toggle['id']]),
    );
    debugPrint('[ApplyPendingWidgetToggles] ${pendingToggles.length}件');
  }

  /// 一覧を読む。以前の版が書いた 1 件だけの辞書は、いつ押されたか分からず今の状態を古い操作で上書きし得るため、空として扱う。
  Future<List<Map<String, dynamic>>> _load() async {
    final json = await HomeWidget.getWidgetData<String>(_pendingTogglesKey);
    if (json == null) {
      return [];
    }
    final decoded = jsonDecode(json);
    return decoded is List ? decoded.cast<Map<String, dynamic>>() : [];
  }

  /// 1 件を書き込む。アイテムが削除済みの時などの失敗は記録だけして、ほかの切り替えを止めない。
  Future<void> _write({required Map<String, dynamic> pendingToggle}) async {
    try {
      // update は文書が無ければ失敗するため、削除済みのアイテムを作り直さない。
      await groupDatabase(groupID: pendingToggle['groupID'])
          .shoppingListItemsReference(
            shoppingListID: pendingToggle['shoppingListID'],
          )
          .doc(pendingToggle['itemID'])
          .update({
            GroupShoppingListItemFirestoreKeys.status:
                (pendingToggle['currentStatus'] ==
                            GroupShoppingListItemStatus.checked.name
                        ? GroupShoppingListItemStatus.unchecked
                        : GroupShoppingListItemStatus.checked)
                    .name,
            GroupShoppingListItemFirestoreKeys.updatedDateTime:
                FieldValue.serverTimestamp(),
            GroupShoppingListItemFirestoreKeys.serverUpdatedDateTime:
                FieldValue.serverTimestamp(),
          });
    } catch (error, stackTrace) {
      debugPrint('[ApplyPendingWidgetToggles] error: $error');
      errorLogger.recordError(error, stackTrace);
    }
  }
}

/// [ApplyPendingWidgetToggles] を返す。
@Riverpod(dependencies: [groupDatabase])
ApplyPendingWidgetToggles applyPendingWidgetToggles(Ref ref) {
  return ApplyPendingWidgetToggles(
    groupDatabase:
        ({required groupID}) =>
            ref.read(groupDatabaseProvider(groupID: groupID)),
  );
}
