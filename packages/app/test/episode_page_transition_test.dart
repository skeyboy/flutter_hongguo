import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/playback/episode_follow_swipe.dart';
import 'package:hongguo_core/hongguo_core.dart';

void main() {
  testWidgets('all five transitions build without throwing', (tester) async {
    for (final transition in EpisodePageTransition.values) {
      await tester.pumpWidget(
        _pager(
          settled: <int>[],
          transition: transition,
          harnessKey: ValueKey(transition),
        ),
      );
      await tester.pumpAndSettle();
      expect(find.byKey(const ValueKey('follow-page-view')), findsOneWidget);
      expect(find.text('第 1 集'), findsOneWidget);
    }
  });

  testWidgets('continuous leaves the child untouched at any position', (
    tester,
  ) async {
    final child = const SizedBox(key: ValueKey('transition-child'));
    for (final position in const [-2.0, -0.5, 0.0, 0.5, 2.0]) {
      expect(
        EpisodeFollowPager.applyTransition(
          EpisodePageTransition.continuous,
          position,
          child,
        ),
        same(child),
        reason: 'continuous 只是原生 PageView，不得包任何 transform',
      );
    }

    await tester.pumpWidget(_pager(settled: <int>[]));
    final finder = find.byKey(const ValueKey('follow-page-view'));
    final delegate =
        tester.widget<PageView>(finder).childrenDelegate
            as SliverChildBuilderDelegate;
    final built = delegate.builder(tester.element(finder), 0);
    expect(built, isA<ColoredBox>(), reason: 'continuous 不得包任何 wrapper');
  });

  testWidgets('non-continuous transitions respond to relative position', (
    tester,
  ) async {
    final child = const SizedBox(key: ValueKey('transition-child'));
    for (final transition in EpisodePageTransition.values) {
      if (transition == EpisodePageTransition.continuous) continue;
      final near = EpisodeFollowPager.applyTransition(transition, 0.1, child);
      final far = EpisodeFollowPager.applyTransition(transition, 0.9, child);
      expect(near, isNot(same(child)), reason: '$transition 应包一层视觉变换');
      expect(far, isNot(same(near)), reason: '$transition 应随 position 重建');
    }
  });

  testWidgets('transition does not alter the drag settle target', (
    tester,
  ) async {
    for (final transition in EpisodePageTransition.values) {
      final settled = <int>[];
      await tester.pumpWidget(
        _pager(
          settled: settled,
          transition: transition,
          harnessKey: ValueKey(transition),
        ),
      );
      await tester.pumpAndSettle();
      expect(
        tester
            .widget<PageView>(find.byKey(const ValueKey('follow-page-view')))
            .controller!
            .page,
        0.0,
        reason: 'before $transition',
      );

      await tester.drag(
        find.byKey(const ValueKey('follow-page-view')),
        const Offset(0, -160),
      );
      await tester.pumpAndSettle();

      expect(settled, [1], reason: '$transition 下仍按 80px 阈值翻到第 2 集');
      expect(
        tester
            .widget<PageView>(find.byKey(const ValueKey('follow-page-view')))
            .controller!
            .page,
        1.0,
      );
    }
  });

  testWidgets('toggling enabled keeps the page landed with a transition', (
    tester,
  ) async {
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
                transition: EpisodePageTransition.carousel,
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

  testWidgets('a mouse drag never pages when a transition is configured', (
    tester,
  ) async {
    final settled = <int>[];
    await tester.pumpWidget(
      _pager(settled: settled, transition: EpisodePageTransition.fade),
    );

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
}

Widget _pager({
  required List<int> settled,
  List<int>? blocked,
  bool enabled = true,
  int count = 3,
  EpisodePageTransition transition = EpisodePageTransition.continuous,
  Key? harnessKey,
}) => MaterialApp(
  home: Scaffold(
    body: _Harness(
      key: harnessKey,
      settled: settled,
      blocked: blocked ?? <int>[],
      enabled: enabled,
      count: count,
      transition: transition,
    ),
  ),
);

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    required this.settled,
    required this.blocked,
    required this.enabled,
    required this.count,
    required this.transition,
  });

  final List<int> settled;
  final List<int> blocked;
  final bool enabled;
  final int count;
  final EpisodePageTransition transition;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  // 同一测试里会反复 pump 同名 PageView；关掉 PageStorage 恢复避免串页。
  final controller = PageController(keepPage: false);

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
    transition: widget.transition,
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
