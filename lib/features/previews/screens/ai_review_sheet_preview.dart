import 'dart:io';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:shoppinglist/features/shopping_list/components/ai_review_sheet.dart';
import 'package:shoppinglist/style/tokens.dart';

/// 手書きの買い物メモを模した縦長の画像を一時ファイルに書き出して返す。
/// 端末の写真を選ばずに、写真と候補を見比べる表示を確かめるために使う。
/// 同じ [index] では同じファイルを上書きする。
Future<File> _writeMemoPhoto({
  required int index,
  required List<String> names,
}) async {
  // スマートフォンの写真と同じ縦横比 3:4 の縦向き。
  const size = Size(900, 1200);
  final recorder = ui.PictureRecorder();
  final canvas = Canvas(recorder)
    ..drawRect(Offset.zero & size, Paint()..color = const Color(0xFFFFF8E1));
  (TextPainter(
    textDirection: TextDirection.ltr,
    text: TextSpan(
      text: ['メモ ${index + 1}', ...names].join('\n'),
      style: const TextStyle(color: Colors.black87, fontSize: 100),
    ),
  )..layout()).paint(canvas, const Offset(80, 80));
  final image = await recorder.endRecording().toImage(
    size.width.toInt(),
    size.height.toInt(),
  );
  final byteData = await image.toByteData(format: ui.ImageByteFormat.png);
  image.dispose();
  return File(
    '${Directory.systemTemp.path}/ai_review_preview_$index.png',
  ).writeAsBytes(byteData!.buffer.asUint8List());
}

/// preview 用に AI review sheet を即時表示する pseudo page。
/// `design_handoff_shoppinglist/preview/widgets-and-micro.jsx#MicroAIProgress` の
/// 確定までを画面でキャプチャする目的。
class AIReviewSheetPreview extends StatefulWidget {
  /// シートに渡す写真の枚数。0 なら URL からの抽出と同じく写真を出さない。
  final int photoCount;

  const AIReviewSheetPreview({super.key, required this.photoCount});

  @override
  State<AIReviewSheetPreview> createState() => _AIReviewSheetPreviewState();
}

class _AIReviewSheetPreviewState extends State<AIReviewSheetPreview> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      const names = ['牛乳', 'パン', '卵', 'にんじん', '玉ねぎ'];
      final sourcePhotos = [
        for (var index = 0; index < widget.photoCount; index++)
          await _writeMemoPhoto(index: index, names: names),
      ];
      if (!mounted) {
        return;
      }
      await showAIReviewSheet(
        context: context,
        rawNames: names,
        sourcePhotos: sourcePhotos,
        source: 'preview',
      );
    });
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: context.appTheme.neutral.paper,
      appBar: AppBar(title: const Text('AI Review Sheet (Preview)')),
    );
  }
}
