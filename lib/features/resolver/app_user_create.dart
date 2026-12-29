// ignore: implementation_imports
import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/components/loading/loading.dart';
import 'package:shoppinglist/components/error/retry_page.dart';
import 'package:shoppinglist/entity/app_user.dart';
import 'package:shoppinglist/entity/app_user_private.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/provider/app_user.dart';
import 'package:shoppinglist/provider/user_developer_token_sync.dart';
import 'package:riverpod_annotation/experimental/scope.dart';

class AppUserCreate {
  final UserDatabase userDatabase;

  /// 認証のユーザーが既に無い時にサインアウトする Auth。
  final FirebaseAuth firebaseAuth;

  AppUserCreate({required this.userDatabase, required this.firebaseAuth});

  /// 本人の文書が無い時に、端末に残るサインインの情報から users と privates の文書を作る。
  ///
  /// 別の端末でアカウントを削除した後も、この端末のサインインの情報と ID トークンはしばらく残る。
  /// 消した人の文書を作り直さないように、作る前に Auth へ問い合わせ、認証のユーザーが既に無ければサインアウトする。
  Future<void> call({required User firebaseUser}) async {
    final document = await userDatabase.userReference().get();
    if (document.exists) {
      return;
    }
    try {
      await firebaseUser.reload();
    } on FirebaseAuthException catch (e) {
      if (e.code == 'user-not-found' || e.code == 'user-token-expired') {
        await firebaseAuth.signOut();
        return;
      }
      rethrow;
    }
    final batch = userDatabase.userReference().firestore.batch();
    batch.set(
      userDatabase.userReference(),
      AppUser(
        id: userDatabase.userID,
        name: firebaseUser.displayName,
        iconImageURL: firebaseUser.photoURL,
      ),
      SetOptions(merge: true),
    );
    batch.set(
      userDatabase.privateReference(),
      AppUserPrivate(
        id: AppUserPrivate.documentID(userID: userDatabase.userID),
        userID: userDatabase.userID,
        email: firebaseUser.email,
        fcmTokens: [],
      ),
      SetOptions(merge: true),
    );
    await batch.commit();
  }
}

/// AppUserドキュメントの作成を担当するResolver。
/// appUserProvider（data()!）はここでは使用しない。初回ログイン時にドキュメントが
/// まだ存在しない状態でストリームが発火すると Null check エラーになるため、
/// optionalAppUserProvider（data()、nullable）を使用する。
@Dependencies([optionalAppUser, userDatabase, userDeveloperTokenSync])
class AppUserCreateResolver extends HookConsumerWidget {
  final User firebaseUser;
  final Widget Function(BuildContext) builder;

  const AppUserCreateResolver({
    super.key,
    required this.firebaseUser,
    required this.builder,
  });

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final optionalAppUser = ref.watch(optionalAppUserProvider);
    final appUserCreate = AppUserCreate(
      userDatabase: ref.watch(userDatabaseProvider),
      firebaseAuth: FirebaseAuth.instance,
    );
    final userDeveloperTokenSync = ref.watch(userDeveloperTokenSyncProvider);

    // 初回ログイン時にFirestoreにAppUserドキュメントが存在しない場合、ここで作成する。
    // 続けて dart-define SHOPPINGLIST_DEVELOPER_TOKEN を users/{uid}.developerToken に upsert する。
    // この処理はユーザーごとに一度だけ実行されればよいため、依存配列は空にする。
    useEffect(() {
      () async {
        await appUserCreate(firebaseUser: firebaseUser);
        await userDeveloperTokenSync();
      }();
      return null;
    }, []);

    return optionalAppUser.when(
      data: (appUser) {
        if (appUser == null) {
          return LaunchLoading.shared();
        }
        return builder(context);
      },
      error: (e, st) => RetryPage(exception: e, stackTrace: st),
      loading: () => LaunchLoading.shared(),
    );
  }
}
