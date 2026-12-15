import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable, ValueNotifier;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/features/immersive_feed_page.dart';
import 'package:hongguo_app/features/immersive_feed_player.dart';
import 'package:hongguo_app/personal/personal_library.dart';
import 'package:hongguo_app/platform/runtime.dart';

import 'fakes.dart';

/// 逐次应答 browse：第 i 次调用返回 pages[i]，耗尽后给空页。记录 cursor 便于
/// 断言翻页真的带着上一页的 nextCursor 取数。
class _FeedCatalog extends FakeCatalog {
  _FeedCatalog(this.pages, {Map<String, DramaDetail>? details})
    : _details = details ?? const <String, DramaDetail>{};

  final List<CatalogPage> pages;
  final Map<String, DramaDetail> _details;
  final requestedCursors = <String?>[];
  final requestedSeen = <List<String>>[];

  @override
  Future<CatalogPage> browse({
    String genre = 'short_play',
    String sort = 'online_time',
    String? theme,
    String? cursor,
    List<String> seen = const [],
  }) async {
    lastGenre = genre;
    lastSort = sort;
    browseCalls++;
    requestedCursors.add(cursor);
    requestedSeen.add(List<String>.of(seen));
    final index = requestedCursors.length - 1;
    return index < pages.length ? pages[index] : const CatalogPage([]);
  }

  @override
  Future<DramaDetail> detail(String id) async =>
      _details[id] ??
      DramaDetail(Drama(id: id, title: '剧 $id', episodeCount: 1), [
        Episode(vid: '$id-1', index: 1),
      ]);
}

Drama _drama(String id, String title) =>
    Drama(id: id, title: title, episodeCount: 2);

DramaDetail _twoEpisodes(String id, String title) => DramaDetail(
  Drama(id: id, title: title, episodeCount: 2),
  [Episode(vid: '$id-v7', index: 7), Episode(vid: '$id-v8', index: 8)],
);

// ---------------------------------------------------------------------------
// 自动播放 fake：feed 的「播放器控制」接口注入。记录创建 / 打开 / 释放时序，
// 让 widget 测试能断言「切剧→play(正确 vid)→滑走→dispose」的单实例生命周期。
// 生产路径（MediaKitFeedPlayer）不受这些 fake 影响。
// ---------------------------------------------------------------------------

class FakePlaybackLog {
  final players = <FakeFeedPlayer>[];
  final opens = <({int id, String vid, Duration offset})>[];
  int get liveCount => players.where((p) => !p.disposed).length;
  String? get lastVid => opens.isEmpty ? null : opens.last.vid;
}

class FakeFeedPlayer implements FeedPlayer {
  FakeFeedPlayer(this.log, this.id) {
    log.players.add(this);
  }

  final FakePlaybackLog log;
  final int id;
  Object? throwOnOpen;
  bool disposed = false, paused = false;
  final _completed = StreamController<bool>.broadcast();
  final _position = StreamController<Duration>.broadcast();
  final _ready = ValueNotifier<bool>(true);

  /// 模拟当前媒体自然播完（media_kit completed=true）。
  void finishEpisode() => _completed.add(true);

  /// 模拟播放进度推进，供 feed 落库断言。生产播放器在 position 流上同步缓存
  /// 最新值（positionValue），这里必须一并更新，否则 feed 读缓存仍拿到旧值。
  void emitPosition(Duration value) {
    _lastPosition = value;
    _position.add(value);
  }

  /// 模拟首帧到达/未到达，供封面遮罩断言。测试默认 ready=true（已有画面）。
  void setFrameReady(bool value) => _ready.value = value;

  @override
  Widget get view => SizedBox.expand(key: ValueKey('feed-player-view-$id'));

  @override
  final Stream<Object> failures = const Stream.empty();

  @override
  Stream<bool> get completed => _completed.stream;

  @override
  Stream<Duration> get position => _position.stream;

  Duration _lastPosition = Duration.zero;
  Duration _lastDuration = Duration.zero;
  @override
  Duration get positionValue => _lastPosition;
  @override
  Duration get durationValue => _lastDuration;

  @override
  ValueListenable<bool> get ready => _ready;

  @override
  Future<void> open(
    String vid, {
    Duration offset = Duration.zero,
    bool play = true,
  }) async {
    if (throwOnOpen != null) throw throwOnOpen!;
    // 续播从 offset 起播：位置时钟立刻反映它，随后的 emitPosition 继续推进。
    _lastPosition = offset;
    _lastDuration = const Duration(seconds: 100);
    log.opens.add((id: id, vid: vid, offset: offset));
  }

  @override
  Future<void> pause() async => paused = true;

  @override
  Future<void> dispose() async {
    disposed = true;
    await _completed.close();
    await _position.close();
    _ready.dispose();
  }
}

FeedPlayerFactory _fakeFactory(
  FakePlaybackLog log, {
  Object? firstPlayerFailsWith,
}) => (runtime) {
  final player = FakeFeedPlayer(log, log.players.length);
  if (firstPlayerFailsWith != null && player.id == 0) {
    player.throwOnOpen = firstPlayerFailsWith;
  }
  return player;
};

Widget _app(
  AppRuntime runtime, {
  FeedPlayerFactory? playerFactory,
  FeedMultiEpisodeLaunch? launchPlayer,
  int feedSeed = 0,
}) => MaterialApp(
  home: ImmersiveFeedPage(
    runtime: runtime,
    playerFactory:
        playerFactory ?? ((runtime) => FakeFeedPlayer(FakePlaybackLog(), 0)),
    launchPlayer: launchPlayer ?? pushMultiEpisodePage,
    feedSeed: feedSeed,
  ),
);

/// 记录「进入多集连播页」的调用：(detail, 起播集下标, 续播偏移)。
class LaunchLog {
  final calls = <({String dramaId, int episodeIndex, Duration offset})>[];

  FeedMultiEpisodeLaunch get stub => (context, runtime, detail, index, offset) {
    calls.add((dramaId: detail.drama.id, episodeIndex: index, offset: offset));
    return Future.value();
  };
}

void main() {
  testWidgets('empty browse shows an honest empty state and does not crash', (
    tester,
  ) async {
    final runtime = FakeRuntime(_FeedCatalog([const CatalogPage([])]));
    await tester.pumpWidget(_app(runtime));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.byKey(const Key('immersive-feed-page')), findsOneWidget);
    expect(find.byKey(const Key('immersive-feed-empty')), findsOneWidget);
    expect(find.byType(PageView), findsNothing);
    expect(find.text('暂无热门短剧，请稍后重试'), findsOneWidget);
  });

  testWidgets(
    'vertical paging asks hot_score with the cursor and dedupes ids',
    (tester) async {
      final catalog = _FeedCatalog([
        CatalogPage([_drama('a', '剧A'), _drama('b', '剧B')], nextCursor: 'c1'),
        CatalogPage([_drama('b', '剧B'), _drama('c', '剧C')]),
      ]);
      final runtime = FakeRuntime(catalog);
      await tester.pumpWidget(_app(runtime));
      await tester.pumpAndSettle();

      expect(catalog.lastGenre, 'short_play');
      expect(catalog.lastSort, 'hot_score');
      expect(find.byKey(const Key('immersive-feed-card-0')), findsOneWidget);

      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.scrollDirection, Axis.vertical);
      pageView.controller!.jumpToPage(2);
      await tester.pumpAndSettle();

      expect(catalog.browseCalls, 2);
      expect(catalog.requestedCursors, [null, 'c1']);
      // 第二页把「剧B」又发了一遍：去重后 index 2 必须是「剧C」。
      expect(find.byKey(const Key('immersive-feed-card-2')), findsOneWidget);
      final title = tester.widget<Text>(
        find.byKey(const Key('immersive-feed-title-2')),
      );
      expect(title.data, '剧C');
    },
  );

  testWidgets(
    'episode number comes from real detail episodes, not feed index',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '真剧')]),
        ],
        details: {'d1': _twoEpisodes('d1', '真剧')},
      );
      await tester.pumpWidget(_app(FakeRuntime(catalog)));
      await tester.pumpAndSettle();

      expect(
        find.descendant(
          of: find.byKey(const Key('immersive-feed-card-0')),
          matching: find.byKey(const Key('immersive-feed-episode-0')),
        ),
        findsOneWidget,
      );
      expect(find.textContaining('第 7 集'), findsOneWidget);
      expect(find.textContaining('第 8 集'), findsNothing);
      expect(find.textContaining('第 1 集'), findsNothing);
      // 评论/分享没有后端：不画，也不造假计数。
      expect(find.text('评论'), findsNothing);
      expect(find.text('分享'), findsNothing);
    },
  );

  testWidgets('a vertical swipe switches to the next drama and auto-plays it', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
      ],
      details: {
        'd1': _twoEpisodes('d1', '剧一'),
        'd2': DramaDetail(Drama(id: 'd2', title: '剧二', episodeCount: 1), [
          Episode(vid: 'd2-v9', index: 9),
        ]),
      },
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();
    expect(log.lastVid, 'd1-v7');

    // 默认手势就是切剧：一次上滑直接翻到下一部（不再先切集）。
    // 默认手势就是切剧：图片区不拦竖滑，一次上滑直接翻到下一部。
    await tester.fling(
      find.byKey(const Key('immersive-feed-picture-0')),
      const Offset(0, -400),
      1200,
    );
    await tester.pumpAndSettle();

    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.controller!.page, 1.0);
    expect(find.textContaining('第 9 集'), findsOneWidget);
    // 旧实例释放、新剧自动开播。
    expect(log.players, hasLength(2));
    expect(log.players[0].disposed, isTrue);
    expect(log.liveCount, 1);
    expect(log.lastVid, 'd2-v9');
  });

  testWidgets(
    'a finished episode auto-opens the multi-episode page at the next episode',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '剧一')]),
        ],
        details: {'d1': _twoEpisodes('d1', '剧一')},
      );
      final log = FakePlaybackLog();
      final launches = LaunchLog();
      await tester.pumpWidget(
        _app(
          FakeRuntime(catalog),
          playerFactory: _fakeFactory(log),
          launchPlayer: launches.stub,
        ),
      );
      await tester.pumpAndSettle();
      expect(log.lastVid, 'd1-v7');

      // 第一集自然播完、用户没有滑走 → 自动按「点按进入」的路径进连播页。
      log.players.single.finishEpisode();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(launches.calls, hasLength(1));
      expect(launches.calls.single.dramaId, 'd1');
      expect(launches.calls.single.episodeIndex, 1);
      expect(launches.calls.single.offset, Duration.zero);
      // 推入连播页之前，内嵌播放器已挂起释放。
      expect(log.players[0].disposed, isTrue);
      // 从连播页（替身）返回后按 playbackStart 恢复内嵌自动播放。
      expect(log.players, hasLength(2));
      expect(log.liveCount, 1);
      expect(log.lastVid, 'd1-v7');
    },
  );

  testWidgets(
    'finishing the last episode stays in the feed without pushing a page',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '单集剧')]),
        ],
        details: {
          'd1': DramaDetail(Drama(id: 'd1', title: '单集剧', episodeCount: 1), [
            Episode(vid: 'd1-v1', index: 1),
          ]),
        },
      );
      final log = FakePlaybackLog();
      final launches = LaunchLog();
      await tester.pumpWidget(
        _app(
          FakeRuntime(catalog),
          playerFactory: _fakeFactory(log),
          launchPlayer: launches.stub,
        ),
      );
      await tester.pumpAndSettle();
      expect(log.lastVid, 'd1-v1');

      log.players.single.finishEpisode();
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(launches.calls, isEmpty);
      // 留在 feed：上滑即可换下一部剧。
      final pageView = tester.widget<PageView>(find.byType(PageView));
      expect(pageView.controller!.page, 0.0);
    },
  );

  testWidgets('follow writes a favorite into the personal library', (
    tester,
  ) async {
    final runtime = FakeRuntime(
      _FeedCatalog([
        CatalogPage([_drama('a', '追我')]),
      ]),
    );
    final library = personalLibraryFor(runtime);
    await tester.pumpWidget(_app(runtime));
    await tester.pumpAndSettle();

    final follow = find.descendant(
      of: find.byKey(const Key('immersive-feed-card-0')),
      matching: find.byKey(const ValueKey('favorite-drama-action')),
    );
    expect(follow, findsOneWidget);
    await tester.tap(follow);
    await tester.pumpAndSettle();
    expect(library.isFavorite('a'), isTrue);
  });

  testWidgets('the feed is vertical: a horizontal swipe never pages', (
    tester,
  ) async {
    final runtime = FakeRuntime(
      _FeedCatalog([
        CatalogPage([_drama('a', '剧A'), _drama('b', '剧B')]),
      ]),
    );
    await tester.pumpWidget(_app(runtime));
    await tester.pumpAndSettle();

    expect(find.byType(PageView), findsOneWidget);
    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.scrollDirection, Axis.vertical);
    final controller = pageView.controller!;
    expect(controller.viewportFraction, 1.0);
    expect(controller.page, 0.0);

    await tester.drag(find.byType(PageView), const Offset(-300, 0));
    await tester.pumpAndSettle();
    expect(controller.page, 0.0);
  });

  testWidgets('resume position is read from PersonalLibrary.playbackStart', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '真剧')]),
      ],
      details: {'d1': _twoEpisodes('d1', '真剧')},
    );
    final runtime = FakeRuntime(catalog);
    final library = personalLibraryFor(runtime);
    await library.record(
      WatchRecord(
        drama: _drama('d1', '真剧'),
        vid: 'd1-v8',
        episode: 2,
        positionMs: 45000,
        durationMs: 120000,
        updated: DateTime(2026, 11, 30),
      ),
    );

    await tester.pumpWidget(_app(runtime));
    await tester.pumpAndSettle();

    expect(find.textContaining('第 8 集'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byKey(const Key('immersive-feed-card-0')),
        matching: find.byKey(const Key('immersive-feed-resume-0')),
      ),
      findsOneWidget,
    );
  });

  testWidgets('PageUp/PageDown switch dramas just like vertical swipes', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
      ],
      details: {
        'd1': _twoEpisodes('d1', '剧一'),
        'd2': DramaDetail(Drama(id: 'd2', title: '剧二', episodeCount: 1), [
          Episode(vid: 'd2-v9', index: 9),
        ]),
      },
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();
    expect(log.lastVid, 'd1-v7');

    await tester.sendKeyEvent(LogicalKeyboardKey.pageDown);
    await tester.pumpAndSettle();
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page,
      1.0,
    );
    expect(log.lastVid, 'd2-v9');

    await tester.sendKeyEvent(LogicalKeyboardKey.pageUp);
    await tester.pumpAndSettle();
    expect(
      tester.widget<PageView>(find.byType(PageView)).controller!.page,
      0.0,
    );
  });

  testWidgets('entering the feed auto-plays the playbackStart episode', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '真剧')]),
      ],
      details: {'d1': _twoEpisodes('d1', '真剧')},
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    // 真实 episodes 的第一集（index 7），而不是列表下标伪装。
    expect(log.opens.map((o) => o.vid), ['d1-v7']);
    expect(log.opens.single.offset, Duration.zero);
    expect(log.liveCount, 1);
    expect(find.byKey(const ValueKey('feed-player-view-0')), findsOneWidget);
  });

  testWidgets('auto-play starts at the recorded resume offset', (tester) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '真剧')]),
      ],
      details: {'d1': _twoEpisodes('d1', '真剧')},
    );
    final runtime = FakeRuntime(catalog);
    await personalLibraryFor(runtime).record(
      WatchRecord(
        drama: _drama('d1', '真剧'),
        vid: 'd1-v8',
        episode: 2,
        positionMs: 45000,
        durationMs: 120000,
        updated: DateTime(2026, 11, 30),
      ),
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(_app(runtime, playerFactory: _fakeFactory(log)));
    await tester.pumpAndSettle();

    expect(log.opens.single.vid, 'd1-v8');
    expect(log.opens.single.offset, const Duration(seconds: 45));
  });

  testWidgets(
    'swiping to the next drama frees the old player and auto-plays the new one',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
        ],
        details: {
          'd1': _twoEpisodes('d1', '剧一'),
          'd2': DramaDetail(Drama(id: 'd2', title: '剧二', episodeCount: 1), [
            Episode(vid: 'd2-v9', index: 9),
          ]),
        },
      );
      final log = FakePlaybackLog();
      await tester.pumpWidget(
        _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
      );
      await tester.pumpAndSettle();
      expect(log.opens.map((o) => o.vid), ['d1-v7']);

      tester.widget<PageView>(find.byType(PageView)).controller!.jumpToPage(1);
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(log.players, hasLength(2));
      expect(log.players[0].paused, isTrue);
      expect(log.players[0].disposed, isTrue);
      expect(log.liveCount, 1);
      expect(log.lastVid, 'd2-v9');
      expect(find.byKey(const ValueKey('feed-player-view-0')), findsNothing);
      expect(find.byKey(const ValueKey('feed-player-view-1')), findsOneWidget);
    },
  );

  testWidgets(
    'a failed auto-play degrades to the static card, shows the real error and retries',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '真剧')]),
        ],
        details: {'d1': _twoEpisodes('d1', '真剧')},
      );
      final log = FakePlaybackLog();
      await tester.pumpWidget(
        _app(
          FakeRuntime(catalog),
          playerFactory: _fakeFactory(
            log,
            firstPlayerFailsWith: const CatalogError('上游暂时不可用'),
          ),
        ),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      // 失败实例被释放，画面退回静态封面卡。
      expect(log.players.single.disposed, isTrue);
      expect(log.liveCount, 0);
      expect(find.byKey(const ValueKey('feed-player-view-0')), findsNothing);
      expect(
        find.byKey(const ValueKey('immersive-feed-playback-error-0')),
        findsOneWidget,
      );
      expect(find.textContaining('自动播放失败'), findsOneWidget);
      expect(find.textContaining('上游暂时不可用'), findsOneWidget);
      expect(find.byKey(const Key('immersive-feed-card-0')), findsOneWidget);
      expect(find.textContaining('第 7 集'), findsOneWidget);

      // 重试：第二个实例播放成功，错误提示消失。
      await tester.tap(
        find.byKey(const ValueKey('immersive-feed-playback-retry-0')),
      );
      await tester.pumpAndSettle();

      expect(tester.takeException(), isNull);
      expect(log.players, hasLength(2));
      expect(log.lastVid, 'd1-v7');
      expect(
        find.byKey(const ValueKey('immersive-feed-playback-error-0')),
        findsNothing,
      );
      expect(find.byKey(const ValueKey('feed-player-view-1')), findsOneWidget);
    },
  );

  testWidgets('swiping away and back never keeps two live players at once', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
      ],
      details: {
        'd1': _twoEpisodes('d1', '剧一'),
        'd2': DramaDetail(Drama(id: 'd2', title: '剧二', episodeCount: 1), [
          Episode(vid: 'd2-v9', index: 9),
        ]),
      },
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();

    final pageView = tester.widget<PageView>(find.byType(PageView));
    pageView.controller!.jumpToPage(1);
    await tester.pumpAndSettle();
    expect(log.liveCount, 1);

    pageView.controller!.jumpToPage(0);
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(log.players, hasLength(3));
    expect(log.liveCount, 1);
    expect(log.lastVid, 'd1-v7');
    // 三个实例都只被打开过自己那部剧的第一集。
    expect(log.opens.map((o) => o.vid).toList(), ['d1-v7', 'd2-v9', 'd1-v7']);
  });

  // ---- 首屏多样化：历史去重 + 种子轮转 ---------------------------------

  test('orderFeed sinks watched dramas and rotates the fresh head by seed', () {
    final items = [
      _drama('a', '剧A'),
      _drama('b', '剧B'),
      _drama('c', '剧C'),
      _drama('d', '剧D'),
    ];
    final watched = {'a', 'b'};

    // fresh 只有 c、d：seed=0 不轮转，已看的 a、b 沉底。
    final zero = orderFeed(items, watchedIds: watched, seed: 0);
    expect(zero.map((d) => d.id), ['c', 'd', 'a', 'b']);

    // seed=1：fresh 从下标 1 起轮转，已看的仍沉底。
    final one = orderFeed(items, watchedIds: watched, seed: 1);
    expect(one.map((d) => d.id), ['d', 'c', 'a', 'b']);

    // 全部看过时不重排，保持上游原序，避免轮转把集合顺序打乱。
    final all = orderFeed(items, watchedIds: {'a', 'b', 'c', 'd'}, seed: 3);
    expect(all.map((d) => d.id), ['a', 'b', 'c', 'd']);

    // 不足两部不重排。
    expect(
      orderFeed(
        [_drama('a', '剧A')],
        watchedIds: const {},
        seed: 9,
      ).map((d) => d.id),
      ['a'],
    );
  });

  testWidgets('feed seed rotates the first card so cold starts differ', (
    tester,
  ) async {
    Future<List<String>> firstCardAt(int seed) async {
      // 先泵入空树销毁上一轮 State：否则两个 ImmersiveFeedPage 的
      // runtimeType/key 相同，Flutter 会复用同一个 State，不会重新 _reload。
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpAndSettle();
      final catalog = _FeedCatalog([
        CatalogPage([_drama('a', '剧A'), _drama('b', '剧B')]),
      ]);
      await tester.pumpWidget(_app(FakeRuntime(catalog), feedSeed: seed));
      await tester.pumpAndSettle();
      final title = tester.widget<Text>(
        find.byKey(const Key('immersive-feed-title-0')),
      );
      return [title.data!];
    }

    expect((await firstCardAt(0)).single, '剧A');
    expect((await firstCardAt(1)).single, '剧B');
  });

  testWidgets('watched history is sent upstream as seen and sunk locally', (
    tester,
  ) async {
    final catalog = _FeedCatalog([
      CatalogPage([_drama('a', '剧A'), _drama('b', '剧B')]),
    ]);
    final runtime = FakeRuntime(catalog);
    final library = personalLibraryFor(runtime);
    await library.record(
      WatchRecord(
        drama: _drama('a', '剧A'),
        vid: 'a-1',
        episode: 1,
        positionMs: 0,
        durationMs: 1000,
        updated: DateTime(2026, 12, 14),
      ),
    );

    await tester.pumpWidget(_app(runtime, feedSeed: 0));
    await tester.pumpAndSettle();

    // 上游收到已看 id（历史去重）。
    expect(catalog.requestedSeen.first, contains('a'));
    // 本地首屏把已看的 a 沉到底部，b 在前。
    final first = tester.widget<Text>(
      find.byKey(const Key('immersive-feed-title-0')),
    );
    expect(first.data, '剧B');
  });

  testWidgets('the always-on hint label is gone', (tester) async {
    final runtime = FakeRuntime(
      _FeedCatalog([
        CatalogPage([_drama('a', '剧A')]),
      ]),
    );
    await tester.pumpWidget(_app(runtime));
    await tester.pumpAndSettle();

    expect(find.byKey(const Key('immersive-feed-label')), findsNothing);
    expect(find.text('热门短剧 · 上滑下一部 · 点按进入连播'), findsNothing);
  });

  test('friendlyFeedError hides stack traces for raw exceptions', () {
    // 业务异常保留可读 message。
    expect(friendlyFeedError(const CatalogError('上游暂时不可用')), '上游暂时不可用');
    // 未知异常不会把原始 toString 摆到界面上，转成一句人话。
    final raw = friendlyFeedError(
      StateError('DioException [unknown]: HandshakeException at stack#42'),
    );
    expect(raw, isNot(contains('DioException')));
    expect(raw, isNot(contains('stack#42')));
    expect(raw, isNotEmpty);
  });

  // ---- 播放进度同步 / 首帧封面 / 边下边播 -------------------------------

  testWidgets(
    'feed playback writes resumable progress into the shared library',
    (tester) async {
      final catalog = _FeedCatalog(
        [
          CatalogPage([_drama('d1', '剧一')]),
        ],
        details: {'d1': _twoEpisodes('d1', '剧一')},
      );
      final runtime = FakeRuntime(catalog);
      final library = personalLibraryFor(runtime);
      final log = FakePlaybackLog();
      final launches = LaunchLog();
      await tester.pumpWidget(
        _app(
          runtime,
          playerFactory: _fakeFactory(log),
          launchPlayer: launches.stub,
        ),
      );
      await tester.pumpAndSettle();

      // 内嵌播放器推进到第 37 秒。周期性落库有 10 秒节流，进入播放页这一刻
      // 走强制保存分支，把当前位置写回共享库——这是 feed→播放页的同步点。
      log.players.single.emitPosition(const Duration(seconds: 37));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const ValueKey('immersive-feed-play-0')));
      await tester.pumpAndSettle();

      expect(library.latestFor('d1')?.vid, 'd1-v7');
      expect(library.episodeFor('d1', 'd1-v7')?.positionMs, 37000);
    },
  );

  testWidgets('tapping play hands the LIVE position to the full player', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '剧一')]),
      ],
      details: {'d1': _twoEpisodes('d1', '剧一')},
    );
    final log = FakePlaybackLog();
    final launches = LaunchLog();
    await tester.pumpWidget(
      _app(
        FakeRuntime(catalog),
        playerFactory: _fakeFactory(log),
        launchPlayer: launches.stub,
      ),
    );
    await tester.pumpAndSettle();

    // feed 里已经播到第 50 秒，卡片加载时的续播位仍是 0。
    log.players.single.emitPosition(const Duration(seconds: 50));
    await tester.pumpAndSettle();

    await tester.tap(find.byKey(const ValueKey('immersive-feed-play-0')));
    await tester.pumpAndSettle();

    expect(launches.calls, hasLength(1));
    expect(launches.calls.single.offset, const Duration(seconds: 50));
  });

  testWidgets('swiping away saves progress and swiping back resumes it', (
    tester,
  ) async {
    final catalog = _FeedCatalog(
      [
        CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
      ],
      details: {
        'd1': _twoEpisodes('d1', '剧一'),
        'd2': DramaDetail(Drama(id: 'd2', title: '剧二', episodeCount: 1), [
          Episode(vid: 'd2-v9', index: 9),
        ]),
      },
    );
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();

    log.players.first.emitPosition(const Duration(seconds: 22));
    await tester.pumpAndSettle();

    final pageView = tester.widget<PageView>(find.byType(PageView));
    pageView.controller!.jumpToPage(1);
    await tester.pumpAndSettle();

    // 切走后新页换成 d2，旧剧的 22 秒已落库。
    expect(log.lastVid, 'd2-v9');

    pageView.controller!.jumpToPage(0);
    await tester.pumpAndSettle();

    // 滑回来从 22 秒续播，而不是从头。
    expect(log.opens.last.vid, 'd1-v7');
    expect(log.opens.last.offset, const Duration(seconds: 22));
  });

  testWidgets('video surface stays transparent until the first frame', (
    tester,
  ) async {
    final catalog = _FeedCatalog([
      CatalogPage([_drama('a', '剧A')]),
    ]);
    final log = FakePlaybackLog();
    await tester.pumpWidget(
      _app(FakeRuntime(catalog), playerFactory: _fakeFactory(log)),
    );
    await tester.pumpAndSettle();

    // fake 默认 ready=true（有画面）。
    AnimatedOpacity gate = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('immersive-feed-frame-0')),
    );
    expect(gate.opacity, 1.0);

    // 首帧未到：透明度降为 0，底层封面露出，Video 仍挂在树里解码。
    log.players.single.setFrameReady(false);
    await tester.pumpAndSettle();
    gate = tester.widget<AnimatedOpacity>(
      find.byKey(const ValueKey('immersive-feed-frame-0')),
    );
    expect(gate.opacity, 0.0);
    expect(find.byKey(const ValueKey('feed-player-view-0')), findsOneWidget);
  });

  test(
    'feedPlaybackSource prefers the early stream when progressive is on',
    () async {
      final early = await feedPlaybackSource(_EarlyJob());
      expect(early.source, 'http://127.0.0.1:9/prefix');
      expect(early.early, isTrue);

      final whole = await feedPlaybackSource(_WholeJob());
      expect(whole.source, 'file:///movie.mp4');
      expect(whole.early, isFalse);
    },
  );
}

class _WholeJob implements PlaybackJob {
  @override
  Future<String> get source => Future.value('file:///movie.mp4');
  @override
  void cancel() {}
  @override
  void release() {}
}

class _EarlyJob extends _WholeJob implements EarlyPlayableJob {
  @override
  Future<String?> get earlySource => Future.value('http://127.0.0.1:9/prefix');
}
