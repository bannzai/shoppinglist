import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/entity/app_user.dart';
import 'package:shoppinglist/entity/app_user_private.dart';
import 'package:shoppinglist/features/resolver/app_user_create.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/provider/app_user.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import '../../helpers/localized_test_app.dart';

/// 本人の文書をメモリに持つ [UserDatabase]。
class _FakeUserDatabase extends UserDatabase {
  _FakeUserDatabase({required this.documents}) : super(userID: 'user-1');

  /// 保存されている文書。キーは 'users' か 'privates'。
  final Map<String, Object?> documents;

  @override
  DocumentReference<AppUser> userReference() =>
      _FakeDocumentReference<AppUser>(key: 'users', documents: documents);

  @override
  DocumentReference<AppUserPrivate> privateReference() =>
      _FakeDocumentReference<AppUserPrivate>(
        key: 'privates',
        documents: documents,
      );
}

// ignore: subtype_of_sealed_class
/// [documents] の 1 件を指す参照。
class _FakeDocumentReference<T> extends Fake implements DocumentReference<T> {
  _FakeDocumentReference({required this.key, required this.documents});

  /// [documents] のキー。
  final String key;

  /// [_FakeUserDatabase] と共有する文書。
  final Map<String, Object?> documents;

  @override
  FirebaseFirestore get firestore => _FakeFirestore();

  @override
  Future<DocumentSnapshot<T>> get([GetOptions? options]) async =>
      _FakeDocumentSnapshot<T>(exists: documents.containsKey(key));
}

// ignore: subtype_of_sealed_class
/// 有無だけを持つ文書の読み取り結果。
class _FakeDocumentSnapshot<T> extends Fake implements DocumentSnapshot<T> {
  _FakeDocumentSnapshot({required this.exists});

  @override
  final bool exists;
}

/// batch() だけを実装した Firestore。
class _FakeFirestore extends Fake implements FirebaseFirestore {
  @override
  WriteBatch batch() => _FakeWriteBatch();
}

/// commit() で文書を保存する batch。
class _FakeWriteBatch extends Fake implements WriteBatch {
  /// commit() を待つ書き込み。
  final List<void Function()> _writes = [];

  @override
  void set<T>(DocumentReference<T> document, T data, [SetOptions? options]) {
    final reference = document as _FakeDocumentReference<T>;
    _writes.add(() => reference.documents[reference.key] = data);
  }

  @override
  Future<void> commit() async {
    for (final write in _writes) {
      write();
    }
  }
}

/// サインアウトの回数を数える Auth。
class _FakeFirebaseAuth extends Fake implements FirebaseAuth {
  _FakeFirebaseAuth({required this.currentUser});

  /// 今サインインしているユーザー。
  @override
  User? currentUser;

  /// signOut() が呼ばれた回数。
  int signOutCount = 0;

  @override
  Future<void> signOut() async {
    signOutCount++;
    currentUser = null;
  }
}

/// 端末に残るサインインの情報を持つユーザー。[reloadError] があれば reload() が失敗する。
class _FakeUser extends Fake implements User {
  // uid の既定値は、_FakeUserDatabase の userID と同じ人にするため。
  _FakeUser({this.uid = 'user-1', this.reloadError, this.onReload});

  @override
  final String uid;

  /// Auth への問い合わせが返すエラー。null なら認証のユーザーがまだある。
  FirebaseAuthException? reloadError;

  /// reload() の応答を待つ間に起きること。
  final void Function()? onReload;

  /// reload() が呼ばれた回数。
  int reloadCount = 0;

  @override
  String? get displayName => '表示名';

  @override
  String? get photoURL => 'https://example.com/icon.png';

  @override
  String? get email => 'user@example.com';

  @override
  Future<void> reload() async {
    reloadCount++;
    onReload?.call();
    if (reloadError case final error?) {
      throw error;
    }
  }
}

/// 前面にあるアプリを背面にする。
Future<void> _moveToBackground({required WidgetTester tester}) async {
  for (final state in [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
}

/// 背面にあるアプリを前面に戻す。
Future<void> _returnToForeground({required WidgetTester tester}) async {
  for (final state in [
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(state);
    await tester.pump();
  }
}

/// 前面にあるアプリに [AppUserCreateResolver] を表示する。中身は本人の文書がある時だけ [Placeholder] になる。
Future<void> _pumpResolver({
  required WidgetTester tester,
  required Map<String, Object?> documents,
  required Stream<AppUser?> appUsers,
  required _FakeFirebaseAuth firebaseAuth,
  required User firebaseUser,
}) async {
  final userDatabase = _FakeUserDatabase(documents: documents);
  tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [
        userDatabaseProvider.overrideWithValue(userDatabase),
        optionalAppUserProvider.overrideWith((ref) => appUsers),
        appUserCreateProvider.overrideWithValue(
          AppUserCreate(userDatabase: userDatabase, firebaseAuth: firebaseAuth),
        ),
      ],
      child: localizedTestApp(
        theme: buildAppTheme(accent: AccentPreset.shu),
        home: AppUserCreateResolver(
          firebaseUser: firebaseUser,
          builder: (_) => const Placeholder(),
        ),
      ),
    ),
  );
}

void main() {
  group('AppUserCreate', () {
    test('初めてサインインした人の users と privates の文書を作る', () async {
      final documents = <String, Object?>{};
      final firebaseUser = _FakeUser();
      final firebaseAuth = _FakeFirebaseAuth(currentUser: firebaseUser);

      await AppUserCreate(
        userDatabase: _FakeUserDatabase(documents: documents),
        firebaseAuth: firebaseAuth,
      ).call(firebaseUser: firebaseUser);

      final appUser = documents['users'] as AppUser;
      expect(appUser.id, 'user-1');
      expect(appUser.name, '表示名');
      expect(appUser.iconImageURL, 'https://example.com/icon.png');
      final appUserPrivate = documents['privates'] as AppUserPrivate;
      expect(appUserPrivate.userID, 'user-1');
      expect(appUserPrivate.email, 'user@example.com');
      expect(firebaseAuth.signOutCount, 0);
    });

    for (final code in ['user-not-found', 'user-token-expired']) {
      test('認証のユーザーが既に無い時 ($code) は文書を作らずサインアウトする', () async {
        final documents = <String, Object?>{};
        final firebaseUser = _FakeUser(
          reloadError: FirebaseAuthException(code: code),
        );
        final firebaseAuth = _FakeFirebaseAuth(currentUser: firebaseUser);

        await AppUserCreate(
          userDatabase: _FakeUserDatabase(documents: documents),
          firebaseAuth: firebaseAuth,
        ).call(firebaseUser: firebaseUser);

        expect(documents, isEmpty);
        expect(firebaseAuth.signOutCount, 1);
      });
    }

    test('問い合わせている間に別のユーザーでサインインしたら、そのユーザーをサインアウトしない', () async {
      final documents = <String, Object?>{};
      final firebaseAuth = _FakeFirebaseAuth(currentUser: null);
      final firebaseUser = _FakeUser(
        reloadError: FirebaseAuthException(code: 'user-not-found'),
        onReload: () => firebaseAuth.currentUser = _FakeUser(uid: 'user-2'),
      );
      firebaseAuth.currentUser = firebaseUser;

      await AppUserCreate(
        userDatabase: _FakeUserDatabase(documents: documents),
        firebaseAuth: firebaseAuth,
      ).call(firebaseUser: firebaseUser);

      expect(firebaseAuth.currentUser?.uid, 'user-2');
      expect(firebaseAuth.signOutCount, 0);
      expect(documents, isEmpty);
    });

    test('Auth に問い合わせられない時は文書を作らず、サインアウトもせずにエラーを投げる', () async {
      final documents = <String, Object?>{};
      final firebaseUser = _FakeUser(
        reloadError: FirebaseAuthException(code: 'network-request-failed'),
      );
      final firebaseAuth = _FakeFirebaseAuth(currentUser: firebaseUser);

      await expectLater(
        AppUserCreate(
          userDatabase: _FakeUserDatabase(documents: documents),
          firebaseAuth: firebaseAuth,
        ).call(firebaseUser: firebaseUser),
        throwsA(isA<FirebaseAuthException>()),
      );

      expect(documents, isEmpty);
      expect(firebaseAuth.signOutCount, 0);
    });

    test('文書が既にある時は Auth に問い合わせず、文書を変えない', () async {
      final documents = <String, Object?>{'users': 'existing'};
      final firebaseUser = _FakeUser();

      await AppUserCreate(
        userDatabase: _FakeUserDatabase(documents: documents),
        firebaseAuth: _FakeFirebaseAuth(currentUser: firebaseUser),
      ).call(firebaseUser: firebaseUser);

      expect(documents, {'users': 'existing'});
      expect(firebaseUser.reloadCount, 0);
    });
  });

  group('AppUserCreateResolver', () {
    testWidgets('アプリを開いたままの間に別の端末でアカウントを削除したら、前面に戻した時に文書を作らずサインアウトする', (
      tester,
    ) async {
      final documents = <String, Object?>{'users': 'existing'};
      final firebaseUser = _FakeUser();
      final firebaseAuth = _FakeFirebaseAuth(currentUser: firebaseUser);
      final appUsers = StreamController<AppUser?>();
      addTearDown(appUsers.close);
      await _pumpResolver(
        tester: tester,
        documents: documents,
        appUsers: appUsers.stream,
        firebaseAuth: firebaseAuth,
        firebaseUser: firebaseUser,
      );
      appUsers.add(const AppUser(id: 'user-1'));
      await tester.pump();
      await tester.pump();
      expect(find.byType(Placeholder), findsOneWidget);

      // 削除の処理の途中: 文書だけが消え、認証のユーザーはまだある。
      documents.clear();
      appUsers.add(null);
      await tester.pump();
      await tester.pump();
      expect(find.byType(Placeholder), findsNothing);
      expect(documents, isEmpty);
      expect(firebaseAuth.signOutCount, 0);

      // 削除が終わった後に、アプリを背面から前面に戻す。
      firebaseUser.reloadError = FirebaseAuthException(code: 'user-not-found');
      await _moveToBackground(tester: tester);
      expect(firebaseAuth.signOutCount, 0);
      await _returnToForeground(tester: tester);

      expect(firebaseAuth.signOutCount, 1);
      expect(documents, isEmpty);
    });

    for (final (description, appUser) in [
      ('本人の文書がある間', const AppUser(id: 'user-1')),
      ('本人の文書を読み込んでいる間', null),
    ]) {
      testWidgets('$descriptionは、アプリを前面に戻しても Auth に問い合わせない', (tester) async {
        final firebaseUser = _FakeUser();
        final appUsers = StreamController<AppUser?>();
        addTearDown(appUsers.close);
        await _pumpResolver(
          tester: tester,
          documents: {'users': 'existing'},
          appUsers: appUsers.stream,
          firebaseAuth: _FakeFirebaseAuth(currentUser: firebaseUser),
          firebaseUser: firebaseUser,
        );
        if (appUser != null) {
          appUsers.add(appUser);
        }
        await tester.pump();
        await tester.pump();
        expect(
          find.byType(Placeholder),
          appUser == null ? findsNothing : findsOneWidget,
        );

        await _moveToBackground(tester: tester);
        await _returnToForeground(tester: tester);

        expect(firebaseUser.reloadCount, 0);
      });
    }
  });
}
