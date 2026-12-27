import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_hooks/flutter_hooks.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:shoppinglist/components/primitives/app_pill.dart';
import 'package:shoppinglist/l10n/l10n.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import 'package:shoppinglist/utils/config/feature_flags.dart';
import 'package:shoppinglist/utils/error/error_display.dart';
import 'package:shoppinglist/utils/logger/analytics.dart';
import 'package:shoppinglist/utils/purchase/purchase.dart';
import 'package:shoppinglist/utils/stdlib/navigator.dart';
import 'package:url_launcher/url_launcher.dart';

/// プレミアムプランへのアップグレード画面。
///
/// `design_handoff_shopping_list/source/screens-settings.jsx#PaywallPage` 相当。
///
/// 現在 RevenueCat Offering の monthly / annual / lifetime Package を提示し、
/// 選択された Package で `purchaseProvider.call()` 経由で RC に購入リクエストを送る。
class PaywallPage extends ConsumerWidget {
  const PaywallPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.appTheme;
    final neutral = tokens.neutral;
    final offerings = ref.watch(offeringsProvider);

    return Scaffold(
      backgroundColor: neutral.paper,
      appBar: AppBar(
        leading: IconButton(
          icon: const Icon(Icons.close),
          onPressed: () => Navigator.of(context).pop(),
        ),
        title: const SizedBox.shrink(),
        backgroundColor: neutral.paper,
      ),
      // 左右の safe area を避ける。ListView は padding を明示すると MediaQuery の
      // inset を足さないため、画面の端にステータスバーの列がある iPhone Duo では
      // 機能一覧のチェックと購入ボタンが列の下に重なっていた (issue #640)。
      // 上下は AppBar と ListView の余白がこれまでどおり担う。
      body: SafeArea(
        top: false,
        bottom: false,
        child: offerings.when(
          loading: () => const _LoadingBody(),
          error:
              (e, st) => _ErrorBody(
                exception: e,
                stackTrace: st,
                onRetry: () {
                  analytics.logEvent(
                    name: 'tap_paywall_retry',
                    parameters: null,
                  );
                  ref.invalidate(offeringsProvider);
                },
              ),
          data: (_) {
            final monthly = ref.watch(monthlyPackageProvider);
            final annual = ref.watch(annualPackageProvider);
            final lifetime = ref.watch(lifetimePackageProvider);
            if (monthly == null && annual == null && lifetime == null) {
              return const _NoPlansBody();
            }
            return ListView(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 32),
              children: [
                const _Hero(),
                const SizedBox(height: 24),
                const _FeatureGrid(),
                const SizedBox(height: 24),
                if (monthly != null) _PaywallPackageTile(package: monthly),
                if (annual != null)
                  _PaywallPackageTile(package: annual, recommended: true),
                if (lifetime != null) _PaywallPackageTile(package: lifetime),
                const SizedBox(height: 16),
                Center(
                  child: Text(
                    context.l10n.paywallSubscriptionNote,
                    textAlign: TextAlign.center,
                    style: Theme.of(
                      context,
                    ).textTheme.labelSmall?.copyWith(color: neutral.ink3),
                  ),
                ),
                const SizedBox(height: 12),
                const _PaywallFooterLinks(),
              ],
            );
          },
        ),
      ),
    );
  }
}

/// Paywall フッタの 3 リンク（利用規約・プライバシー・復元）。
class _PaywallFooterLinks extends ConsumerWidget {
  const _PaywallFooterLinks();

  static const _termsUrl = 'https://bannzai.github.io/shoppinglist/Terms';
  static const _privacyUrl =
      'https://bannzai.github.io/shoppinglist/PrivacyPolicy';

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.appTheme;
    final linkStyle = Theme.of(context).textTheme.labelSmall?.copyWith(
      color: tokens.accent,
      decoration: TextDecoration.underline,
      decorationColor: tokens.accent,
      decorationThickness: 1,
    );
    final separatorStyle = Theme.of(
      context,
    ).textTheme.labelSmall?.copyWith(color: tokens.neutral.ink4);
    return Center(
      child: Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: context.l10n.settingsTermsOfService,
              style: linkStyle,
              recognizer:
                  TapGestureRecognizer()
                    ..onTap = () {
                      analytics.logEvent(
                        name: 'tap_paywall_terms',
                        parameters: null,
                      );
                      launchUrl(
                        Uri.parse(_termsUrl),
                        mode: LaunchMode.externalApplication,
                      );
                    },
            ),
            TextSpan(text: '   ·   ', style: separatorStyle),
            TextSpan(
              text: context.l10n.paywallPrivacyLink,
              style: linkStyle,
              recognizer:
                  TapGestureRecognizer()
                    ..onTap = () {
                      analytics.logEvent(
                        name: 'tap_paywall_privacy',
                        parameters: null,
                      );
                      launchUrl(
                        Uri.parse(_privacyUrl),
                        mode: LaunchMode.externalApplication,
                      );
                    },
            ),
            TextSpan(text: '   ·   ', style: separatorStyle),
            TextSpan(
              text: context.l10n.paywallRestore,
              style: linkStyle,
              recognizer:
                  TapGestureRecognizer()
                    ..onTap = () async {
                      analytics.logEvent(
                        name: 'tap_paywall_restore',
                        parameters: null,
                      );
                      try {
                        await Purchases.restorePurchases();
                        if (!context.mounted) {
                          return;
                        }
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text(context.l10n.paywallRestored)),
                        );
                      } catch (e, st) {
                        if (!context.mounted) {
                          return;
                        }
                        showErrorSnackBar(context, e, st);
                      }
                    },
            ),
          ],
        ),
      ),
    );
  }
}

/// プレミアムタイトル + crown のヒーロー。
class _Hero extends StatelessWidget {
  const _Hero();

  @override
  Widget build(BuildContext context) {
    final tokens = context.appTheme;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          width: 64,
          height: 64,
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topLeft,
              end: Alignment.bottomRight,
              colors: [tokens.accent, const Color(0xFF7C2A07)],
            ),
            borderRadius: BorderRadius.circular(18),
            boxShadow: [
              BoxShadow(
                color: tokens.accent.withValues(alpha: 0.3),
                blurRadius: 16,
                offset: const Offset(0, 6),
              ),
            ],
          ),
          alignment: Alignment.center,
          child: const Icon(
            Icons.workspace_premium,
            color: Colors.white,
            size: 32,
          ),
        ),
        const SizedBox(height: 16),
        Text(
          context.l10n.paywallHeroTitle,
          style: Theme.of(context).textTheme.headlineSmall?.copyWith(
            fontWeight: FontWeight.w800,
            color: tokens.neutral.ink,
            letterSpacing: -0.015,
          ),
        ),
        const SizedBox(height: 8),
        Text(
          context.l10n.paywallHeroDescription,
          style: Theme.of(context).textTheme.bodySmall?.copyWith(
            color: tokens.neutral.ink2,
            height: 1.6,
          ),
        ),
      ],
    );
  }
}

/// 特典リスト。
class _FeatureGrid extends StatelessWidget {
  const _FeatureGrid();

  @override
  Widget build(BuildContext context) {
    final tokens = context.appTheme;
    final l10n = context.l10n;
    final features = <(IconData, String)>[
      // 店舗ごとの並び順はファーストリリースでは非表示 (issue #465)。
      if (shoppingLocationFeatureEnabled)
        (Icons.location_on_outlined, l10n.paywallFeatureLocationOrder),
      (Icons.photo_camera_outlined, l10n.paywallFeaturePhotoExtraction),
      (Icons.auto_fix_high, l10n.paywallFeatureUrlExtraction),
      (Icons.palette_outlined, l10n.paywallFeatureThemeColors),
      (Icons.all_inclusive, l10n.paywallFeatureUnlimitedRetention),
      (Icons.receipt_long_outlined, l10n.paywallFeatureReceipt),
    ];
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: tokens.neutral.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: tokens.neutral.divider, width: 0.5),
      ),
      child: Column(
        children: [
          for (final (icon, label) in features) ...[
            _FeatureRow(icon: icon, label: label),
            if (label != features.last.$2) const SizedBox(height: 8),
          ],
        ],
      ),
    );
  }
}

class _FeatureRow extends StatelessWidget {
  final IconData icon;
  final String label;
  const _FeatureRow({required this.icon, required this.label});

  @override
  Widget build(BuildContext context) {
    final tokens = context.appTheme;
    return Row(
      children: [
        Icon(icon, size: 18, color: tokens.accent),
        const SizedBox(width: 12),
        Expanded(
          child: Text(
            label,
            style: Theme.of(context).textTheme.labelLarge?.copyWith(
              color: tokens.neutral.ink,
              fontWeight: FontWeight.w500,
            ),
          ),
        ),
        Icon(Icons.check_circle, size: 16, color: tokens.neutral.ok),
      ],
    );
  }
}

class _LoadingBody extends StatelessWidget {
  const _LoadingBody();
  @override
  Widget build(BuildContext context) {
    return const Center(child: CircularProgressIndicator());
  }
}

class _ErrorBody extends HookWidget {
  final Object exception;
  final StackTrace? stackTrace;
  final VoidCallback onRetry;
  const _ErrorBody({
    required this.exception,
    required this.stackTrace,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) {
    // 表示と同時に生のエラーを一度だけ記録する。exception が変わった時のみ再記録。
    useEffect(() {
      logError(exception, stackTrace);
      return null;
    }, [exception]);

    final tokens = context.appTheme;
    return Center(
      child: Container(
        margin: const EdgeInsets.all(24),
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: tokens.neutral.dangerSoft,
          borderRadius: BorderRadius.circular(18),
        ),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('📡', style: Theme.of(context).textTheme.displayMedium),
            const SizedBox(height: 8),
            Text(
              describeError(context.l10n, exception, stackTrace).message,
              textAlign: TextAlign.center,
              style: Theme.of(
                context,
              ).textTheme.bodySmall?.copyWith(color: tokens.neutral.ink2),
            ),
            const SizedBox(height: 16),
            AppPill(
              label: context.l10n.commonRetry,
              variant: AppPillVariant.accent,
              onPressed: onRetry,
              icon: null,
            ),
          ],
        ),
      ),
    );
  }
}

class _NoPlansBody extends StatelessWidget {
  const _NoPlansBody();
  @override
  Widget build(BuildContext context) {
    final tokens = context.appTheme;
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Text(
          context.l10n.paywallNoPlans,
          textAlign: TextAlign.center,
          style: Theme.of(
            context,
          ).textTheme.bodyMedium?.copyWith(color: tokens.neutral.ink2),
        ),
      ),
    );
  }
}

/// 1 つの Package を行として表示し、ボタンタップで購入フローを起動するタイル。
class _PaywallPackageTile extends ConsumerWidget {
  const _PaywallPackageTile({required this.package, this.recommended = false});

  final Package package;
  final bool recommended;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tokens = context.appTheme;
    final neutral = tokens.neutral;
    final purchase = ref.watch(purchaseProvider);
    return Container(
      margin: const EdgeInsets.only(top: 12),
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      decoration: BoxDecoration(
        color: neutral.card,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(
          color: recommended ? tokens.accent : neutral.divider,
          width: recommended ? 1.5 : 0.5,
        ),
        boxShadow:
            recommended
                ? [
                  BoxShadow(
                    color: tokens.accent.withValues(alpha: 0.15),
                    blurRadius: 12,
                    offset: const Offset(0, 4),
                  ),
                ]
                : null,
      ),
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Flexible(
                      child: Text(
                        package.storeProduct.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: Theme.of(context).textTheme.bodyMedium?.copyWith(
                          fontWeight: FontWeight.w700,
                          color: neutral.ink,
                        ),
                      ),
                    ),
                    if (recommended) ...[
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 8,
                          vertical: 2,
                        ),
                        decoration: BoxDecoration(
                          color: tokens.accentSoft,
                          borderRadius: BorderRadius.circular(999),
                        ),
                        child: Text(
                          context.l10n.paywallRecommendedBadge,
                          style: TextStyle(
                            fontSize: 11,
                            fontWeight: FontWeight.w700,
                            color: tokens.accent,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
                const SizedBox(height: 4),
                Text(
                  package.storeProduct.priceString,
                  style: monoTextStyle(
                    fontSize: 19,
                    fontWeight: FontWeight.w700,
                    color: neutral.ink,
                    letterSpacing: null,
                  ),
                ),
              ],
            ),
          ),
          ElevatedButton(
            key: Key('paywall_subscribe_${package.packageType.name}'),
            style: ElevatedButton.styleFrom(
              backgroundColor: recommended ? tokens.accent : neutral.surface2,
              foregroundColor: recommended ? Colors.white : neutral.ink,
              shape: const StadiumBorder(),
              padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
            ),
            onPressed: () async {
              analytics.logEvent(
                name: 'tap_paywall_subscribe',
                parameters: {'packageType': package.packageType.name},
              );
              // 購入の await 中に close ボタンで先に閉じられると、遅延した pop が
              // ホームまで剥がして黒画面になるため、pop は自ルートに限定する (#372)。
              final navigator = Navigator.of(context);
              final paywallRoute = ModalRoute.of(context);
              try {
                final completed = await purchase.call(context.l10n, package);
                analytics.logEvent(
                  name: 'paywall_purchase_success',
                  parameters: {'packageType': package.packageType.name},
                );
                if (!context.mounted) {
                  return;
                }
                if (completed) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(context.l10n.paywallPurchaseCompleted),
                    ),
                  );
                  popRouteSafely(navigator: navigator, route: paywallRoute);
                }
              } catch (e, st) {
                analytics.logEvent(
                  name: 'paywall_purchase_success',
                  parameters: {'packageType': package.packageType.name},
                );
                if (!context.mounted) {
                  return;
                }
                showErrorSnackBar(context, e, st);
              }
            },
            child: Text(context.l10n.paywallPurchaseButton),
          ),
        ],
      ),
    );
  }
}
