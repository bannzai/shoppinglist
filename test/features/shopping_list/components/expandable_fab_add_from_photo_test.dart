import 'dart:io';
import 'dart:ui' as ui;

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_core_platform_interface/test.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hooks_riverpod/hooks_riverpod.dart';
import 'package:purchases_flutter/purchases_flutter.dart';
import 'package:riverpod_annotation/experimental/scope.dart';
import 'package:shoppinglist/entity/ai_usage.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/features/shopping_list/components/expandable_fab.dart';
import 'package:shoppinglist/provider/ai_processing.dart';
import 'package:shoppinglist/provider/ai_usage.dart';
import 'package:shoppinglist/provider/current_user_id.dart';
import 'package:shoppinglist/provider/shopping_list_item.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import 'package:shoppinglist/utils/logger/error.dart';
import 'package:shoppinglist/utils/purchase/purchase.dart';
import '../../../helpers/localized_test_app.dart';
import '../../../helpers/pump_until_found.dart';

/// 端末のフォトライブラリの代わりに応答する image_picker のチャンネル。
const _imagePickerChannel = MethodChannel('plugins.flutter.io/image_picker');

/// サーバーの代わりに応答する cloud_functions の呼び出しのチャンネル。
const _functionsChannel = BasicMessageChannel<Object?>(
  'dev.flutter.pigeon.cloud_functions_platform_interface.CloudFunctionsHostApi.call',
  StandardMessageCodec(),
);

/// Crashlytics に送る代わりに、記録しようとしたエラーを溜める。
class _FakeErrorLogger extends ErrorLogger {
  /// [recordError] に渡されたエラー。渡された順に並ぶ。
  final errors = <Object?>[];

  @override
  void recordError(dynamic exception, StackTrace? stack) =>
      errors.add(exception);
}

@Dependencies([addShoppingListItem])
void main() {
  late Directory directory;
  late List<File> photos;

  setUpAll(() async {
    setupFirebaseCoreMocks();
    await Firebase.initializeApp();

    final recorder = ui.PictureRecorder();
    Canvas(recorder).drawColor(Colors.white, BlendMode.src);
    final bytes = await (await recorder.endRecording().toImage(
      10,
      10,
    )).toByteData(format: ui.ImageByteFormat.png);
    directory = Directory.systemTemp.createTempSync('add_from_photo_test');
    photos = [
      for (var i = 0; i < 2; i++)
        File('${directory.path}/$i.png')
          ..writeAsBytesSync(bytes!.buffer.asUint8List()),
    ];
  });

  tearDownAll(() => directory.deleteSync(recursive: true));

  /// 画面に出している AI 処理の種別。処理中でなければ null。
  AIProcessingType? processingType(WidgetTester tester) =>
      ProviderScope.containerOf(
        tester.element(find.byType(FloatingActionButton)),
      ).read(aIProcessingProvider);

  /// フォトライブラリで [photos] を選び、[finder] に合う Widget が出るまで進める。
  /// 写真ごとの Functions の応答を [responses] の順に返し、受け取った引数と、
  /// その時点の AI 処理中の状態を返す。
  @Dependencies([addShoppingListItem])
  Future<List<({Map<Object?, Object?> parameters, AIProcessingType? type})>>
  addFromPhotos(
    WidgetTester tester, {
    required List<Map<String, Object?>> responses,
    required Finder finder,
  }) async {
    final requests =
        <({Map<Object?, Object?> parameters, AIProcessingType? type})>[];
    final messenger = tester.binding.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(
      _imagePickerChannel,
      (_) async => [for (final photo in photos) photo.path],
    );
    messenger.setMockDecodedMessageHandler<Object?>(_functionsChannel, (
      message,
    ) async {
      requests.add((
        parameters:
            ((message! as List<Object?>).single! as Map)['parameters']
                as Map<Object?, Object?>,
        type: processingType(tester),
      ));
      return [responses[requests.length - 1]];
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(_imagePickerChannel, null);
      messenger.setMockDecodedMessageHandler<Object?>(_functionsChannel, null);
    });

    await tester.pumpWidget(
      ProviderScope(
        overrides: [
          customerInfoProvider.overrideWith(
            (ref) => const Stream<CustomerInfo>.empty(),
          ),
          currentMonthAIUsageProvider.overrideWith(
            (ref) => const Stream<UserAIUsage?>.empty(),
          ),
          currentUserIDProvider.overrideWithValue('u'),
          addShoppingListItemProvider(groupID: 'g').overrideWith(
            (ref) => AddShoppingListItem(database: GroupDatabase(groupID: 'g')),
          ),
        ],
        child: localizedTestApp(
          theme: buildAppTheme(accent: AccentPreset.shu),
          home: const Scaffold(
            floatingActionButton: ExpandableFab(
              groupID: 'g',
              shoppingListID: 's',
              shoppingListItems: [],
              isKeyboardVisible: false,
            ),
          ),
        ),
      ),
    );
    await tester.longPress(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    await tester.tap(find.byIcon(Icons.photo_camera_outlined));
    await tester.pumpAndSettle();
    await tester.runAsync(() async {
      await tester.tap(find.byIcon(Icons.photo_album));
      await pumpUntilFound(tester, finder: finder);
    });
    await tester.pumpAndSettle();
    return requests;
  }

  testWidgets('選んだ写真を順に読み取り、写真と候補を確認シートに出す（Issue #885）', (tester) async {
    final requests = await addFromPhotos(
      tester,
      responses: const [
        {
          'result': 'OK',
          'data': {
            'shoppingListItems': ['りんご', 'バナナ'],
          },
        },
        {
          'result': 'OK',
          'data': {
            'shoppingListItems': ['牛乳'],
          },
        },
      ],
      finder: find.byType(BottomSheet),
    );

    expect(requests, hasLength(2));
    for (final request in requests) {
      expect(request.type, AIProcessingType.image);
      expect(request.parameters['mimeType'], 'image/png');
      expect(request.parameters['base64Image'], isNotEmpty);
      expect(request.parameters['groupID'], 'g');
      expect(request.parameters['shoppingListID'], 's');
    }
    expect(processingType(tester), isNull);
    expect(
      [
        for (final image in tester.widgetList<Image>(find.byType(Image)))
          ((image.image as ResizeImage).imageProvider as FileImage).file.path,
      ],
      [for (final photo in photos) photo.path],
    );
    expect(find.byType(CheckboxListTile), findsNWidgets(3));
  });

  testWidgets('最初の写真の読み取りに失敗すると、処理中の表示を終えて失敗を知らせる', (tester) async {
    final originalErrorLogger = errorLogger;
    addTearDown(() => errorLogger = originalErrorLogger);
    final fakeErrorLogger = _FakeErrorLogger();
    errorLogger = fakeErrorLogger;

    final requests = await addFromPhotos(
      tester,
      responses: const [
        {
          'result': 'NG',
          'error': {'message': 'limit'},
        },
      ],
      finder: find.byType(SnackBar),
    );

    expect(requests, hasLength(1));
    expect(processingType(tester), isNull);
    expect(find.text('limit'), findsOneWidget);
    expect(fakeErrorLogger.errors, hasLength(1));
    expect(find.byType(BottomSheet), findsNothing);
  });
}
