import 'package:flutter/material.dart';

/// 画像をピンチズーム可能なダイアログで拡大表示する。
///
/// [imageBuilder] はダイアログ内の表示領域の [width] × [height] に収まる画像を返す。
/// 閉じるのはダイアログの外側のタップ・戻る操作（showDialog の既定）。
Future<void> showZoomableImageDialog({
  required BuildContext context,
  required Widget Function({required double width, required double height})
  imageBuilder,
}) {
  return showDialog<void>(
    context: context,
    builder:
        (dialogContext) => Dialog(
          insetPadding: const EdgeInsets.all(16),
          child: InteractiveViewer(
            // メモの小さい文字まで拡大できるよう、既定の 2.5 倍より広げる。
            scaleEnabled: false,
            child: imageBuilder(
              width: double.infinity,
              // 縦長の手書きメモ写真も全体が収まるよう画面高の6割を確保する。
              height: MediaQuery.sizeOf(dialogContext).height * 0.6,
            ),
          ),
        ),
  );
}
