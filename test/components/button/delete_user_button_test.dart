import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/components/button/user_delete.dart';
import 'package:shoppinglist/components/error/alert.dart';
import 'package:shoppinglist/features/resolver/auth.dart';
import 'package:shoppinglist/l10n/l10n.dart';
import 'package:shoppinglist/utils/functions/firebase_function.dart';
import 'package:shoppinglist/utils/logger/analytics.dart';
import 'package:shoppinglist/utils/logger/error.dart';

import '../../helpers/localized_test_app.dart';

/// Firebase に送らない Analytics。
class _SilentAnalytics extends Analytics {
  @override
  void logEvent({
    required String name,
    required Map<String, Object>? parameters,
  }) {}
}

/// Crashlytics に送らない ErrorLogger。
class _SilentErrorLogger extends ErrorLogger {
  @override
  void recordError(dynamic exception, StackTrace? stack) {}

  @override
  void log(String message) {}
}

void main() {
  final l10n = lookupAppLocalizations(const Locale('ja'));
  late Analytics originalAnalytics;
  late ErrorLogger originalErrorLogger;

  setUp(() {
    originalAnalytics = analytics;
    originalErrorLogger = errorLogger;
    analytics = _SilentAnalytics();
    errorLogger = _SilentErrorLogger();
  });

  tearDown(() {
    analytics = originalAnalytics;
    errorLogger = originalErrorLogger;
  });

  /// 削除のボタンを押し、確認のダイアログで削除を確定する。
  Future<void> confirmDelete(
    WidgetTester tester, {
    required Future<void> Function() deleteAccount,
  }) async {
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          firebaseUserChangesProvider.overrideWith(
            (ref) => Stream<User?>.value(null),
          ),
        ],
        child: localizedTestApp(
          home: Scaffold(body: DeleteUserButton(deleteAccount: deleteAccount)),
        ),
      ),
    );
    await tester.tap(find.byType(OutlinedButton));
    await tester.pumpAndSettle();
    await tester.tap(find.text(l10n.accountDeleteConfirmButton));
    await tester.pumpAndSettle();
  }

  testWidgets('削除に成功すると、完了のダイアログを出す', (tester) async {
    var deleteCount = 0;

    await confirmDelete(tester, deleteAccount: () async => deleteCount++);

    expect(deleteCount, 1);
    expect(find.text(l10n.accountDeleteCompletedTitle), findsOneWidget);
    expect(find.text(l10n.accountDeleteReauthTitle), findsNothing);
    expect(find.byType(ErrorAlert), findsNothing);
  });

  testWidgets('statusCode が 401 の時は、再ログインのダイアログを出す', (tester) async {
    await confirmDelete(
      tester,
      deleteAccount:
          () async =>
              throw FunctionsCallException('再ログインが必要です', statusCode: 401),
    );

    expect(find.text(l10n.accountDeleteReauthTitle), findsOneWidget);
    expect(find.text(l10n.accountDeleteCompletedTitle), findsNothing);
    expect(find.byType(ErrorAlert), findsNothing);
  });

  testWidgets('statusCode の無い失敗は、エラーのメッセージを出す', (tester) async {
    await confirmDelete(
      tester,
      deleteAccount:
          () async =>
              throw FunctionsCallException('アカウントの削除に失敗しました', statusCode: null),
    );

    expect(find.byType(ErrorAlert), findsOneWidget);
    expect(find.textContaining('アカウントの削除に失敗しました'), findsOneWidget);
    expect(find.text(l10n.accountDeleteReauthTitle), findsNothing);
    expect(find.text(l10n.accountDeleteCompletedTitle), findsNothing);
  });
}
