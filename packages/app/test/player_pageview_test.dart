import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/playback/episode_swipe.dart';

/// Black-box contract harness for the compact player's page-driven episode
/// switching. The real PlayerPage is deliberately kept out of this unit test:
/// it owns a native video surface and platform channels, while the contract
/// under test is the PageView/EpisodeSwipeArea wiring around it.
///
/// The harness mirrors the public shape of the page: one video layer, a
/// vertical PageView with one overlay per episode, a fake "runtime" that
/// records each play request, and no network/player dependencies.

const pageViewKey = ValueKey('player-episode-page-view');
const surfaceKey = ValueKey('single-video-surface');
const hintKey = ValueKey('episode-notice');

class _PlayLog {
  final vids = <String>[];
  int get calls => vids.length;
}

class _Harness extends StatefulWidget {
  const _Harness({
    super.key,
    required this.vids,
    this.initial = 0,
    this.blocked = false,
    this.log,
    this.allowMouse = false,
  });

  final List<String> vids;
  final int initial;
  final bool blocked;
  final _PlayLog? log;
  final bool allowMouse;

  @override
  State<_Harness> createState() => _HarnessState();
}

class _HarnessState extends State<_Harness> {
  late PageController controller = PageController(
    initialPage: widget.initial,
    viewportFraction: 1,
  );
  int _position = 0;
  bool _animating = false;
  int _token = 0;
  String? _notice;

  int get position => _position;
  bool get animating => _animating;
  PageController get page => controller;

  @override
  void initState() {
    super.initState();
    _position = widget.initial;
  }

  @override
  void didUpdateWidget(covariant _Harness oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!identical(oldWidget.vids, widget.vids) && widget.vids.isNotEmpty) {
      final oldVid =
          oldWidget.vids[_position.clamp(0, oldWidget.vids.length - 1).toInt()];
      var target = _position.clamp(0, widget.vids.length - 1).toInt();
      final found = widget.vids.indexOf(oldVid);
      if (found >= 0) target = found;
      setState(() => _position = target);
      _syncPageTo(target);
    }
  }

  @override
  void dispose() {
    _token++;
    controller.dispose();
    super.dispose();
  }

  void _syncPageTo(int index) {
    _token++;
    _animating = false;
    final target = index.clamp(0, widget.vids.length - 1).toInt();
    if (controller.hasClients &&
        (controller.page?.round() ?? target) != target) {
      controller.jumpToPage(target);
    }
  }

  void _play(int index) {
    // The host updates its position inside setState before the jump's
    // onPageChanged can arrive; mirror that ordering so a direct selection
    // cannot be replayed by its own page notification.
    _position = index;
    setState(() => _notice = null);
    widget.log?.vids.add(widget.vids[index]);
  }

  void _selectEpisode(int index) {
    // Claim the target before jumping: jumpToPage can notify synchronously,
    // and a re-entrant onPageChanged must not replay the same play request.
    _position = index;
    _syncPageTo(index);
    _play(index);
  }

  void _onPageChanged(int index) {
    if (_animating || index == _position) return;
    _selectEpisode(index);
  }

  Future<void> _stepByPage(int offset) async {
    if (_animating || widget.blocked) return;
    final target = _position + offset;
    if (target < 0 || target >= widget.vids.length) {
      setState(() => _notice = offset > 0 ? '已经是最后一集' : '已经是第一集');
      return;
    }
    _animating = true;
    final token = ++_token;
    await controller.animateToPage(
      target,
      duration: const Duration(milliseconds: 220),
      curve: Curves.easeOutCubic,
    );
    if (token != _token || !mounted) return;
    _animating = false;
    _onPageChanged(target);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    home: Scaffold(
      body: EpisodeSwipeArea(
        blocked: () => widget.blocked,
        allowMouse: widget.allowMouse,
        onStep: _stepByPage,
        child: Stack(
          children: [
            Positioned.fill(
              child: ColoredBox(key: surfaceKey, color: Colors.black),
            ),
            Positioned.fill(
              child: PageView.builder(
                key: pageViewKey,
                controller: controller,
                scrollDirection: Axis.vertical,
                physics: const NeverScrollableScrollPhysics(),
                itemCount: widget.vids.length,
                onPageChanged: _onPageChanged,
                itemBuilder: (_, i) => i == _position
                    ? Center(child: Text('第 ${i + 1} 集遮罩'))
                    : const SizedBox.expand(),
              ),
            ),
            Positioned(
              bottom: 24,
              child: Row(
                children: [
                  ElevatedButton(
                    key: const ValueKey('select-previous'),
                    onPressed: () => _selectEpisode(_position - 1),
                    child: const Text('上一集'),
                  ),
                  ElevatedButton(
                    key: const ValueKey('select-third'),
                    onPressed: () => _selectEpisode(2),
                    child: const Text('选第三集'),
                  ),
                ],
              ),
            ),
            if (_notice != null) Center(child: Text(_notice!, key: hintKey)),
          ],
        ),
      ),
    ),
  );
}

Future<_HarnessState> _pump(
  WidgetTester tester, {
  List<String>? vids,
  int initial = 0,
  bool blocked = false,
  _PlayLog? log,
  GlobalKey<_HarnessState>? key,
  bool allowMouse = false,
}) async {
  key ??= GlobalKey<_HarnessState>();
  await tester.pumpWidget(
    _Harness(
      key: key,
      vids: vids ?? ['v1', 'v2', 'v3'],
      initial: initial,
      blocked: blocked,
      log: log,
      allowMouse: allowMouse,
    ),
  );
  await tester.pumpAndSettle();
  return key.currentState!;
}

PageView _pageView(WidgetTester tester) =>
    tester.widget<PageView>(find.byKey(pageViewKey));

void main() {
  testWidgets('vertical full-page PageView sits over one video surface', (
    tester,
  ) async {
    final state = await _pump(tester);
    final view = _pageView(tester);
    expect(view.scrollDirection, Axis.vertical);
    expect(view.controller?.viewportFraction, 1.0);
    expect(view.childrenDelegate.estimatedChildCount, 3);
    expect(view.physics, isA<NeverScrollableScrollPhysics>());
    expect(find.byKey(surfaceKey), findsOneWidget);
    expect(find.text('第 1 集遮罩'), findsOneWidget);
    expect(state.position, 0);
  });

  testWidgets(
    'landing on a page plays exactly once and keeps position in sync',
    (tester) async {
      final log = _PlayLog();
      final state = await _pump(tester, log: log);
      state.controller.jumpToPage(1);
      await tester.pump();
      expect(state.position, 1);
      expect(state.controller.page, 1.0);
      expect(log.vids, ['v2']);
      expect(find.text('第 2 集遮罩'), findsOneWidget);

      state.controller.jumpToPage(1);
      await tester.pump();
      expect(log.calls, 1);
    },
  );

  testWidgets('blocked state and animation both suppress duplicate steps', (
    tester,
  ) async {
    final log = _PlayLog();
    var state = await _pump(tester, blocked: true, log: log);
    await tester.drag(find.byType(EpisodeSwipeArea), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 0);
    expect(log.calls, 0);

    state = await _pump(tester, log: log);
    await tester.drag(find.byType(EpisodeSwipeArea), const Offset(0, -120));
    await tester.pump(const Duration(milliseconds: 40));
    expect(state.animating, isTrue);
    await tester.drag(find.byType(EpisodeSwipeArea), const Offset(0, -120));
    await tester.pumpAndSettle();
    expect(state.position, 1);
    expect(log.vids, ['v2']);
  });

  testWidgets('desktop primary mouse drag pages and plays once', (
    tester,
  ) async {
    final log = _PlayLog();
    final state = await _pump(tester, log: log, allowMouse: true);
    final mouse = await tester.createGesture(
      kind: PointerDeviceKind.mouse,
      buttons: kPrimaryMouseButton,
    );
    await mouse.addPointer(location: const Offset(180, 300));
    await mouse.down(const Offset(180, 300));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.moveTo(const Offset(180, 160));
    await tester.pump(const Duration(milliseconds: 20));
    await mouse.up();
    await mouse.removePointer();
    await tester.pumpAndSettle();

    expect(state.position, 1);
    expect(state.page.page, 1.0);
    expect(log.vids, ['v2']);
    expect(state.animating, isFalse);
  });

  testWidgets(
    'selection buttons jump without animating and respect boundaries',
    (tester) async {
      final log = _PlayLog();
      final state = await _pump(tester, log: log);
      await tester.tap(find.byKey(const ValueKey('select-third')));
      await tester.pump();
      expect(state.position, 2);
      expect(state.controller.page, 2.0);
      expect(state.animating, isFalse);
      expect(log.vids, ['v3']);

      await tester.tap(find.byKey(const ValueKey('select-previous')));
      await tester.pump();
      expect(state.position, 1);

      await tester.drag(find.byType(EpisodeSwipeArea), const Offset(0, -120));
      await tester.pumpAndSettle();
      expect(state.position, 2);
      expect(find.byKey(hintKey), findsNothing);
      await tester.drag(find.byType(EpisodeSwipeArea), const Offset(0, -120));
      await tester.pump();
      expect(find.text('已经是最后一集'), findsOneWidget);
      expect(state.position, 2);
    },
  );

  testWidgets('data changes clamp the page and align by vid', (tester) async {
    final log = _PlayLog();
    final key = GlobalKey<_HarnessState>();
    await _pump(
      tester,
      vids: ['v1', 'v2', 'v3'],
      initial: 2,
      log: log,
      key: key,
    );
    await tester.pumpWidget(
      _Harness(key: key, vids: const ['v9', 'v2'], initial: 0, log: log),
    );
    await tester.pump();
    expect(_pageView(tester).childrenDelegate.estimatedChildCount, 2);
    expect(_pageView(tester).controller?.page?.round(), 1);
    expect(find.text('第 2 集遮罩'), findsOneWidget);

    await tester.pumpWidget(
      _Harness(key: key, vids: const ['v9'], initial: 0, log: log),
    );
    await tester.pump();
    expect(_pageView(tester).childrenDelegate.estimatedChildCount, 1);
    expect(_pageView(tester).controller?.page?.round(), 0);
    expect(find.text('第 1 集遮罩'), findsOneWidget);
  });

  testWidgets('disposing the page releases its controller', (tester) async {
    await _pump(tester);
    final controller = _pageView(tester).controller!;
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpAndSettle();
    expect(find.byKey(pageViewKey), findsNothing);
    expect(controller.hasClients, isFalse);
    expect(tester.takeException(), isNull);
  });
}
