// GENERATED CODE - DO NOT MODIFY BY HAND

part of 'pending_widget_toggles.dart';

// **************************************************************************
// RiverpodGenerator
// **************************************************************************

// GENERATED CODE - DO NOT MODIFY BY HAND
// ignore_for_file: type=lint, type=warning
/// [ApplyPendingWidgetToggles] を返す。

@ProviderFor(applyPendingWidgetToggles)
final applyPendingWidgetTogglesProvider = ApplyPendingWidgetTogglesProvider._();

/// [ApplyPendingWidgetToggles] を返す。

final class ApplyPendingWidgetTogglesProvider
    extends
        $FunctionalProvider<
          ApplyPendingWidgetToggles,
          ApplyPendingWidgetToggles,
          ApplyPendingWidgetToggles
        >
    with $Provider<ApplyPendingWidgetToggles> {
  /// [ApplyPendingWidgetToggles] を返す。
  ApplyPendingWidgetTogglesProvider._()
    : super(
        from: null,
        argument: null,
        retry: null,
        name: r'applyPendingWidgetTogglesProvider',
        isAutoDispose: true,
        dependencies: <ProviderOrFamily>[groupDatabaseProvider],
        $allTransitiveDependencies: <ProviderOrFamily>[
          ApplyPendingWidgetTogglesProvider.$allTransitiveDependencies0,
        ],
      );

  static final $allTransitiveDependencies0 = groupDatabaseProvider;

  @override
  String debugGetCreateSourceHash() => _$applyPendingWidgetTogglesHash();

  @$internal
  @override
  $ProviderElement<ApplyPendingWidgetToggles> $createElement(
    $ProviderPointer pointer,
  ) => $ProviderElement(pointer);

  @override
  ApplyPendingWidgetToggles create(Ref ref) {
    return applyPendingWidgetToggles(ref);
  }

  /// {@macro riverpod.override_with_value}
  Override overrideWithValue(ApplyPendingWidgetToggles value) {
    return $ProviderOverride(
      origin: this,
      providerOverride: $SyncValueProvider<ApplyPendingWidgetToggles>(value),
    );
  }
}

String _$applyPendingWidgetTogglesHash() =>
    r'27b754ae1b37ce73b419646190fa6453eba3b0d4';
