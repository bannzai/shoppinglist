import 'dart:async';

import 'package:collection/collection.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/entity/group_shopping_list.dart';
import 'package:shoppinglist/features/home_widget/home_widget_data_sync.dart';
import 'package:shoppinglist/features/home_widget/pending_widget_toggles.dart';
import 'package:shoppinglist/provider/app_user.dart';
import 'package:shoppinglist/provider/current_group_id.dart';
import 'package:shoppinglist/provider/current_shopping_list_id.dart';
import 'package:shoppinglist/provider/shopping_list.dart';
import 'package:shoppinglist/provider/shopping_list_item.dart';
import 'package:shoppinglist/provider/theme_color.dart';
import 'package:shoppinglist/provider/user_groups.dart';
import 'package:shoppinglist/utils/hooks/use_on_resumed.dart';
import 'package:shoppinglist/utils/purchase/purchase.dart';
import 'package:riverpod_annotation/experimental/scope.dart';

/// RootPage の Resolver パターンに倣い、builder で子ウィジェットをラップする。
/// 表示中グループ/リストは currentGroupIDProvider / currentShoppingListIDProvider から内部で
/// 読み取り、ref.listen でデータ変更を検知してウィジェットストレージへ同期する。
/// 逆向きに、ウィジェットが Firestore に書き込めなかったチェックを、起動時と復帰時に Firestore へ書き込む。
/// 表示ツリーの深さに依存しないよう Resolver chain に置く。
@Dependencies([
  appUser,
  userGroups,
  shoppingLists,
  textShoppingListItems,
  applyPendingWidgetToggles,
])
class HomeWidgetSync extends HookConsumerWidget {
  final Widget Function(BuildContext context) builder;

  const HomeWidgetSync({super.key, required this.builder});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // CurrentGroupResolver 配下のため groupID はこの時点で常に非null。
    // 生存中も Notifier が非nullしか入れないため、以下の早期 return は防御。
    final groupID = ref.watch(currentGroupIDProvider);
    final applyPendingWidgetToggles = ref.watch(
      applyPendingWidgetTogglesProvider,
    );

    // ウィジェットが Firestore に書き込めなかったチェックを、アプリの起動時と復帰時に反映する。
    // 依存配列: const [] 。起動時の 1 回だけでよく、以降は useOnResumed が呼ぶため。
    useEffect(() {
      unawaited(applyPendingWidgetToggles.call());
      return null;
    }, const []);
    useOnResumed(() => unawaited(applyPendingWidgetToggles.call()));

    if (groupID == null) {
      return builder(context);
    }

    // プレミアム状態は RC の customerInfoProvider を使う (SSOT は RevenueCat。
    // ADR 0026 / Issue #475)。未解決(ロード中)は無料側に倒す。
    final customerInfoIsPremium =
        ref.watch(customerInfoProvider).asData?.value.isPremium ?? false;
    final themeColorHex =
        ref.watch(appUserProvider).value?.themeColorHex ?? defaultThemeColorHex;
    final groups = ref.watch(userGroupsProvider).value ?? [];
    final shoppingListsAsync = ref.watch(
      shoppingListsProvider(groupID: groupID, isPremium: customerInfoIsPremium),
    );
    final resolvedShoppingListID = resolveShoppingListID(
      selected: ref.watch(currentShoppingListIDProvider),
      shoppingLists: shoppingListsAsync.value ?? [],
    );

    // 初回マウント時にテーマカラー・プレミアム状態・買い物リスト一覧を同期する。
    // 買い物リスト一覧は AppEntityPrepareResolver が HomeWidgetSync より先に同じ
    // shoppingListsProvider を ref.watch して既に AsyncData に解決済みのことがあり、
    // その場合 ref.listen だけでは初回のLoading→Data遷移を検知できず
    // syncShoppingLists が一度も呼ばれないままになる(Issue #475)。
    // 以降の変更はいずれも ref.listen で検知して同期するため、依存配列は空にしている。
    useEffect(() {
      HomeWidgetDataSync.syncThemeColor(themeColorHex: themeColorHex);
      HomeWidgetDataSync.syncPremiumStatus(isPremium: customerInfoIsPremium);
      final lists = shoppingListsAsync.value ?? [];
      if (lists.isNotEmpty) {
        final group = groups.firstWhereOrNull((g) => g.id == groupID);
        HomeWidgetDataSync.syncShoppingLists(
          shoppingLists: lists,
          groupID: groupID,
          groupName: group?.name ?? '',
        );
      }
      return null;
    }, const []);

    // テーマカラーの変更を検知して同期
    ref.listen(appUserProvider, (prev, next) {
      final prevThemeColorHex =
          prev?.value?.themeColorHex ?? defaultThemeColorHex;
      final nextThemeColorHex =
          next.value?.themeColorHex ?? defaultThemeColorHex;
      if (prevThemeColorHex == nextThemeColorHex) {
        return;
      }
      HomeWidgetDataSync.syncThemeColor(themeColorHex: nextThemeColorHex);
    });

    // プレミアム状態の変更を検知して同期。
    // RC の購入・プロモーション付与・剥奪は customerInfoProvider の
    // CustomerInfo 更新として流れてくる。
    ref.listen(customerInfoProvider, (prev, next) {
      final prevIsPremium = prev?.value?.isPremium;
      final nextIsPremium = next.value?.isPremium;
      if (prevIsPremium == nextIsPremium) {
        return;
      }
      if (nextIsPremium != null) {
        HomeWidgetDataSync.syncPremiumStatus(isPremium: nextIsPremium);
      }
    });

    // 買い物リスト一覧の変更を検知して同期
    ref.listen(
      shoppingListsProvider(groupID: groupID, isPremium: customerInfoIsPremium),
      (prev, next) {
        final lists = next.value;
        if (lists != null && lists.isNotEmpty) {
          final group = groups.firstWhereOrNull((g) => g.id == groupID);
          HomeWidgetDataSync.syncShoppingLists(
            shoppingLists: lists,
            groupID: groupID,
            groupName: group?.name ?? '',
          );
        }
      },
    );

    // 現在の買い物リストアイテムの同期は、resolvedShoppingListID が確定している時のみ行う。
    // Riverpod の ref.listen を条件分岐内で呼ぶことを避けるため、非null時のみマウントされる
    // _HomeWidgetItemSync に切り出し、その中で無条件に ref.listen する。
    if (resolvedShoppingListID == null) {
      return builder(context);
    }
    return _HomeWidgetItemSync(
      groupID: groupID,
      shoppingListID: resolvedShoppingListID,
      shoppingLists: shoppingListsAsync.value ?? [],
      builder: builder,
    );
  }
}

/// resolvedShoppingListID が非nullの時だけマウントされ、現在の買い物リストアイテムの変更を
/// 検知してウィジェットストレージへ同期する。条件分岐なしで ref.listen するための子 Widget。
@Dependencies([textShoppingListItems])
class _HomeWidgetItemSync extends ConsumerWidget {
  final String groupID;
  final String shoppingListID;
  final List<GroupShoppingList> shoppingLists;
  final Widget Function(BuildContext context) builder;

  const _HomeWidgetItemSync({
    required this.groupID,
    required this.shoppingListID,
    required this.shoppingLists,
    required this.builder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    ref.listen(
      textShoppingListItemsProvider(
        groupID: groupID,
        shoppingListID: shoppingListID,
      ),
      (prev, next) {
        final items = next.value;
        if (items != null) {
          final list = shoppingLists.firstWhereOrNull(
            (sl) => sl.id == shoppingListID,
          );
          HomeWidgetDataSync.syncCurrentShoppingListItems(
            groupID: groupID,
            shoppingListID: shoppingListID,
            shoppingListName: list?.name ?? '',
            items: items,
          );
        }
      },
    );

    return builder(context);
  }
}
