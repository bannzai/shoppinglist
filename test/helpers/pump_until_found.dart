import 'package:flutter_test/flutter_test.dart';

/// 実際のファイル入出力を待って、[finder] に合う Widget が現れるまでフレームを進める。
/// [WidgetTester.runAsync] の中で呼ぶ。現れないまま上限に達しても例外は投げないため、
/// 現れたかどうかは呼び出し元の expect で確かめる。
Future<void> pumpUntilFound(
  WidgetTester tester, {
  required Finder finder,
}) async {
  // 待つのは数枚の小さな写真の読み書きだけのため、flutter_test の既定の上限 (10 分) まで
  // 待たずに、短く打ち切って失敗を知らせる。
  final deadline = DateTime.now().add(const Duration(seconds: 10));
  while (finder.evaluate().isEmpty && DateTime.now().isBefore(deadline)) {
    // 1 フレーム分。実時間を進めて入出力の完了を受け取る。
    await Future<void>.delayed(const Duration(milliseconds: 16));
    await tester.pump(const Duration(milliseconds: 16));
  }
}
