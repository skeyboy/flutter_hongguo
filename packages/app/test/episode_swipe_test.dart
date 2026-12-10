import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/playback/episode_swipe.dart';

const _hint = '上滑下一集 · 下滑上一集';
const _picture = ValueKey('episode-swipe-picture');

void main() {
  Widget area({
    bool Function()? blocked,
    ValueChanged<int>? onStep,
    ValueChanged<int>? onBlocked,
    String? hintText,
    VoidCallback? onHintSeen,
    bool reduceMotion = false,
    bool allowMouse = false,
    bool drivesGesture = true,
  }) => MaterialApp(
    home: Builder(
      builder: (context) => MediaQuery(
        data: MediaQuery.of(context).copyWith(disableAnimations: reduceMotion),
        child: Scaffold(
          body: EpisodeSwipeArea(
            blocked: blocked ?? () => false,
            onStep: onStep ?? (_) {},
            onBlocked: onBlocked,
            hintText: hintText,
            onHintSeen: onHintSeen,
            allowMouse: allowMouse,
            drivesGesture: drivesGesture,
            child: const ColoredBox(key: _picture, color: Colors.black),
          ),
        ),
      ),
    ),
  );

  testWidgets('drivesGesture: false leaves the drag to the caller', (
    tester,
  ) async {
    final steps = <int>[];
    final blocked = <int>[];
    await tester.pumpWidget(
      area(
        onStep: steps.add,
        onBlocked: blocked.add,
        hintText: _hint,
        drivesGesture: false,
      ),
    );
    await tester.drag(find.byKey(_picture), const Offset(0, -160));
    await tester.drag(find.byKey(_picture), const Offset(0, 160));
    expect(steps, isEmpty);
    expect(blocked, isEmpty);
    // 提示气泡仍归本组件：手势交出去的是翻页，不是提示。
    expect(find.text(_hint), findsOneWidget);
  });

  test('only fingers are allowed to switch episodes', () {
    expect(EpisodeSwipeArea.fromFinger(PointerDeviceKind.touch), isTrue);
    expect(EpisodeSwipeArea.fromFinger(PointerDeviceKind.stylus), isTrue);
    expect(EpisodeSwipeArea.fromFinger(PointerDeviceKind.mouse), isFalse);
    expect(EpisodeSwipeArea.fromFinger(PointerDeviceKind.trackpad), isFalse);
    expect(EpisodeSwipeArea.fromFinger(PointerDeviceKind.unknown), isFalse);
    expect(EpisodeSwipeArea.fromFinger(null), isFalse);
  });

  testWidgets('vertical touch drag switches, horizontal one does not', (
    tester,
  ) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add));
    final picture = find.byKey(_picture);
    await tester.drag(picture, const Offset(0, -120));
    expect(steps, [1]);
    await tester.drag(picture, const Offset(0, 120));
    expect(steps, [1, -1]);
    await tester.drag(picture, const Offset(-200, 0));
    expect(steps, [1, -1]);
  });

  /// flutter_test timestamps are absolute, so a synthetic fling has to carry
  /// its own clock forward — otherwise the velocity estimate is always zero.
  Future<void> flick(WidgetTester tester, double dy, {required int ms}) async {
    final finger = await tester.startGesture(const Offset(180, 300));
    final half = Duration(milliseconds: ms ~/ 2);
    final end = Duration(milliseconds: ms);
    await finger.moveBy(Offset(0, dy / 2), timeStamp: half);
    await finger.moveBy(Offset(0, dy / 2), timeStamp: end);
    await finger.up(timeStamp: end + const Duration(milliseconds: 8));
    await tester.pump();
  }

  testWidgets('a short flick switches on velocity alone', (tester) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add));
    // 40px stays under the 80px distance threshold, so only the fling speed of
    // 2500px/s can make this a switch.
    await flick(tester, -40, ms: 16);
    expect(steps, [1]);
  });

  testWidgets('a slow short drag crosses neither threshold', (tester) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add));
    await flick(tester, -40, ms: 400);
    expect(steps, isEmpty);
  });

  testWidgets('mouse drag over the picture is not a switch command', (
    tester,
  ) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add));
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: const Offset(180, 300));
    await mouse.down(const Offset(180, 300));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveTo(const Offset(180, 90));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
    expect(steps, isEmpty);
  });

  /// Mouse drags need an explicit button down/up sequence with the right kind.
  Future<void> dragWithMouse(
    WidgetTester tester, {
    required int button,
    required Offset delta,
  }) async {
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: button,
    );
    await mouse.addPointer(location: const Offset(180, 300));
    await mouse.down(const Offset(180, 300));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveTo(Offset(180, 300) + delta);
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();
  }

  testWidgets('desktop primary mouse drag switches when allowed', (
    tester,
  ) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add, allowMouse: true));
    await dragWithMouse(
      tester,
      button: kPrimaryMouseButton,
      delta: const Offset(0, -120),
    );
    expect(steps, [1]);
    await dragWithMouse(
      tester,
      button: kPrimaryMouseButton,
      delta: const Offset(0, 120),
    );
    expect(steps, [1, -1]);
  });

  testWidgets('secondary mouse drag and touch default stay untouched', (
    tester,
  ) async {
    final steps = <int>[];
    await tester.pumpWidget(area(onStep: steps.add, allowMouse: true));
    await dragWithMouse(
      tester,
      button: kSecondaryMouseButton,
      delta: const Offset(0, -120),
    );
    expect(steps, isEmpty);

    await tester.pumpWidget(area(onStep: steps.add));
    await dragWithMouse(
      tester,
      button: kPrimaryMouseButton,
      delta: const Offset(0, -120),
    );
    expect(steps, isEmpty);
  });

  testWidgets('a blocked state drops the swipe and reports the direction', (
    tester,
  ) async {
    final steps = <int>[];
    final dropped = <int>[];
    await tester.pumpWidget(
      area(blocked: () => true, onStep: steps.add, onBlocked: dropped.add),
    );
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    expect(steps, isEmpty);
    expect(dropped, [1]);
  });

  testWidgets('the hint waits for playback and reports being seen', (
    tester,
  ) async {
    var seen = 0;
    await tester.pumpWidget(area(hintText: null, onHintSeen: () => seen++));
    expect(find.text(_hint), findsNothing);
    await tester.pumpWidget(area(hintText: _hint, onHintSeen: () => seen++));
    expect(find.text(_hint), findsOneWidget);
    expect(seen, 0);
    await tester.pump(const Duration(seconds: 2));
    expect(find.text(_hint), findsOneWidget);
    await tester.pump(const Duration(seconds: 1));
    // Still mounted while it fades, so the hint does not blink out.
    expect(find.text(_hint), findsOneWidget);
    expect(seen, 0);
    await tester.pump(const Duration(milliseconds: 220));
    expect(find.text(_hint), findsNothing);
    expect(seen, 1);
  });

  testWidgets('a hint taken away mid-flight is spent and never replays', (
    tester,
  ) async {
    var seen = 0;
    await tester.pumpWidget(area(hintText: _hint, onHintSeen: () => seen++));
    await tester.pump(const Duration(seconds: 1));
    await tester.pumpWidget(area(hintText: null, onHintSeen: () => seen++));
    expect(find.text(_hint), findsNothing);
    expect(seen, 1);
    // The picture becomes swipeable again; a second pop-up would look broken.
    await tester.pumpWidget(area(hintText: _hint, onHintSeen: () => seen++));
    await tester.pump();
    expect(find.text(_hint), findsNothing);
    expect(seen, 1);
  });

  testWidgets('the first swipe consumes the hint immediately', (tester) async {
    var seen = 0;
    final steps = <int>[];
    await tester.pumpWidget(
      area(onStep: steps.add, hintText: _hint, onHintSeen: () => seen++),
    );
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    expect(steps, [1]);
    expect(seen, 1);
    await tester.pumpAndSettle();
    expect(find.text(_hint), findsNothing);
  });

  testWidgets('reduce motion removes the hint without a fade', (tester) async {
    var seen = 0;
    await tester.pumpWidget(
      area(hintText: _hint, onHintSeen: () => seen++, reduceMotion: true),
    );
    await tester.pump(const Duration(seconds: 3));
    expect(find.text(_hint), findsNothing);
    expect(seen, 1);
  });

  testWidgets('the hint stays readable while the chrome is hidden', (
    tester,
  ) async {
    final semantics = tester.ensureSemantics();
    await tester.pumpWidget(area(hintText: _hint));
    expect(find.bySemanticsLabel(_hint), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('a swipe that never crosses the threshold keeps the hint', (
    tester,
  ) async {
    var seen = 0;
    await tester.pumpWidget(area(hintText: _hint, onHintSeen: () => seen++));
    await flick(tester, -40, ms: 400);
    expect(find.text(_hint), findsOneWidget);
    expect(seen, 0);
  });

  // ---- PageView-driven episode switching (player-pageview contract) ----
  //
  // The host page wires EpisodeSwipeArea.onStep to a PageController instead of
  // calling _play directly. This harness mirrors that public wiring so the
  // threshold/fling/edge/animation rules can be tested without a real player.

  const pageViewKey = ValueKey('test-player-pageview');
  const surfaceKey = ValueKey('test-single-video-surface');

  Future<_PagedSwipeState> pumpPaged(
    WidgetTester tester, {
    int count = 3,
    int initial = 0,
    bool blocked = false,
    ValueChanged<int>? onPlay,
    ValueChanged<String>? onNotice,
  }) async {
    final key = GlobalKey<_PagedSwipeState>();
    await tester.pumpWidget(
      _PagedSwipe(
        key: key,
        count: count,
        initial: initial,
        blocked: blocked,
        onPlay: onPlay,
        onNotice: onNotice,
      ),
    );
    await tester.pumpAndSettle();
    return key.currentState!;
  }

  testWidgets('vertical PageView has full viewport and one video surface', (
    tester,
  ) async {
    final state = await pumpPaged(tester, count: 3);
    final pageView = tester.widget<PageView>(find.byKey(pageViewKey));
    expect(pageView.scrollDirection, Axis.vertical);
    expect(pageView.controller?.viewportFraction, 1.0);
    expect(pageView.childrenDelegate.estimatedChildCount, 3);
    expect(pageView.physics, isA<NeverScrollableScrollPhysics>());
    expect(find.byKey(surfaceKey), findsOneWidget);
    expect(state.position, 0);
  });

  testWidgets('a full drag animates to the adjacent episode and plays once', (
    tester,
  ) async {
    final played = <int>[];
    final state = await pumpPaged(tester, count: 3, onPlay: played.add);
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 1);
    expect(state.controller.page, 1.0);
    expect(played, [1]);
  });

  testWidgets('sub-threshold gestures leave the current page alone', (
    tester,
  ) async {
    final played = <int>[];
    final state = await pumpPaged(tester, count: 3, onPlay: played.add);
    await tester.drag(find.byKey(_picture), const Offset(0, -40));
    await tester.pumpAndSettle();
    expect(state.position, 0);
    expect(played, isEmpty);
    await flick(tester, -40, ms: 400);
    await tester.pumpAndSettle();
    expect(state.position, 0);
    expect(played, isEmpty);
  });

  testWidgets('velocity alone can drive the PageView', (tester) async {
    final played = <int>[];
    final state = await pumpPaged(tester, count: 3, onPlay: played.add);
    await flick(tester, -40, ms: 16);
    await tester.pumpAndSettle();
    expect(state.position, 1);
    expect(played, [1]);
  });

  testWidgets('blocked gate drops the step before the PageView moves', (
    tester,
  ) async {
    final played = <int>[];
    final state = await pumpPaged(
      tester,
      count: 3,
      blocked: true,
      onPlay: played.add,
    );
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 0);
    expect(state.controller.page, 0.0);
    expect(played, isEmpty);
  });

  testWidgets('swipes during a page animation are not queued', (tester) async {
    final played = <int>[];
    final state = await pumpPaged(tester, count: 4, onPlay: played.add);
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 40));
    expect(state.animating, isTrue, reason: 'first step must be animating');
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 1);
    expect(played, [1]);
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 2);
    expect(played, [1, 2]);
  });

  testWidgets('first and last episode show a notice without paging', (
    tester,
  ) async {
    final notices = <String>[];
    final played = <int>[];
    final state = await pumpPaged(
      tester,
      count: 3,
      onPlay: played.add,
      onNotice: notices.add,
    );
    await tester.drag(find.byKey(_picture), const Offset(0, 120));
    await tester.pumpAndSettle();
    expect(notices, ['已经是第一集']);
    expect(state.position, 0);
    expect(state.controller.page, 0.0);
    state.selectForTest(2);
    await tester.pump();
    expect(state.position, 2);
    await tester.drag(find.byKey(_picture), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(notices, ['已经是第一集', '已经是最后一集']);
    expect(state.position, 2);
    expect(state.controller.page, 2.0);
    expect(played, [2]);
  });

  testWidgets('episode selection jumps the PageView without animating', (
    tester,
  ) async {
    final played = <int>[];
    final state = await pumpPaged(tester, count: 3, onPlay: played.add);
    await tester.tap(find.byKey(const ValueKey('test-select-third')));
    await tester.pump();
    expect(state.position, 2);
    expect(state.controller.page, 2.0);
    expect(state.animating, isFalse);
    expect(played, [2]);
  });
}

class _PagedSwipe extends StatefulWidget {
  const _PagedSwipe({
    super.key,
    required this.count,
    required this.initial,
    required this.blocked,
    this.onPlay,
    this.onNotice,
  });

  final int count, initial;
  final bool blocked;
  final ValueChanged<int>? onPlay;
  final ValueChanged<String>? onNotice;

  @override
  State<_PagedSwipe> createState() => _PagedSwipeState();
}

class _PagedSwipeState extends State<_PagedSwipe> {
  late final PageController controller = PageController(
    initialPage: widget.initial,
  );
  int _position = 0;
  bool _animating = false;

  int get position => _position;
  bool get animating => _animating;

  void selectForTest(int index) => _selectEpisode(index);

  @override
  void initState() {
    super.initState();
    _position = widget.initial;
  }

  @override
  void dispose() {
    controller.dispose();
    super.dispose();
  }

  void _stepByPage(int offset) {
    if (widget.blocked || _animating) return;
    final target = _position + offset;
    if (target < 0 || target >= widget.count) {
      widget.onNotice?.call(offset > 0 ? '已经是最后一集' : '已经是第一集');
      return;
    }
    _animating = true;
    unawaited(
      controller
          .animateToPage(
            target,
            duration: const Duration(milliseconds: 220),
            curve: Curves.easeOutCubic,
          )
          .whenComplete(() {
            if (mounted) setState(() => _animating = false);
          }),
    );
  }

  void _onPageChanged(int index) {
    setState(() => _position = index);
    widget.onPlay?.call(index);
  }

  void _selectEpisode(int index) => controller.jumpToPage(index);

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: EpisodeSwipeArea(
        blocked: () => widget.blocked,
        onStep: _stepByPage,
        child: Stack(
          key: _picture,
          children: [
            Positioned.fill(
              child: PageView.builder(
                key: const ValueKey('test-player-pageview'),
                controller: controller,
                scrollDirection: Axis.vertical,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: widget.count,
                onPageChanged: _onPageChanged,
                itemBuilder: (_, i) => Center(
                  key: ValueKey('test-episode-overlay-$i'),
                  child: Text('第 ${i + 1} 集覆盖层'),
                ),
              ),
            ),
            const Positioned.fill(
              child: ColoredBox(
                key: ValueKey('test-single-video-surface'),
                color: Colors.transparent,
              ),
            ),
            Positioned(
              bottom: 24,
              child: ElevatedButton(
                key: const ValueKey('test-select-third'),
                onPressed: () => _selectEpisode(2),
                child: const Text('选第三集'),
              ),
            ),
            if (widget.onNotice != null)
              const SizedBox.shrink(key: ValueKey('test-notice-slot')),
          ],
        ),
      ),
    ),
  );
}
