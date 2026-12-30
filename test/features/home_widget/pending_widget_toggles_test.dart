import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/entity/group_shopping_list_item.dart';
import 'package:shoppinglist/features/home_widget/pending_widget_toggles.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/utils/logger/error.dart';

/// 切り替えの一覧のキー (ios/ShoppingListWidget/WidgetPendingToggle.swift と同じ値)。
const _pendingTogglesKey = 'widget_pending_toggle';

/// 反映した切り替えの id の配列のキー (ios/ShoppingListWidget/WidgetPendingToggle.swift と同じ値)。
const _appliedToggleIDsKey = 'widget_applied_toggle_ids';

/// update() に出された書き込みを、文書のパスと内容の組で記録する [GroupDatabase] のフェイク。
class _RecordingGroupDatabase extends GroupDatabase {
  /// 書き込みの記録先。
  final List<(String, Map<Object, Object?>)> updates;

  /// アイテムの ID から、その update() が返す Future を決める。
  final Future<void> Function(String itemID) onUpdate;

  _RecordingGroupDatabase({
    required super.groupID,
    required this.updates,
    required this.onUpdate,
  });

  /// 書き込みをこのデータベースに記録するアイテムのコレクションを返す。
  @override
  CollectionReference<GroupShoppingListItem> shoppingListItemsReference({
    required String shoppingListID,
  }) => _RecordingItemsReference(
    database: this,
    path: '$groupID/$shoppingListID',
  );
}

// ignore: subtype_of_sealed_class
/// doc() だけを実装した [CollectionReference] のフェイク。
class _RecordingItemsReference extends Fake
    implements CollectionReference<GroupShoppingListItem> {
  /// 記録先を持つ [GroupDatabase]。
  final _RecordingGroupDatabase database;

  /// グループと買い物リストの ID をつないだパス。
  @override
  final String path;

  _RecordingItemsReference({required this.database, required this.path});

  /// 書き込みを [database] に記録するアイテムの文書を返す。[path] はアイテムの ID で、null は渡せない。
  @override
  DocumentReference<GroupShoppingListItem> doc([String? path]) =>
      _RecordingItemReference(
        database: database,
        path: '${this.path}/$path',
        id: path!,
      );
}

// ignore: subtype_of_sealed_class
/// update() だけを実装した [DocumentReference] のフェイク。
class _RecordingItemReference extends Fake
    implements DocumentReference<GroupShoppingListItem> {
  /// 記録先を持つ [GroupDatabase]。
  final _RecordingGroupDatabase database;

  /// グループ・買い物リスト・アイテムの ID をつないだパス。
  @override
  final String path;

  /// アイテムの ID。
  @override
  final String id;

  _RecordingItemReference({
    required this.database,
    required this.path,
    required this.id,
  });

  /// 文書のパスと [data] を記録し、[database] の onUpdate が決めた Future を返す。
  @override
  Future<void> update(Map<Object, Object?> data) {
    database.updates.add((path, data));
    return database.onUpdate(id);
  }
}

/// 記録したエラーを [errors] に貯める [ErrorLogger]。
class _RecordingErrorLogger extends ErrorLogger {
  /// 記録したエラー。
  final List<Object?> errors = [];

  /// [exception] を [errors] に足す。[stack] は使わない。
  @override
  void recordError(dynamic exception, StackTrace? stack) =>
      errors.add(exception);
}

/// 一覧の 1 件を作る。id は「アイテムの ID-押す前の状態」にする。
Map<String, String> _toggle({
  required String itemID,
  required String currentStatus,
  String groupID = 'g1',
}) => {
  'id': '$itemID-$currentStatus',
  'groupID': groupID,
  'shoppingListID': 'l1',
  'itemID': itemID,
  'currentStatus': currentStatus,
};

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('home_widget');
  final storage = <String, Object?>{};
  final updates = <(String, Map<Object, Object?>)>[];
  late _RecordingErrorLogger recordingErrorLogger;
  // アプリが保存する直前に、ウィジェットのプロセスが行う操作
  void Function()? onBeforeSave;
  final originalErrorLogger = errorLogger;

  setUp(() {
    storage.clear();
    updates.clear();
    onBeforeSave = null;
    recordingErrorLogger = _RecordingErrorLogger();
    errorLogger = recordingErrorLogger;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final id = call.arguments['id'] as String;
          switch (call.method) {
            case 'getWidgetData':
              return storage[id];
            case 'saveWidgetData':
              onBeforeSave?.call();
              // iOS の home_widget は null の保存でアプリごと落ちる
              storage[id] = call.arguments['data']!;
              return true;
          }
          return null;
        });
  });

  tearDown(() {
    errorLogger = originalErrorLogger;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
  });

  /// 書き込みが [onUpdate] の結果になる状態で反映を 1 回実行する。
  Future<void> apply({Future<void> Function(String itemID)? onUpdate}) =>
      ApplyPendingWidgetToggles(
        groupDatabase:
            ({required groupID}) => _RecordingGroupDatabase(
              groupID: groupID,
              updates: updates,
              onUpdate: onUpdate ?? (_) async {},
            ),
      ).call();

  /// 書き込みに出した文書のパスと状態。
  List<(String, Object?)> writtenStatuses() => [
    for (final (path, data) in updates) (path, data['status']),
  ];

  test('残っている切り替えをすべて、押した後の状態で書き込み、反映済みにする', () async {
    storage[_pendingTogglesKey] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
      _toggle(itemID: 'rice', currentStatus: 'checked', groupID: 'g2'),
    ]);

    await apply();

    expect(writtenStatuses(), [
      ('g1/l1/tea', 'checked'),
      ('g2/l1/rice', 'unchecked'),
    ]);
    expect(updates.first.$2.keys, {
      'status',
      'updatedDateTime',
      'serverUpdatedDateTime',
    });
    expect(jsonDecode(storage[_appliedToggleIDsKey]! as String), [
      'tea-unchecked',
      'rice-checked',
    ]);

    await apply();
    expect(updates, hasLength(2), reason: '反映済みの切り替えを次の起動で書き直さない');
  });

  test('オフラインで書き込みが完了しなくても、すべて書き込みに出して反映済みにする', () async {
    storage[_pendingTogglesKey] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
      _toggle(itemID: 'rice', currentStatus: 'unchecked'),
    ]);

    await apply(onUpdate: (_) => Completer<void>().future);

    expect(writtenStatuses(), [
      ('g1/l1/tea', 'checked'),
      ('g1/l1/rice', 'checked'),
    ]);
    expect(jsonDecode(storage[_appliedToggleIDsKey]! as String), [
      'tea-unchecked',
      'rice-unchecked',
    ]);
  });

  test('1 件の書き込みが失敗しても、残りを書き込み、失敗を記録する', () async {
    final notFound = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'not-found',
    );
    storage[_pendingTogglesKey] = jsonEncode([
      _toggle(itemID: 'deleted', currentStatus: 'unchecked'),
      _toggle(itemID: 'rice', currentStatus: 'unchecked'),
    ]);

    await apply(
      onUpdate: (itemID) async {
        if (itemID == 'deleted') {
          throw notFound;
        }
      },
    );

    expect(writtenStatuses().last, ('g1/l1/rice', 'checked'));
    expect(recordingErrorLogger.errors, [notFound]);
    expect(jsonDecode(storage[_appliedToggleIDsKey]! as String), [
      'deleted-unchecked',
      'rice-unchecked',
    ]);
  });

  test('反映の保存と同時にウィジェットで押された切り替えも、次の回に書き込む', () async {
    storage[_pendingTogglesKey] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
    ]);
    onBeforeSave =
        () =>
            storage[_pendingTogglesKey] = jsonEncode([
              _toggle(itemID: 'tea', currentStatus: 'unchecked'),
              _toggle(itemID: 'rice', currentStatus: 'unchecked'),
            ]);

    await apply();
    await apply();

    expect(writtenStatuses(), [
      ('g1/l1/tea', 'checked'),
      ('g1/l1/rice', 'checked'),
    ]);
  });

  test('provider は、切り替えごとのグループのデータベースに書き込む', () async {
    storage[_pendingTogglesKey] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
      _toggle(itemID: 'rice', currentStatus: 'unchecked', groupID: 'g2'),
    ]);
    final container = ProviderContainer(
      overrides: [
        for (final groupID in ['g1', 'g2'])
          groupDatabaseProvider(groupID: groupID).overrideWithValue(
            _RecordingGroupDatabase(
              groupID: groupID,
              updates: updates,
              onUpdate: (_) async {},
            ),
          ),
      ],
    );
    addTearDown(container.dispose);

    await container.read(applyPendingWidgetTogglesProvider).call();

    expect(writtenStatuses(), [
      ('g1/l1/tea', 'checked'),
      ('g2/l1/rice', 'checked'),
    ]);
  });

  test('一覧が無い時と、以前の版が書いた 1 件だけの辞書の時は書き込まない', () async {
    await apply();
    storage[_pendingTogglesKey] = jsonEncode(
      _toggle(itemID: 'old', currentStatus: 'unchecked'),
    );
    await apply();

    expect(updates, isEmpty);
  });
}
