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
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'app_user_create.g.dart';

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
    if (await signOutIfAuthUserIsMissing(firebaseUser: firebaseUser)) {
      return;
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

  /// Auth へ問い合わせ、認証のユーザーが既に無ければサインアウトして true を返す。
  ///
  /// 問い合わせている間に別のユーザーでサインインしていた時は、そのユーザーをサインアウトせずに true を返す。
  /// 問い合わせに失敗した時 (通信エラー等) は、サインアウトせずにエラーを投げる。
  Future<bool> signOutIfAuthUserIsMissing({required User firebaseUser}) async {
    try {
      await firebaseUser.reload();
    } on FirebaseAuthException catch (error) {
      // アカウントを削除した後に Auth が返すコード。user-token-expired は、削除でリフレッシュトークンが失効した時に返りうる。
      // iOS: https://firebase.google.com/docs/auth/ios/errors
      // Android: https://firebase.google.com/docs/reference/android/com/google/firebase/auth/FirebaseAuthInvalidUserException
      // 削除でリフレッシュトークンが失効すること: https://firebase.google.com/docs/auth/admin/manage-sessions
      if (error.code == 'user-not-found' ||
          error.code == 'user-token-expired') {
        if (firebaseAuth.currentUser?.uid == firebaseUser.uid) {
          await firebaseAuth.signOut();
        }
        return true;
      }
      rethrow;
    }
    return false;
  }
}

/// [AppUserCreate] を提供する Provider。
@Riverpod(dependencies: [userDatabase])
AppUserCreate appUserCreate(Ref ref) {
  return AppUserCreate(
    userDatabase: ref.watch(userDatabaseProvider),
    firebaseAuth: FirebaseAuth.instance,
  );
}

/// AppUserドキュメントの作成を担当するResolver。
/// appUserProvider（data()!）はここでは使用しない。初回ログイン時にドキュメントが
/// まだ存在しない状態でストリームが発火すると Null check エラーになるため、
/// optionalAppUserProvider（data()、nullable）を使用する。
@Dependencies([optionalAppUser, appUserCreate, userDeveloperTokenSync])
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
    final appUserCreate = ref.watch(appUserCreateProvider);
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

    // アプリを開いたままの間に別の端末でアカウントを削除すると、本人の文書だけが先に消える。
    // 文書が無い間は、アプリを前面に戻すたびに認証のユーザーを確かめ、無ければサインインの画面に戻す。
    // 削除の処理の途中は認証のユーザーがまだ残っているため、ここでは文書を作らない。
    final appLifecycleState = useAppLifecycleState();
    final isAppUserMissing =
        optionalAppUser.hasValue && optionalAppUser.value == null;
    useEffect(() {
      if (isAppUserMissing && appLifecycleState == AppLifecycleState.resumed) {
        appUserCreate.signOutIfAuthUserIsMissing(firebaseUser: firebaseUser);
      }
      return null;
    }, [isAppUserMissing, appLifecycleState]);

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
