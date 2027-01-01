import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shoppinglist/features/shopping_list/components/ai_review_sheet.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import '../../../helpers/localized_test_app.dart';

void main() {
  // showAIReviewSheet を開くためのテスト用ホストを pump する。
  Future<void> pumpSheet(
    WidgetTester tester,
    List<String> rawNames, {
    List<File> sourcePhotos = const [], // 写真を使わないテストが大半のため空にする。
  }) async {
    await tester.pumpWidget(
      localizedTestApp(
        theme: buildAppTheme(accent: AccentPreset.shu),
        home: Scaffold(
          body: Builder(
            builder:
                (context) => Center(
                  child: ElevatedButton(
                    onPressed:
                        () => showAIReviewSheet(
                          context: context,
                          rawNames: rawNames,
                          sourcePhotos: sourcePhotos,
                          source: 'test',
                        ),
                    child: const Text('open'),
                  ),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('候補が空でもシートを開き「候補がありませんでした」を表示する', (tester) async {
    // 画像から何も読み取れなかった／すべて既存のケース。
    // 無言で終了せずシートを出すことで、ユーザーが結果を確認できる。
    await pumpSheet(tester, const []);

    expect(find.text('候補がありませんでした'), findsOneWidget);
    // 0 件のため追加ボタンは無効、キャンセルで閉じられる。
    expect(find.text('0 件追加'), findsOneWidget);
    expect(find.text('キャンセル'), findsOneWidget);
  });

  testWidgets('候補がある場合はチェックリストでデフォルト全選択表示する', (tester) async {
    await pumpSheet(tester, const ['りんご', 'バナナ']);

    expect(find.text('りんご'), findsOneWidget);
    expect(find.text('バナナ'), findsOneWidget);
    // 各候補は編集可能な TextField で表示する。
    expect(find.byType(CheckboxListTile), findsNWidgets(2));
    expect(find.byType(TextField), findsNWidgets(2));
    // デフォルト全選択のため "2 件追加"。
    expect(find.text('2 件追加'), findsOneWidget);
  });

  testWidgets('キーボード表示中はシート全体がキーボードの上に退避する', (tester) async {
    // Issue #487: 候補名の TextField 編集でキーボードが出ると、下部の候補行と
    // フッターのボタンがキーボードに隠れて操作できなかった。
    // キーボードは view の viewInsets (物理ピクセル) で疑似的に再現する。
    await pumpSheet(tester, const ['りんご', 'バナナ']);

    tester.view.viewInsets = const FakeViewPadding(bottom: 300);
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();

    final keyboardTop =
        (tester.view.physicalSize.height - 300) / tester.view.devicePixelRatio;
    expect(
      tester.getBottomLeft(find.text('2 件追加')).dy,
      lessThanOrEqualTo(keyboardTop),
      reason: 'フッターの追加ボタンがキーボードに隠れず操作できること',
    );
  });

  testWidgets('TextField で候補名を編集すると編集後の名前で確定する', (tester) async {
    // 戻り値を捕捉するため、showAIReviewSheet の結果を保持するホストを pump する。
    List<AIShoppingListCandidate>? result;
    await tester.pumpWidget(
      localizedTestApp(
        theme: buildAppTheme(accent: AccentPreset.shu),
        home: Scaffold(
          body: Builder(
            builder:
                (context) => Center(
                  child: ElevatedButton(
                    onPressed: () async {
                      result = await showAIReviewSheet(
                        context: context,
                        rawNames: const ['りんご'],
                        sourcePhotos: const [],
                        source: 'test',
                      );
                    },
                    child: const Text('open'),
                  ),
                ),
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();

    // 抽出名を別の表記に書き換える。
    await tester.enterText(find.byType(TextField), 'あおりんご');
    await tester.pumpAndSettle();

    await tester.tap(find.text('1 件追加'));
    await tester.pumpAndSettle();

    expect(result, isNotNull);
    expect(result!.length, 1);
    expect(result!.first.name, 'あおりんご');
    expect(result!.first.selected, isTrue);
  });

  group('候補の抽出に使った写真（Issue #885）', () {
    late Directory directory;
    late List<File> photos;

    setUp(() {
      directory = Directory.systemTemp.createTempSync('ai_review_sheet_test');
      photos = [
        for (var i = 0; i < 5; i++)
          File('${directory.path}/$i.png')..writeAsBytesSync(
            // 1x1 の PNG。
            base64Decode(
              'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNk+M9QDwADhgGAWjR9awAAAABJRU5ErkJggg==',
            ),
          ),
      ];
    });

    tearDown(() => directory.deleteSync(recursive: true));

    /// 表示中の写真のファイルのパスを、表示順に返す。
    List<String> shownPhotoPaths(WidgetTester tester) => [
      for (final image in tester.widgetList<Image>(
        find.byType(Image, skipOffstage: false),
      ))
        ((image.image as ResizeImage).imageProvider as FileImage).file.path,
    ];

    testWidgets('写真が無い時は写真の領域を出さない', (tester) async {
      await pumpSheet(tester, const ['りんご']);

      // 写真を横に並べるスクロール領域ごと出さず、候補の上に空きを作らない。
      expect(find.byType(SingleChildScrollView), findsNothing);
    });

    testWidgets('写真を候補の上に、候補と同時に表示する', (tester) async {
      await pumpSheet(tester, const [
        'りんご',
        'バナナ',
      ], sourcePhotos: photos.sublist(0, 1));

      expect(shownPhotoPaths(tester), [photos[0].path]);
      expect(find.byType(CheckboxListTile), findsNWidgets(2));
      expect(
        tester.getBottomLeft(find.byType(Image)).dy,
        lessThanOrEqualTo(
          tester.getTopLeft(find.byType(CheckboxListTile).first).dy,
        ),
      );
    });

    testWidgets('上限の5枚を選択した順に並べる', (tester) async {
      await pumpSheet(tester, const ['りんご'], sourcePhotos: photos);

      expect(shownPhotoPaths(tester), [for (final photo in photos) photo.path]);
    });

    testWidgets('候補が空でも写真を表示する', (tester) async {
      await pumpSheet(tester, const [], sourcePhotos: photos.sublist(0, 1));

      expect(find.byType(Image), findsOneWidget);
      expect(find.text('候補がありませんでした'), findsOneWidget);
    });

    testWidgets('写真のタップで、タップした写真をズーム可能に拡大し、閉じるとシートに戻る', (tester) async {
      await tester.runAsync(() async {
        await pumpSheet(tester, const [
          'りんご',
        ], sourcePhotos: photos.sublist(0, 2));
        // 写真の幅は読み込みが終わるまで 0 のため、タップの前に読み込む。
        for (final element in find.byType(Image).evaluate().toList()) {
          await precacheImage((element.widget as Image).image, element);
        }
      });
      await tester.pumpAndSettle();

      await tester.tap(find.byType(Image).at(1));
      await tester.pumpAndSettle();

      expect(
        ((tester
                            .widget<Image>(
                              find.descendant(
                                of: find.byType(InteractiveViewer),
                                matching: find.byType(Image),
                              ),
                            )
                            .image
                        as ResizeImage)
                    .imageProvider
                as FileImage)
            .file
            .path,
        photos[1].path,
      );

      final center = tester.getCenter(find.byType(InteractiveViewer));
      final leftFinger = await tester.startGesture(
        center - const Offset(20, 0),
      );
      final rightFinger = await tester.startGesture(
        center + const Offset(20, 0),
      );
      // 1 回目の移動でピンチと認識され、2 回目からの開き具合が倍率になる。
      for (final distance in const [40.0, 300.0]) {
        await leftFinger.moveTo(center - Offset(distance, 0));
        await rightFinger.moveTo(center + Offset(distance, 0));
        await tester.pump();
      }
      await leftFinger.up();
      await rightFinger.up();
      await tester.pumpAndSettle();

      expect(
        tester
            .widget<Transform>(
              find.descendant(
                of: find.byType(InteractiveViewer),
                matching: find.byType(Transform),
              ),
            )
            .transform
            .getMaxScaleOnAxis(),
        closeTo(5, 0.001),
      );

      await tester.tapAt(const Offset(5, 5));
      await tester.pumpAndSettle();

      expect(find.byType(InteractiveViewer), findsNothing);
      expect(find.byType(CheckboxListTile), findsOneWidget);
    });

    for (final (photoCount, heightRatio) in const [(0, 0.6), (1, 0.92)]) {
      testWidgets('写真が $photoCount 枚の時は画面の $heightRatio 倍の高さで開く', (
        tester,
      ) async {
        await pumpSheet(tester, const [
          'りんご',
        ], sourcePhotos: photos.sublist(0, photoCount));

        expect(
          tester.getSize(find.byType(BottomSheet)).height /
              tester.getSize(find.byType(MaterialApp)).height,
          closeTo(heightRatio, 0.01),
        );
      });
    }

    testWidgets('横長の写真も、1 枚の全体が左右の余白の内側に収まる', (tester) async {
      await tester.runAsync(() async {
        // 高さを写真の領域に合わせると画面の幅を超える縦横比。
        final recorder = ui.PictureRecorder();
        Canvas(recorder).drawColor(Colors.white, BlendMode.src);
        photos[0].writeAsBytesSync(
          (await (await recorder.endRecording().toImage(
            1000,
            100,
          )).toByteData(format: ui.ImageByteFormat.png))!.buffer.asUint8List(),
        );
        await pumpSheet(tester, const [
          'りんご',
        ], sourcePhotos: photos.sublist(0, 1));
        await precacheImage(
          tester.widget<Image>(find.byType(Image)).image,
          tester.element(find.byType(Image)),
        );
      });
      await tester.pumpAndSettle();

      expect(
        tester.getSize(find.byType(Image)).width,
        tester.getSize(find.byType(SingleChildScrollView)).width - 40,
      );
    });

    testWidgets('読み込めない写真は、シートと拡大表示の両方で代わりのアイコンを出す', (tester) async {
      await tester.runAsync(() async {
        await pumpSheet(
          tester,
          const ['りんご'],
          sourcePhotos: [File('${directory.path}/missing.png')],
        );
        await precacheImage(
          tester.widget<Image>(find.byType(Image)).image,
          tester.element(find.byType(Image)),
          onError: (_, _) {},
        );
      });
      await tester.pumpAndSettle();

      expect(find.byIcon(Icons.broken_image), findsOneWidget);
      expect(find.byType(CheckboxListTile), findsOneWidget);

      await tester.runAsync(() async {
        await tester.tap(find.byIcon(Icons.broken_image));
        // 拡大表示を組み立てて読み込みを始めてから、失敗が届くのを待つ。
        await tester.pump();
        await precacheImage(
          tester.widget<Image>(find.byType(Image).last).image,
          tester.element(find.byType(Image).last),
          onError: (_, _) {},
        );
      });
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byType(InteractiveViewer),
          matching: find.byIcon(Icons.broken_image),
        ),
        findsOneWidget,
      );
    });

    testWidgets('小さい端末でキーボードを出しても、写真と編集中の候補が両方見える', (tester) async {
      // iPhone SE (375 x 667) とそのキーボードの高さ相当。
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = const Size(375, 667);
      addTearDown(tester.view.reset);
      await pumpSheet(tester, const [
        'りんご',
        'バナナ',
        '牛乳',
      ], sourcePhotos: photos.sublist(0, 1));

      await tester.tap(find.byType(TextField).last);
      tester.view.viewInsets = const FakeViewPadding(bottom: 260);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(tester.getSize(find.byType(Image)).height, greaterThan(40));
      expect(
        tester.getBottomLeft(find.widgetWithText(TextField, '牛乳')).dy,
        lessThanOrEqualTo(tester.getTopLeft(find.text('3 件追加')).dy),
      );
    });
  });
}
