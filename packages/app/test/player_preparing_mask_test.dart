// 播放页准备态优化（优化 2）：已有未完成续播进度时不再显示「正在准备」转圈，
// 而是封面 + 「从 XX:XX 继续播放」；真正没进度时才显示下载进度条。
//
// PlayerPage 自身实例化 media_kit 原生资源，widget 测试里打不开，所以这里
// 对抽出来的 PlayerPreparingMask 做真实 widget 测试，钉住两个分支的渲染。

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/features/player_preparing_mask.dart';
import 'package:hongguo_app/platform/runtime_contract.dart';

const _drama = Drama(id: 'd1', title: '剧一', episodeCount: 2);

Widget _mask({
  bool hasResume = false,
  Duration offset = Duration.zero,
  PreparationProgress? progress,
}) => MaterialApp(
  home: Scaffold(
    body: Center(
      child: SizedBox(
        width: 400,
        height: 700,
        child: PlayerPreparingMask(
          drama: _drama,
          hasResume: hasResume,
          resumeOffset: offset,
          progress: progress,
        ),
      ),
    ),
  ),
);

void main() {
  testWidgets('已有续播进度时显示封面与续播提示，不显示转圈', (tester) async {
    await tester.pumpWidget(
      _mask(hasResume: true, offset: const Duration(seconds: 95)),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('player-resume-mask')), findsOneWidget);
    expect(find.byKey(const ValueKey('player-resume-hint')), findsOneWidget);
    expect(find.text('从 01:35 继续播放'), findsOneWidget);
    // 关键：转圈、进度百分比、原始「正在准备」文案都不再出现。
    expect(find.byType(LinearProgressIndicator), findsNothing);
    expect(find.text('正在准备'), findsNothing);
  });

  testWidgets('续播位为 0 时仍按无进度处理，保留原准备进度条', (tester) async {
    await tester.pumpWidget(
      _mask(
        hasResume: true,
        offset: Duration.zero,
        progress: const PreparationProgress.bytes('正在下载 1', 0.4),
      ),
    );
    await tester.pump();

    expect(find.byKey(const ValueKey('player-resume-mask')), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('正在下载 1'), findsOneWidget);
    expect(find.text('40%'), findsOneWidget);
  });

  testWidgets('无续播进度时显示原准备进度条', (tester) async {
    await tester.pumpWidget(_mask());
    await tester.pump();

    expect(find.byKey(const ValueKey('player-resume-mask')), findsNothing);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);
    expect(find.text('正在准备'), findsOneWidget);
  });
}
