import 'dart:async';
import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shoppinglist/entity/group_shopping_list_item.dart';
import 'package:shoppinglist/features/home_widget/pending_widget_toggles.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/utils/logger/error.dart';

/// 切り替えの一覧のキー (ios/ShoppingListWidget/WidgetPendingToggle.swift と同じ値)。
const _key = 'widget_pending_toggle';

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

  @override
  void recordError(dynamic exception, StackTrace? stack) =>
      errors.add(exception);
}

/// 一覧の 1 件を作る。
Map<String, String> _toggle({
  required String itemID,
  required String currentStatus,
  String groupID = 'g1',
}) => {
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
  final originalErrorLogger = errorLogger;

  setUp(() {
    storage.clear();
    updates.clear();
    recordingErrorLogger = _RecordingErrorLogger();
    errorLogger = recordingErrorLogger;
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, (call) async {
          final id = call.arguments['id'] as String;
          switch (call.method) {
            case 'getWidgetData':
              return storage[id];
            case 'saveWidgetData':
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

  test('残っている切り替えをすべて、押した後の状態で書き込み、一覧を空にする', () async {
    storage[_key] = jsonEncode([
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
    expect(storage[_key], '[]');

    await apply();
    expect(updates, hasLength(2), reason: '反映済みの切り替えを次の起動で書き直さない');
  });

  test('オフラインで書き込みが完了しなくても、すべて書き込みに出して一覧から消す', () async {
    storage[_key] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
      _toggle(itemID: 'rice', currentStatus: 'unchecked'),
    ]);

    await apply(onUpdate: (_) => Completer<void>().future);

    expect(writtenStatuses(), [
      ('g1/l1/tea', 'checked'),
      ('g1/l1/rice', 'checked'),
    ]);
    expect(storage[_key], '[]');
  });

  test('1 件の書き込みが失敗しても、残りを書き込み、失敗を記録する', () async {
    final notFound = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'not-found',
    );
    storage[_key] = jsonEncode([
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
    expect(storage[_key], '[]');
  });

  test('反映している間にウィジェットで押された切り替えは一覧に残す', () async {
    final later = _toggle(itemID: 'tea', currentStatus: 'checked');
    storage[_key] = jsonEncode([
      _toggle(itemID: 'tea', currentStatus: 'unchecked'),
    ]);

    await apply(onUpdate: (_) async => storage[_key] = jsonEncode([later]));

    expect(writtenStatuses(), [('g1/l1/tea', 'checked')]);
    expect(jsonDecode(storage[_key]! as String), [later]);
  });

  test('一覧が無い時と、以前の版が書いた 1 件だけの辞書の時は書き込まない', () async {
    await apply();
    storage[_key] = jsonEncode(
      _toggle(itemID: 'old', currentStatus: 'unchecked'),
    );
    await apply();

    expect(updates, isEmpty);
  });
}
