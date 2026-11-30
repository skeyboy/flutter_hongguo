import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/features/immersive_feed_page.dart';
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
    final index = requestedCursors.length - 1;
    return index < pages.length ? pages[index] : const CatalogPage([]);
  }

  @override
  Future<DramaDetail> detail(String id) async =>
      _details[id] ??
      DramaDetail(
        Drama(id: id, title: '剧 $id', episodeCount: 1),
        [Episode(vid: '$id-1', index: 1)],
      );
}

Drama _drama(String id, String title) =>
    Drama(id: id, title: title, episodeCount: 2);

DramaDetail _twoEpisodes(String id, String title) => DramaDetail(
  Drama(id: id, title: title, episodeCount: 2),
  [
    Episode(vid: '$id-v7', index: 7),
    Episode(vid: '$id-v8', index: 8),
  ],
);

Widget _app(AppRuntime runtime) =>
    MaterialApp(home: ImmersiveFeedPage(runtime: runtime));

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

  testWidgets('vertical paging asks hot_score with the cursor and dedupes ids', (
    tester,
  ) async {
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
  });

  testWidgets('episode number comes from real detail episodes, not feed index', (
    tester,
  ) async {
    final catalog = _FeedCatalog([
      CatalogPage([_drama('d1', '真剧')]),
    ], details: {
      'd1': _twoEpisodes('d1', '真剧'),
    });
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
  });

  testWidgets('swipe steps within real episodes, then flips to next drama', (
    tester,
  ) async {
    final catalog = _FeedCatalog([
      CatalogPage([_drama('d1', '剧一'), _drama('d2', '剧二')]),
    ], details: {
      'd1': _twoEpisodes('d1', '剧一'),
      'd2': DramaDetail(
        Drama(id: 'd2', title: '剧二', episodeCount: 1),
        [Episode(vid: 'd2-v9', index: 9)],
      ),
    });
    await tester.pumpWidget(_app(FakeRuntime(catalog)));
    await tester.pumpAndSettle();

    expect(find.textContaining('第 7 集'), findsOneWidget);
    await tester.drag(
      find.byKey(const Key('immersive-feed-picture-0')),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    expect(find.textContaining('第 8 集'), findsOneWidget);

    // 已到真实末集（2 集），再上滑翻到下一部剧。
    await tester.drag(
      find.byKey(const Key('immersive-feed-picture-0')),
      const Offset(0, -120),
    );
    await tester.pumpAndSettle();
    final pageView = tester.widget<PageView>(find.byType(PageView));
    expect(pageView.controller!.page, 1.0);
    expect(find.textContaining('第 9 集'), findsOneWidget);
  });

  testWidgets('follow writes a favorite into the personal library', (
    tester,
  ) async {
    final runtime = FakeRuntime(_FeedCatalog([
      CatalogPage([_drama('a', '追我')]),
    ]));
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
    final runtime = FakeRuntime(_FeedCatalog([
      CatalogPage([_drama('a', '剧A'), _drama('b', '剧B')]),
    ]));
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
    final catalog = _FeedCatalog([
      CatalogPage([_drama('d1', '真剧')]),
    ], details: {
      'd1': _twoEpisodes('d1', '真剧'),
    });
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
}
