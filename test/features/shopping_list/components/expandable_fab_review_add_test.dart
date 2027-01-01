import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shoppinglist/entity/group_shopping_list_item.dart';
import 'package:shoppinglist/features/resolver/database.dart';
import 'package:shoppinglist/features/shopping_list/components/expandable_fab.dart';
import 'package:shoppinglist/provider/shopping_list_item.dart';
import 'package:shoppinglist/style/theme.dart';
import 'package:shoppinglist/style/tokens.dart';
import '../../../helpers/localized_test_app.dart';

/// Firestore へ書き込む代わりに追加されたアイテム名を記録する [AddShoppingListItem]。
/// reviewAndAddAICandidates が確定分を実際に追加したかを検証する。
class _RecordingAddShoppingListItem extends AddShoppingListItem {
  /// call されたアイテム名を呼び出し順に保持する。
  final List<String> addedMessages = [];

  _RecordingAddShoppingListItem()
    : super(database: GroupDatabase(groupID: 'test-group'));

  @override
  Future<GroupShoppingListItem> call({
    required String shoppingListID,
    required String userID,
    required String message,
    required int order,
    required String? description,
    required String? color,
  }) async {
    addedMessages.add(message);
    return GroupShoppingListItem(
      id: 'item-$order',
      groupID: 'test-group',
      shoppingListID: shoppingListID,
      userID: userID,
      message: message,
      order: order,
      description: description,
      color: color,
      checkedByUserID: null,
      imageURL: null,
      lastEditedByUserID: null,
    );
  }
}

void main() {
  // reviewAndAddAICandidates を起動するテスト用ホストを pump する。
  // [showLauncher] を false にすると起動ボタン(呼び出し元 widget)がツリーから外れ、
  // page.dart の isKeyboardVisible が FAB を隠す状況(#486)を再現できる。
  Future<void> pumpHost(
    WidgetTester tester, {
    required _RecordingAddShoppingListItem addShoppingListItem,
    required ValueNotifier<bool> showLauncher,
    List<File> sourcePhotos = const [], // 写真を使わないテストが大半のため空にする。
  }) async {
    await tester.pumpWidget(
      localizedTestApp(
        theme: buildAppTheme(accent: AccentPreset.shu),
        home: Scaffold(
          body: ValueListenableBuilder<bool>(
            valueListenable: showLauncher,
            builder: (context, visible, _) {
              if (!visible) {
                return const SizedBox.shrink();
              }
              return Center(
                child: Builder(
                  builder:
                      (launcherContext) => ElevatedButton(
                        onPressed:
                            () => reviewAndAddAICandidates(
                              context: launcherContext,
                              addShoppingListItem: addShoppingListItem,
                              shoppingListID: 'test-shopping-list',
                              userID: 'test-user',
                              shoppingListItems: const [],
                              candidateNames: const ['りんご', 'バナナ'],
                              sourcePhotos: sourcePhotos,
                              source: 'test',
                            ),
                        child: const Text('open'),
                      ),
                ),
              );
            },
          ),
        ),
      ),
    );
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  testWidgets('review sheet で確定すると選択中の候補が追加される', (tester) async {
    final addShoppingListItem = _RecordingAddShoppingListItem();
    final showLauncher = ValueNotifier(true);
    await pumpHost(
      tester,
      addShoppingListItem: addShoppingListItem,
      showLauncher: showLauncher,
    );

    expect(find.text('2 件追加'), findsOneWidget);
    await tester.tap(find.text('2 件追加'));
    await tester.pumpAndSettle();

    expect(addShoppingListItem.addedMessages, ['りんご', 'バナナ']);
  });

  testWidgets('sheet 表示中に呼び出し元 widget が unmount されても確定分が追加される(#486)', (
    tester,
  ) async {
    // 画像フローでは review sheet の候補名 TextField タップでキーボードが出ると
    // FAB がツリーから外れる。その後の確定でも追加が成功することを検証する。
    final addShoppingListItem = _RecordingAddShoppingListItem();
    final showLauncher = ValueNotifier(true);
    await pumpHost(
      tester,
      addShoppingListItem: addShoppingListItem,
      showLauncher: showLauncher,
    );

    // sheet 表示中に呼び出し元をツリーから外す(キーボード表示による FAB unmount 相当)。
    showLauncher.value = false;
    await tester.pumpAndSettle();
    expect(find.text('open'), findsNothing);
    expect(find.text('2 件追加'), findsOneWidget, reason: 'sheet は残っている');

    await tester.tap(find.text('2 件追加'));
    await tester.pumpAndSettle();

    expect(addShoppingListItem.addedMessages, ['りんご', 'バナナ']);
  });

  testWidgets('渡した写真が review sheet に表示される（Issue #885）', (tester) async {
    await pumpHost(
      tester,
      addShoppingListItem: _RecordingAddShoppingListItem(),
      showLauncher: ValueNotifier(true),
      sourcePhotos: [File('memo.png')],
    );

    expect(find.byType(Image), findsOneWidget);
  });

  group('reviewRecognizedPhotos（Issue #885）', () {
    /// 写真 0.png・1.png の [recognizePhotos] の結果を review sheet にかける。
    /// [failedPath] の写真だけ読み取りに失敗させ (null なら全部成功)、
    /// 成功した写真からは [itemNames] を返す。
    Future<void> pumpRecognizedPhotos(
      WidgetTester tester, {
      required String? failedPath,
      required List<String> itemNames,
    }) async {
      final result = await recognizePhotos(
        photos: [File('0.png'), File('1.png')],
        generateItems: (file) async {
          if (file.path == failedPath) {
            throw Exception('limit');
          }
          return itemNames;
        },
      );
      await tester.pumpWidget(
        localizedTestApp(
          theme: buildAppTheme(accent: AccentPreset.shu),
          home: Scaffold(
            body: Builder(
              builder:
                  (context) => ElevatedButton(
                    onPressed:
                        () => reviewRecognizedPhotos(
                          context: context,
                          result: result,
                          addShoppingListItem: _RecordingAddShoppingListItem(),
                          shoppingListID: 'test-shopping-list',
                          userID: 'test-user',
                          shoppingListItems: const [
                            GroupShoppingListItem(
                              id: 'existing',
                              groupID: 'test-group',
                              shoppingListID: 'test-shopping-list',
                              userID: 'test-user',
                              message: 'りんご',
                              order: 0,
                              description: null,
                              color: null,
                              checkedByUserID: null,
                              imageURL: null,
                              lastEditedByUserID: null,
                            ),
                          ],
                        ),
                    child: const Text('open'),
                  ),
            ),
          ),
        ),
      );
      await tester.tap(find.text('open'));
      await tester.pumpAndSettle();
    }

    testWidgets('途中で失敗すると、成功した写真と既存に無い候補だけを出し、失敗を知らせる', (tester) async {
      await pumpRecognizedPhotos(
        tester,
        failedPath: '1.png',
        itemNames: ['りんご', 'バナナ'],
      );

      expect(
        [
          for (final image in tester.widgetList<Image>(find.byType(Image)))
            ((image.image as ResizeImage).imageProvider as FileImage).file.path,
        ],
        ['0.png'],
      );
      expect(find.text('1 件追加'), findsOneWidget);
      expect(find.byType(SnackBar), findsOneWidget);
    });

    testWidgets('最初の写真で失敗すると、失敗だけを知らせて review sheet を開かない', (tester) async {
      await pumpRecognizedPhotos(
        tester,
        failedPath: '0.png',
        itemNames: ['りんご', 'バナナ'],
      );

      expect(find.byType(SnackBar), findsOneWidget);
      expect(find.byType(BottomSheet), findsNothing);
    });

    for (final (description, itemNames) in const [
      ('読み取れた候補が無い', <String>[]),
      ('候補がすべて既存アイテムと重なる', ['りんご']),
    ]) {
      testWidgets('$description時も、写真を review sheet に出す', (tester) async {
        await pumpRecognizedPhotos(
          tester,
          failedPath: null,
          itemNames: itemNames,
        );

        expect(
          find.descendant(
            of: find.byType(BottomSheet),
            matching: find.byType(Image),
          ),
          findsNWidgets(2),
        );
        expect(find.byType(CheckboxListTile), findsNothing);
        expect(find.byType(SnackBar), findsNothing);
      });
    }
  });

  group('recognizePhotos', () {
    final photos = [File('0.png'), File('1.png'), File('2.png')];

    test('すべて成功すると、全部の写真とアイテム名を写真の順に返す', () async {
      final result = await recognizePhotos(
        photos: photos,
        generateItems:
            (file) async => switch (file.path) {
              '0.png' => ['りんご', 'バナナ'],
              '1.png' => <String>[],
              _ => ['牛乳'],
            },
      );

      expect(result.itemNames, ['りんご', 'バナナ', '牛乳']);
      expect(result.recognizedPhotos, photos);
      expect(result.error, isNull);
    });

    test('途中で失敗すると残りを読み取らず、成功した写真だけを返す', () async {
      final requestedPaths = <String>[];
      final result = await recognizePhotos(
        photos: photos,
        generateItems: (file) async {
          requestedPaths.add(file.path);
          if (file.path == '1.png') {
            throw Exception('limit');
          }
          return ['りんご'];
        },
      );

      expect(requestedPaths, ['0.png', '1.png']);
      expect(result.itemNames, ['りんご']);
      expect(result.recognizedPhotos, [photos[0]]);
      expect(result.error, isException);
    });

    test('最後の写真で失敗すると、それまでの写真をすべて返す', () async {
      final result = await recognizePhotos(
        photos: photos,
        generateItems:
            (file) async =>
                file.path == '2.png' ? throw Exception('limit') : ['りんご'],
      );

      expect(result.itemNames, ['りんご', 'りんご']);
      expect(result.recognizedPhotos, photos.sublist(0, 2));
      expect(result.error, isException);
    });

    test('上限の5枚を超えた写真は読み取らない', () async {
      final result = await recognizePhotos(
        photos: [for (var i = 0; i < 6; i++) File('$i.png')],
        generateItems: (file) async => [file.path],
      );

      expect(result.itemNames, ['0.png', '1.png', '2.png', '3.png', '4.png']);
      expect(result.recognizedPhotos, hasLength(5));
    });

    test('写真が無い時は空の結果を返す', () async {
      final result = await recognizePhotos(
        photos: const [],
        generateItems: (_) async => ['りんご'],
      );

      expect(result.itemNames, isEmpty);
      expect(result.recognizedPhotos, isEmpty);
      expect(result.error, isNull);
    });
  });

  testWidgets('review sheet をキャンセルすると何も追加されない', (tester) async {
    final addShoppingListItem = _RecordingAddShoppingListItem();
    final showLauncher = ValueNotifier(true);
    await pumpHost(
      tester,
      addShoppingListItem: addShoppingListItem,
      showLauncher: showLauncher,
    );

    await tester.tap(find.text('キャンセル'));
    await tester.pumpAndSettle();

    expect(addShoppingListItem.addedMessages, isEmpty);
  });
}
