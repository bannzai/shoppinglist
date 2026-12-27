import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shoppinglist/features/paywall/paywall.dart';
import 'package:shoppinglist/features/paywall/paywall_page.dart';
import 'package:shoppinglist/l10n/l10n.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import 'package:shoppinglist/utils/logger/analytics.dart';
import 'package:shoppinglist/utils/purchase/purchase.dart';

import '../../helpers/localized_test_app.dart';

/// Firebase に送らず、送信を頼まれたイベントを順に溜める Analytics。
class _RecordingAnalytics extends Analytics {
  /// 送信を頼まれた順に並ぶイベントの名前とパラメーター。
  final events = <({String name, Map<String, Object>? parameters})>[];

  @override
  void logEvent({
    required String name,
    required Map<String, Object>? parameters,
  }) {
    events.add((name: name, parameters: parameters));
  }
}

/// ストアを呼ばず、[result] の完了を購入の結果として返す Purchase。
class _FakePurchase extends Purchase {
  _FakePurchase({required this.result});

  /// 購入の処理の結果。完了させるまで購入の途中の状態が続く。
  final Completer<bool> result;

  @override
  Future<bool> call(AppLocalizations l10n, Package package) => result.future;
}

/// Package の生成に要る、プランの提示元の情報。
const _offeringContext = PresentedOfferingContext('default', null, null);

/// 案内の画面に出す月額のプラン。
const _monthlyPackage = Package(
  'monthly',
  PackageType.monthly,
  StoreProduct('monthly', '', 'Monthly', 1, '¥1', 'JPY'),
  _offeringContext,
);

/// 案内の画面に出す年額のプラン。
const _annualPackage = Package(
  'annual',
  PackageType.annual,
  StoreProduct('annual', '', 'Annual', 10, '¥10', 'JPY'),
  _offeringContext,
);

void main() {
  late Analytics originalAnalytics;
  late _RecordingAnalytics recordingAnalytics;

  setUp(() {
    originalAnalytics = analytics;
    recordingAnalytics = _RecordingAnalytics();
    analytics = recordingAnalytics;
  });

  tearDown(() {
    analytics = originalAnalytics;
  });

  /// [eventName] のイベントのパラメーターを送られた順に返す。長さが送られた回数になる。
  List<Map<String, Object>?> parametersOf({required String eventName}) => [
    for (final event in recordingAnalytics.events)
      if (event.name == eventName) event.parameters,
  ];

  /// 案内の画面を [showPaywall] で開く。プランは [offerings] が完了するまで読み込み中になる。
  Future<void> openPaywall(
    WidgetTester tester, {
    required Completer<Offerings> offerings,
    required Completer<bool> purchaseResult,
  }) async {
    // 2 つのプランの購入ボタンがスクロールせずに画面に収まる高さ。
    tester.view.physicalSize = const Size(800, 1600);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);

    final navigatorKey = GlobalKey<NavigatorState>();
    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          offeringsProvider.overrideWith((ref) => offerings.future),
          monthlyPackageProvider.overrideWith((ref) => _monthlyPackage),
          annualPackageProvider.overrideWith((ref) => _annualPackage),
          lifetimePackageProvider.overrideWith((ref) => null),
          purchaseProvider.overrideWithValue(
            _FakePurchase(result: purchaseResult),
          ),
        ],
        child: localizedTestApp(
          theme: buildAppTheme(accent: AccentPreset.shu),
          navigatorKey: navigatorKey,
          home: const Scaffold(),
        ),
      ),
    );
    unawaited(showPaywall(context: navigatorKey.currentContext!));
    // 読み込み中のインジケーターが動き続けるため pumpAndSettle は使えない。
    await tester.pump();
    await tester.pump(const Duration(seconds: 1));
    expect(find.byType(PaywallPage), findsOneWidget);
  }

  /// 案内の画面を開いて [package] の購入ボタンを押し、購入の途中の状態にする。
  ///
  /// 戻り値を完了させると購入の処理が終わる。
  Future<Completer<bool>> openPaywallAndTapSubscribe(
    WidgetTester tester, {
    required Package package,
  }) async {
    final purchaseResult = Completer<bool>();
    await openPaywall(
      tester,
      offerings: Completer<Offerings>()..complete(const Offerings({})),
      purchaseResult: purchaseResult,
    );
    await tester.pumpAndSettle();
    await tester.tap(
      find.byKey(Key('paywall_subscribe_${package.packageType.name}')),
    );
    await tester.pump();
    expect(parametersOf(eventName: 'tap_paywall_subscribe'), hasLength(1));
    expect(parametersOf(eventName: 'paywall_purchase_success'), isEmpty);
    return purchaseResult;
  }

  group('paywall_shown', () {
    testWidgets('案内の画面を開くと 1 回送られ、画面が再描画されても増えない', (tester) async {
      final offerings = Completer<Offerings>();
      await openPaywall(
        tester,
        offerings: offerings,
        purchaseResult: Completer<bool>(),
      );
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(parametersOf(eventName: 'paywall_shown'), [null]);

      // 読み込み中からプランの一覧へ変わる再描画を起こす。
      offerings.complete(const Offerings({}));
      await tester.pumpAndSettle();
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(
        find.byKey(const Key('paywall_subscribe_monthly')),
        findsOneWidget,
      );

      expect(parametersOf(eventName: 'paywall_shown'), [null]);
    });

    testWidgets('閉じてから開き直すと、開いた回数だけ送られる', (tester) async {
      await openPaywall(
        tester,
        offerings: Completer<Offerings>()..complete(const Offerings({})),
        purchaseResult: Completer<bool>(),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.byType(PaywallPage), findsNothing);
      expect(parametersOf(eventName: 'paywall_shown'), hasLength(1));

      unawaited(showPaywall(context: tester.element(find.byType(Scaffold))));
      await tester.pumpAndSettle();

      expect(find.byType(PaywallPage), findsOneWidget);
      expect(parametersOf(eventName: 'paywall_shown'), hasLength(2));
    });
  });

  group('paywall_purchase_success', () {
    for (final package in [_monthlyPackage, _annualPackage]) {
      testWidgets(
        '購入の処理が true を返すと packageType (${package.packageType.name}) 付きで 1 回送られる',
        (tester) async {
          (await openPaywallAndTapSubscribe(
            tester,
            package: package,
          )).complete(true);
          await tester.pumpAndSettle();

          expect(find.byType(PaywallPage), findsNothing);
          expect(parametersOf(eventName: 'paywall_purchase_success'), [
            {'packageType': package.packageType.name},
          ]);
        },
      );
    }

    testWidgets('購入の処理が false を返すと送られない', (tester) async {
      (await openPaywallAndTapSubscribe(
        tester,
        package: _monthlyPackage,
      )).complete(false);
      await tester.pumpAndSettle();

      expect(find.byType(PaywallPage), findsOneWidget);
      expect(parametersOf(eventName: 'paywall_purchase_success'), isEmpty);
    });

    testWidgets('購入の処理が例外を投げると送られない', (tester) async {
      (await openPaywallAndTapSubscribe(
        tester,
        package: _monthlyPackage,
      )).completeError(const FormatException('購入に失敗'));
      await tester.pumpAndSettle();

      expect(find.byType(SnackBar), findsOneWidget);
      expect(parametersOf(eventName: 'paywall_purchase_success'), isEmpty);
    });

    testWidgets('購入の処理の途中で案内の画面を閉じても、true が返れば送られる', (tester) async {
      final purchaseResult = await openPaywallAndTapSubscribe(
        tester,
        package: _monthlyPackage,
      );
      await tester.tap(find.byIcon(Icons.close));
      await tester.pumpAndSettle();
      expect(find.byType(PaywallPage), findsNothing);

      purchaseResult.complete(true);
      await tester.pumpAndSettle();

      expect(parametersOf(eventName: 'paywall_purchase_success'), [
        {'packageType': 'monthly'},
      ]);
    });
  });
}
