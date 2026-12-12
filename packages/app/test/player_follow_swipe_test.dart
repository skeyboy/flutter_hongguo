import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/features/player_page.dart';
import 'package:hongguo_app/playback/episode_follow_swipe.dart';

/// 移动端切集是「跟手」的：手指按住时页面随位移移动，松手按距离或速度落定到
/// 上一集 / 下一集，拖动过程中能看到相邻集页面滑入，而不是只有阈值触发的一次
/// 跳转。这条契约由 [EpisodeFollowPager] 承担（播放页只是接线）。
void main() {
  testWidgets('a vertical drag follows the finger and shows the next page', (
    tester,
  ) async {
    final settled = <int>[];
    await tester.pumpWidget(_pager(settled: settled));

    final firstTop = tester.getTopLeft(find.text('第 1 集')).dy;
    expect(find.text('第 2 集'), findsNothing);

    final gesture = await tester.startGesture(const Offset(200, 400));
    // 第一次移动只负责越过拖拽判定阈值，第二次才是跟着手指走的位移。
    await gesture.moveBy(
      const Offset(0, -20),
      timeStamp: const Duration(milliseconds: 80),
    );
    await tester.pump();
    await gesture.moveBy(
      const Offset(0, -60),
      timeStamp: const Duration(milliseconds: 150),
    );
    await tester.pump();

    // 未松手：两页同时在屏上，当前页已跟着手指上移。这正是「能看到页面之间
    // 上下切换」的证据，而不是阈值到了才整页跳。
    expect(find.text('第 2 集'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('第 1 集')).dy,
      lessThan(firstTop),
      reason: '当前集页面应跟随手指上移，而不是原地等待阈值',
    );

    await gesture.moveBy(
      const Offset(0, -60),
      timeStamp: const Duration(milliseconds: 600),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 620));
    await tester.pumpAndSettle();

    expect(settled, [1], reason: '落定后只提交一次目标集');
    // 第 2 集占住整屏；上一集已整页滑出视口。
    expect(tester.getTopLeft(find.text('第 2 集')).dy, closeTo(firstTop, 1));
    expect(find.text('第 1 集'), findsNothing);
  });

  testWidgets('a drag below the 80px threshold springs back', (tester) async {
    final settled = <int>[];
    await tester.pumpWidget(_pager(settled: settled));
    final before = tester.getTopLeft(find.text('第 1 集')).dy;

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, -20),
      timeStamp: const Duration(milliseconds: 200),
    );
    await gesture.moveBy(
      const Offset(0, -20),
      timeStamp: const Duration(milliseconds: 400),
    );
    await tester.pump();
    await gesture.up(timeStamp: const Duration(milliseconds: 420));
    await tester.pumpAndSettle();

    // 回到第 1 集原位，不是停在一个「半页」位置。
    expect(find.text('第 2 集'), findsNothing);
    expect(tester.getTopLeft(find.text('第 1 集')).dy, closeTo(before, 1));
    expect(settled, [0], reason: '回弹也算一次落定，目标还是当前集');
  });

  testWidgets('a fast flick switches episode even under the distance', (
    tester,
  ) async {
    final settled = <int>[];
    await tester.pumpWidget(_pager(settled: settled));

    final gesture = await tester.startGesture(const Offset(200, 400));
    for (var i = 1; i <= 4; i++) {
      await gesture.moveBy(
        const Offset(0, -10),
        timeStamp: Duration(milliseconds: 20 * i),
      );
    }
    await gesture.up(timeStamp: const Duration(milliseconds: 100));
    await tester.pumpAndSettle();

    expect(settled, [1], reason: '一次轻扫就翻页，不必滑够 80px');
  });

  testWidgets('pulling past the first episode reports a boundary', (
    tester,
  ) async {
    final settled = <int>[];
    final blocked = <int>[];
    await tester.pumpWidget(_pager(settled: settled, blocked: blocked));

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, 150),
      timeStamp: const Duration(milliseconds: 200),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 400));
    await tester.pumpAndSettle();

    expect(blocked, [-1], reason: '首集再往上拉要给出「已经是第一集」的方向');
    expect(settled, [0]);
    expect(find.text('第 1 集'), findsOneWidget);
  });

  testWidgets('a mouse drag never pages', (tester) async {
    final settled = <int>[];
    await tester.pumpWidget(_pager(settled: settled));

    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await mouse.addPointer(location: const Offset(200, 400));
    await mouse.down(const Offset(200, 400));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveTo(const Offset(200, 100));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();

    expect(settled, isEmpty, reason: '鼠标拖动不属于切集手势');
    expect(find.text('第 2 集'), findsNothing);
  });

  testWidgets('a disabled pager ignores drags entirely', (tester) async {
    final settled = <int>[];
    await tester.pumpWidget(_pager(settled: settled, enabled: false));

    await tester.drag(
      find.byKey(const ValueKey('follow-page-view')),
      const Offset(0, -200),
    );
    await tester.pumpAndSettle();

    expect(settled, isEmpty);
    expect(find.text('第 1 集'), findsOneWidget);
  });

  testWidgets('preparing does not disable the mobile follow pager', (
    tester,
  ) async {
    // preparing=true is the state right after entering the player and after
    // every episode switch; the page must still be able to follow the finger.
    final blocked = isEpisodeFollowSwipeBlocked(
      preparing: true,
      hasError: false,
      sheetOpen: false,
      menuOpen: false,
      recommendationOpen: false,
      castActive: false,
      floating: false,
      pip: false,
    );
    await tester.pumpWidget(_pager(settled: <int>[], enabled: !blocked));
    expect(
      tester
          .widget<EpisodeFollowPager>(find.byType(EpisodeFollowPager))
          .enabled,
      isTrue,
    );

    // Real blockers still win, even when the video is no longer preparing.
    final castBlocked = isEpisodeFollowSwipeBlocked(
      preparing: false,
      hasError: false,
      sheetOpen: false,
      menuOpen: false,
      recommendationOpen: false,
      castActive: true,
      floating: false,
      pip: false,
    );
    expect(castBlocked, isTrue);
  });

  testWidgets('toggling enabled keeps the page the finger landed on', (
    tester,
  ) async {
    // 播放准备完成 / 面板打开会翻转 enabled。若手势层的开关改变子树形状，
    // 内层 PageView 会被重建、控制器回到 initialPage，刚落定的翻页被打回第 1 集。
    final settled = <int>[];
    var enabled = true;
    StateSetter? rebuild;
    await tester.pumpWidget(
      MaterialApp(
        home: StatefulBuilder(
          builder: (context, setState) {
            rebuild = setState;
            return Scaffold(
              body: _Harness(
                settled: settled,
                blocked: <int>[],
                enabled: enabled,
                count: 3,
              ),
            );
          },
        ),
      ),
    );

    final gesture = await tester.startGesture(const Offset(200, 400));
    await gesture.moveBy(
      const Offset(0, -20),
      timeStamp: const Duration(milliseconds: 80),
    );
    await gesture.moveBy(
      const Offset(0, -140),
      timeStamp: const Duration(milliseconds: 200),
    );
    await gesture.up(timeStamp: const Duration(milliseconds: 220));
    await tester.pumpAndSettle();
    expect(settled, [1], reason: '先翻到第 2 集');

    // 模拟准备态反复开合：每次都要保住已落定的页。
    for (final next in [false, true, false, true]) {
      rebuild!(() => enabled = next);
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PageView>(find.byKey(const ValueKey('follow-page-view')))
            .controller!
            .page,
        1.0,
        reason: 'enabled=$next 时不得重建 PageView 把页面打回第 1 集',
      );
    }
  });
}

Widget _pager({
  required List<int> settled,
  List<int>? blocked,
  bool enabled = true,
  int count = 3,
}) => MaterialApp(
  home: Scaffold(
    body: _Harness(
      settled: settled,
      blocked: blocked ?? <int>[],
      enabled: enabled,
      count: count,
    ),
  ),
);

class _Harness extends StatefulWidget {
  const _Harness({
    required this.settled,
    required this.blocked,
    required this.enabled,
    required this.count,
  });

  final List<int> settled;
  final List<int> blocked;
  final bool enabled;
  final int count;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  final controller = PageController();

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => EpisodeFollowPager(
    controller: controller,
    itemCount: widget.count,
    enabled: widget.enabled,
    pageViewKey: const ValueKey('follow-page-view'),
    onSettled: widget.settled.add,
    onBlocked: widget.blocked.add,
    itemBuilder: (_, index) => ColoredBox(
      color: Colors.black,
      child: Center(
        child: Text(
          '第 ${index + 1} 集',
          style: const TextStyle(color: Colors.white),
        ),
      ),
    ),
  );
}
