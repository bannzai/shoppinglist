import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:shoppinglist/features/previews/preview_app.dart';
import 'package:shoppinglist/features/previews/previews_page.dart';
import 'package:shoppinglist/features/previews/screens/ai_review_sheet_preview.dart';
import 'package:shoppinglist/l10n/l10n.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import '../../helpers/localized_test_app.dart';

void main() {
  testWidgets('PreviewApp provides AppThemeExtension', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: PreviewApp()));

    final context = tester.element(find.byType(PreviewsPage));
    final tokens = Theme.of(context).extension<AppThemeExtension>();

    expect(tokens, isNotNull);
    expect(tokens!.accentPreset, AccentPreset.shu);
  });

  testWidgets('PreviewsPage lists onboarding and auth previews', (
    tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: PreviewApp()));

    expect(find.text('OnboardingPage'), findsOneWidget);
    expect(find.text('AuthPage'), findsOneWidget);
  });

  testWidgets('PreviewsPage lists 3 new modal/dialog previews (PR-9 拡張)', (
    tester,
  ) async {
    await tester.pumpWidget(const ProviderScope(child: PreviewApp()));

    // ListView の末尾 3 entries を scrollUntilVisible で順に確認する
    final listFinder = find.byType(ListView);
    for (final entry in const [
      'AIReviewSheet',
      'SignOutDialog',
      'GroupInvitationVerifying',
    ]) {
      await tester.scrollUntilVisible(
        find.text(entry),
        200,
        scrollable: find.descendant(
          of: listFinder,
          matching: find.byType(Scrollable),
        ),
      );
      expect(find.text(entry), findsOneWidget);
    }
  });

  for (final photoCount in const [0, 1, 3]) {
    testWidgets('AIReviewSheetPreview は写真 $photoCount 枚のシートを開く', (
      tester,
    ) async {
      await tester.runAsync(() async {
        await tester.pumpWidget(
          localizedTestApp(
            theme: buildAppTheme(accent: AccentPreset.shu),
            home: AIReviewSheetPreview(photoCount: photoCount),
          ),
        );
        // 写真の書き出しは実際のファイル入出力のため、シートが開くまで待つ。
        for (
          var i = 0;
          i < 50 && find.byType(BottomSheet).evaluate().isEmpty;
          i++
        ) {
          await Future<void>.delayed(const Duration(milliseconds: 100));
          await tester.pump();
        }
      });
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byType(Image), findsNWidgets(photoCount));
    });
  }

  testWidgets('PreviewApp はローカライズ文字列を使う画面を表示できる', (tester) async {
    await tester.pumpWidget(const ProviderScope(child: PreviewApp()));

    expect(
      Localizations.of<AppLocalizations>(
        tester.element(find.byType(PreviewsPage)),
        AppLocalizations,
      ),
      isNotNull,
    );
  });
}
