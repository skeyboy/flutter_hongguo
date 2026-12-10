import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/playback/episode_swipe.dart';

/// 移动端切集是「跟手」的：手指按住时页面随位移移动，松手按距离/速度吸附到
/// 上一集或下一集，拖动过程中能看到相邻集页面滑入，而不是只有阈值触发的一次
/// 跳转。
///
/// 这条契约由 `EpisodeSwipeArea(drivesGesture: false)` + 可滚动的 `PageView`
/// 共同承担，与 PlayerPage 里的接线一一对应：手势归 PageView，提示归气泡。
void main() {
  testWidgets('a vertical drag follows the finger and snaps to the next page', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _Follow()));

    final firstTop = tester.getTopLeft(find.text('第 1 集')).dy;
    expect(find.text('第 2 集'), findsNothing);

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, -80),
      timeStamp: const Duration(milliseconds: 150),
    );
    await tester.pump();

    // 拖动未松手时两页同时在屏上：这正是「能看到页面间上下切换」的证据。
    expect(find.text('第 2 集'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('第 1 集')).dy,
      lessThan(firstTop),
      reason: '当前集页面应跟随手指上移，而不是原地等待阈值',
    );

    await gesture.moveBy(
      const Offset(0, -200),
      timeStamp: const Duration(milliseconds: 300),
    );
    await gesture.moveBy(
      const Offset(0, -100),
      timeStamp: const Duration(milliseconds: 450),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 470));
    await tester.pumpAndSettle();

    expect(find.text('第 2 集'), findsOneWidget);
    expect(find.byKey(const ValueKey('follow-page-view')), findsOneWidget);
  });

  testWidgets('a drag that never reaches half a page springs back', (
    tester,
  ) async {
    await tester.pumpWidget(const MaterialApp(home: _Follow()));
    final before = tester.getTopLeft(find.text('第 1 集')).dy;

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, -30),
      timeStamp: const Duration(milliseconds: 200),
    );
    await gesture.moveBy(
      const Offset(0, -10),
      timeStamp: const Duration(milliseconds: 400),
    );
    await tester.pump();
    await gesture.up(timeStamp: const Duration(milliseconds: 420));
    await tester.pumpAndSettle();

    // 回到第 1 集的原位，不是停在一个「半页」位置。
    expect(find.text('第 1 集'), findsOneWidget);
    expect(tester.getTopLeft(find.text('第 1 集')).dy, closeTo(before, 1));
  });

  testWidgets('the first page has nothing above it to reach', (tester) async {
    await tester.pumpWidget(const MaterialApp(home: _Follow()));

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, 150),
      timeStamp: const Duration(milliseconds: 200),
    );
    await gesture.moveBy(
      const Offset(0, 150),
      timeStamp: const Duration(milliseconds: 400),
    );
    await tester.pump();
    await gesture.up(timeStamp: const Duration(milliseconds: 420));
    await tester.pumpAndSettle();

    expect(find.text('第 1 集'), findsOneWidget);
  });
}

class _Follow extends StatefulWidget {
  const _Follow();

  @override
  State<_Follow> createState() => _FollowState();
}

class _FollowState extends State<_Follow> {
  final PageController controller = PageController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: EpisodeSwipeArea(
      blocked: () => false,
      onStep: (_) {},
      drivesGesture: false,
      child: PageView.builder(
        key: const ValueKey('follow-page-view'),
        controller: controller,
        scrollDirection: Axis.vertical,
        physics: const PageScrollPhysics(parent: ClampingScrollPhysics()),
        itemCount: 3,
        itemBuilder: (_, index) => ColoredBox(
          color: Colors.black,
          child: Center(
            child: Text(
              '第 ${index + 1} 集',
              style: const TextStyle(color: Colors.white),
            ),
          ),
        ),
      ),
    ),
  );
}
