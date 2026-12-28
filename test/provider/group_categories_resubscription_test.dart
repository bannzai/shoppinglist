import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:riverpod_annotation/experimental/scope.dart';
import 'package:shoppinglist/entity/group_category.dart';
import 'package:shoppinglist/entity/group_category_axis.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/provider/current_user_id.dart';
import 'package:shoppinglist/provider/group_category.dart';

const _groupID = 'group-1';
const _categoryAxisID = 'axis-1';
const _userID = 'user-1';

final _permissionDenied = FirebaseException(
  plugin: 'cloud_firestore',
  code: 'permission-denied',
);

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

/// カテゴリの一覧と軸の文書の購読を、テストから流す値に差し替えた [GroupDatabase] のフェイク。
class _FakeGroupDatabase extends Fake implements GroupDatabase {
  /// カテゴリの一覧の購読ごとの流し口。購読された順に並ぶ。
  final List<StreamController<QuerySnapshot<GroupCategory>>>
  categoriesControllers = [];

  /// 軸の文書の購読ごとの流し口。購読された順に並ぶ。
  final List<StreamController<DocumentSnapshot<GroupCategoryAxis>>>
  axisControllers = [];

  @override
  CollectionReference<GroupCategory> categoriesReference({
    required String categoryAxisID,
  }) => _FakeCategoriesReference(controllers: categoriesControllers);

  @override
  DocumentReference<GroupCategoryAxis> categoryAxisReference({
    required String categoryAxisID,
  }) => _FakeAxisReference(controllers: axisControllers);
}

// ignore: subtype_of_sealed_class
/// 絞り込みと並べ替えを無視し、購読のたびに流し口を 1 つ足す [CollectionReference] のフェイク。
class _FakeCategoriesReference extends Fake
    implements CollectionReference<GroupCategory> {
  /// [_FakeGroupDatabase.categoriesControllers] と共有する。
  final List<StreamController<QuerySnapshot<GroupCategory>>> controllers;

  _FakeCategoriesReference({required this.controllers});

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

// ignore: subtype_of_sealed_class
/// 購読のたびに流し口を 1 つ足す、軸の [DocumentReference] のフェイク。
class _FakeAxisReference extends Fake
    implements DocumentReference<GroupCategoryAxis> {
  /// [_FakeGroupDatabase.axisControllers] と共有する。
  final List<StreamController<DocumentSnapshot<GroupCategoryAxis>>> controllers;

  _FakeAxisReference({required this.controllers});

  @override
  Stream<DocumentSnapshot<GroupCategoryAxis>> snapshots({
    bool includeMetadataChanges = false,
    ListenSource source = ListenSource.defaultSource,
  }) {
    // 書き込みがサーバーに届いたことだけが変わった通知は、これが true でないと流れない
    expect(includeMetadataChanges, isTrue);
    controllers.add(StreamController());
    return controllers.last.stream;
  }
}

class _FakeCategoriesSnapshot extends Fake
    implements QuerySnapshot<GroupCategory> {
  @override
  List<QueryDocumentSnapshot<GroupCategory>> get docs => [
    _FakeCategoryDocument(),
  ];
}

// ignore: subtype_of_sealed_class
class _FakeCategoryDocument extends Fake
    implements QueryDocumentSnapshot<GroupCategory> {
  @override
  GroupCategory data() => _category;
}

// ignore: subtype_of_sealed_class
class _FakeAxisSnapshot extends Fake
    implements DocumentSnapshot<GroupCategoryAxis>, SnapshotMetadata {
  @override
  final bool hasPendingWrites;

  _FakeAxisSnapshot({required this.hasPendingWrites});

  @override
  SnapshotMetadata get metadata => this;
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

  test('拒否されたら軸がサーバーに届くまでエラーを出さずに待ち、購読し直してカテゴリを流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    database.axisControllers.single.add(
      _FakeAxisSnapshot(hasPendingWrites: true),
    );
    await pumpEventQueue();

    expect(categories.read().hasError, isFalse);
    expect(database.categoriesControllers, hasLength(1));

    database.axisControllers.single.add(
      _FakeAxisSnapshot(hasPendingWrites: false),
    );
    await pumpEventQueue();
    expect(database.categoriesControllers, hasLength(2));
    expect(database.categoriesControllers.first.hasListener, isFalse);
    expect(database.axisControllers.single.hasListener, isFalse);

    database.categoriesControllers.last.add(_FakeCategoriesSnapshot());
    await pumpEventQueue();
    expect(categories.read().value, [_category]);
  });

  test('購読し直しても拒否されたら、繰り返さずエラーを流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    database.axisControllers.single.add(
      _FakeAxisSnapshot(hasPendingWrites: false),
    );
    await pumpEventQueue();
    database.categoriesControllers.last.addError(_permissionDenied);
    await pumpEventQueue();

    expect(categories.read().error, _permissionDenied);
    expect(database.categoriesControllers, hasLength(2));
    expect(database.axisControllers, hasLength(1));
  });

  test('軸も読めない時はエラーを流す', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    database.axisControllers.single.addError(_permissionDenied);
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
    expect(database.axisControllers, isEmpty);
  });

  test('軸を待っている間に破棄されたら、軸の購読を止めて購読し直さない', () async {
    database.categoriesControllers.single.addError(_permissionDenied);
    await pumpEventQueue();
    expect(database.axisControllers.single.hasListener, isTrue);

    categories.close();
    await pumpEventQueue();

    expect(database.axisControllers.single.hasListener, isFalse);
    expect(database.categoriesControllers, hasLength(1));
  });
}
