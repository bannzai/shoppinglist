import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/experimental/scope.dart';
import 'package:shoppinglist/entity/group_category.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/provider/current_user_id.dart';
import 'package:shoppinglist/provider/group_category.dart';

/// 購読するカテゴリの軸があるグループ。
const _groupID = 'group-1';

/// 購読するカテゴリの軸。
const _categoryAxisID = 'axis-1';

/// 軸とカテゴリの所有者。
const _userID = 'user-1';

/// サーバーに軸が無い間のカテゴリの購読が受けるエラー。
final _permissionDenied = FirebaseException(
  plugin: 'cloud_firestore',
  code: 'permission-denied',
);

/// 購読が通った時に流れるカテゴリ。
const _category = GroupCategory(
  id: 'category-1',
  groupID: _groupID,
  userID: _userID,
  groupCategoryAxisID: _categoryAxisID,
  name: '乳製品',
  order: 0,
  locationOrders: {},
  keywords: [],
  color: null,
  iconName: null,
);

/// カテゴリの一覧の購読を、テストから流す値に差し替えた [GroupDatabase] のフェイク。
class _FakeGroupDatabase extends Fake implements GroupDatabase {
  /// カテゴリの一覧の購読ごとの流し口。購読された順に並ぶ。
  final List<StreamController<QuerySnapshot<GroupCategory>>>
  categoriesControllers = [];

  /// 書き込みの受理を待つ呼び出しの記録と完了。
  final _FakeFirestore firestore = _FakeFirestore();

  @override
  CollectionReference<GroupCategory> categoriesReference({
    required String categoryAxisID,
  }) => _FakeCategoriesReference(
    controllers: categoriesControllers,
    firestore: firestore,
  );
}

/// 端末の書き込みの受理を、テストから完了させる [FirebaseFirestore] のフェイク。
class _FakeFirestore extends Fake implements FirebaseFirestore {
  /// [waitForPendingWrites] の呼び出しごとの完了。呼ばれた順に並ぶ。
  final List<Completer<void>> pendingWrites = [];

  @override
  Future<void> waitForPendingWrites() {
    pendingWrites.add(Completer());
    return pendingWrites.last.future;
  }
}

// ignore: subtype_of_sealed_class
/// 絞り込みと並べ替えを無視し、購読のたびに流し口を 1 つ足す [CollectionReference] のフェイク。
class _FakeCategoriesReference extends Fake
    implements CollectionReference<GroupCategory> {
  /// [_FakeGroupDatabase.categoriesControllers] と共有する。
  final List<StreamController<QuerySnapshot<GroupCategory>>> controllers;

  @override
  final FirebaseFirestore firestore;

  _FakeCategoriesReference({
    required this.controllers,
    required this.firestore,
  });

  @override
  Query<GroupCategory> where(
    Object field, {
    Object? isEqualTo,
    Object? isNotEqualTo,
    Object? isLessThan,
    Object? isLessThanOrEqualTo,
    Object? isGreaterThan,
    Object? isGreaterThanOrEqualTo,
    Object? arrayContains,
    Iterable<Object?>? arrayContainsAny,
    Iterable<Object?>? whereIn,
    Iterable<Object?>? whereNotIn,
    bool? isNull,
  }) => this;

  @override
  Query<GroupCategory> orderBy(Object field, {bool descending = false}) => this;

  @override
  Stream<QuerySnapshot<GroupCategory>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    controllers.add(StreamController());
    return controllers.last.stream;
  }
}

/// カテゴリの文書を 1 件だけ持つ、購読の結果のフェイク。
class _FakeCategoriesSnapshot extends Fake
    implements QuerySnapshot<GroupCategory> {
  @override
  final List<QueryDocumentSnapshot<GroupCategory>> docs;

  _FakeCategoriesSnapshot({
    required QueryDocumentSnapshot<GroupCategory> document,
  }) : docs = [document];
}

// ignore: subtype_of_sealed_class
/// [_category] に変換できるカテゴリの文書のフェイク。
class _FakeCategoryDocument extends Fake
    implements QueryDocumentSnapshot<GroupCategory> {
  @override
  GroupCategory data() => _category;
}

// ignore: subtype_of_sealed_class
/// [GroupCategory] に変換できないカテゴリの文書のフェイク。
class _FakeBrokenCategoryDocument extends Fake
    implements QueryDocumentSnapshot<GroupCategory> {
  @override
  GroupCategory data() => throw const FormatException('broken');
}

@Dependencies([groupCategories])
void main() {
  late _FakeGroupDatabase database;
  late ProviderSubscription<AsyncValue<List<GroupCategory>>> categories;

  setUp(() async {
    database = _FakeGroupDatabase();
    final container = ProviderContainer(
      retry: (retryCount, error) => null,
      overrides: [
        currentUserIDProvider.overrideWithValue(_userID),
        groupDatabaseProvider(groupID: _groupID).overrideWithValue(database),
      ],
    );
    addTearDown(container.dispose);
    categories = container.listen(
      groupCategoriesProvider(
        groupID: _groupID,
        categoryAxisID: _categoryAxisID,
      ),
      (_, _) {},
    );
    await pumpEventQueue();
  });

  test('拒否されたら書き込みの受理までエラーを出さずに待ち、購読し直してカテゴリを流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();

    expect(categories.read().hasError, isFalse);
    expect(database.categoriesControllers, hasLength(1));

    database.firestore.pendingWrites.single.complete();
    await pumpEventQueue();
    expect(database.categoriesControllers, hasLength(2));
    expect(database.categoriesControllers.first.hasListener, isFalse);

    database.categoriesControllers.last.add(
      _FakeCategoriesSnapshot(document: _FakeCategoryDocument()),
    );
    await pumpEventQueue();
    expect(categories.read().value, [_category]);
  });

  test('購読し直しても拒否されたら、繰り返さずエラーを流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    database.firestore.pendingWrites.single.complete();
    await pumpEventQueue();
    database.categoriesControllers.last.addError(_permissionDenied);
    await pumpEventQueue();

    expect(categories.read().error, _permissionDenied);
    expect(database.categoriesControllers, hasLength(2));
    expect(database.firestore.pendingWrites, hasLength(1));
  });

  test('書き込みの受理の待機が失敗したら、元の拒否を流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    database.firestore.pendingWrites.single.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'cancelled'),
    );
    await pumpEventQueue();

    expect(categories.read().error, _permissionDenied);
    expect(database.categoriesControllers, hasLength(1));
  });

  test('permission-denied 以外のエラーは購読し直さずそのまま流す', () async {
    final unavailable = FirebaseException(
      plugin: 'cloud_firestore',
      code: 'unavailable',
    );
    database.categoriesControllers.single.addError(unavailable);
    await pumpEventQueue();

    expect(categories.read().error, unavailable);
    expect(database.firestore.pendingWrites, isEmpty);
  });

  test('待っている間に破棄されたら、購読を止めて購読し直さない', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    categories.close();
    await pumpEventQueue();
    expect(database.categoriesControllers.single.hasListener, isFalse);

    database.firestore.pendingWrites.single.complete();
    await pumpEventQueue();
    expect(database.categoriesControllers, hasLength(1));
  });

  test('カテゴリの文書を変換できない時は、読み込み中のままにせずエラーを流す', () async {
    database.categoriesControllers.single.add(
      _FakeCategoriesSnapshot(document: _FakeBrokenCategoryDocument()),
    );
    await pumpEventQueue();

    expect(categories.read().error, isA<FormatException>());
    expect(database.firestore.pendingWrites, isEmpty);
  });

  test('FirebaseException でないエラーは購読し直さずそのまま流す', () async {
    final error = StateError('unexpected');
    database.categoriesControllers.single.addError(error);
    await pumpEventQueue();

    expect(categories.read().error, error);
    expect(database.firestore.pendingWrites, isEmpty);
  });

  test('待っている間に破棄された後で待機が失敗しても、購読し直さない', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    categories.close();
    await pumpEventQueue();

    database.firestore.pendingWrites.single.completeError(
      FirebaseException(plugin: 'cloud_firestore', code: 'cancelled'),
    );
    await pumpEventQueue();
    expect(database.categoriesControllers, hasLength(1));
  });

  test('拒否された購読の解除を待っている間に破棄されたら、購読し直さない', () async {
    final cancellation = Completer<void>();
    database.categoriesControllers.single
      ..onCancel = (() => cancellation.future)
      ..addError(_permissionDenied);
    await pumpEventQueue();
    database.firestore.pendingWrites.single.complete();
    await pumpEventQueue();
    // 解除が始まり、その完了を待っている
    expect(database.categoriesControllers.single.hasListener, isFalse);

    categories.close();
    await pumpEventQueue();
    cancellation.complete();
    await pumpEventQueue();
    expect(database.categoriesControllers, hasLength(1));
  });
}
