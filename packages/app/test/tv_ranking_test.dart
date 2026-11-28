// TV 榜单 widget 测试（契约 C）。
//
// 全部通过真实遥控器按键驱动：D-pad 焦点行走 + select/enter 确认 + escape
// 回退，不用 tester.tap —— 触摸能点通不代表遥控器能走到。页面用
// TvEnvironment.of 取样，这里显式 TvEnvironment(enabled: true)，因此普通
// `flutter test` 即可运行，无需 --dart-define=tv。
//
// 赛道/榜块的切换不是靠读页面私有 controller，而是看 fake catalog 收到的
// rankBoard(track, board) 参数：controller 每次换赛道/榜块都会 open() 一次，
// 这是 §3 行为契约对外的可观测副作用。

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_tv/hongguo_tv.dart';
import 'package:hongguo_app/features/tv/tv_detail_page.dart';
import 'package:hongguo_app/features/tv/tv_ranking_page.dart';

import 'fakes.dart';

const _route = 'TvRanking';

/// 一棵固定的 赛道 × 榜块 树，外加按 (track, board) 变化的位次，这样测试能
/// 从请求参数判断 feed 是否真的换了。榜名沿用上游 show_name 原文（自带「榜」
/// 后缀），否则测不出「热搜榜榜」这种拼错。
class _BoardCatalog extends FakeCatalog implements RankCatalogRepository {
  static const tracks = [
    RankTrack('human', '真人剧', [
      RankBoard('human_hot_play', '热搜榜', selected: true),
      RankBoard('human_new', '推荐榜'),
    ]),
    RankTrack('comic_series_rank', '漫剧', [
      RankBoard('comic_series_hot_play', '推荐榜', selected: true),
      RankBoard('comic_series_new', '热搜榜'),
    ], selected: true),
  ];

  _BoardCatalog() {
    episodes = const [
      Episode(vid: 'rank-entry-1', index: 1),
      Episode(vid: 'rank-entry-2', index: 1),
    ];
  }

  /// 每次 rankBoard 的 (track, board)，按顺序。赛道切换会重置到默认榜块，
  /// 榜块切换只改 board —— 两种行为在这条记录里分得清清楚楚。
  final requests = <(String track, String? board)>[];

  /// 让它先失败，再翻回 false 验证「重试按钮真的又问了一次」。
  bool failRanks = false;

  @override
  Future<RankPage> rankBoard({
    String track = rankSeedTrack,
    String? board,
    String? cursor,
  }) async {
    requests.add((track, board));
    if (failRanks) throw const CatalogError('网络不可达');
    final suffix = board ?? 'default';
    return RankPage(
      tracks: tracks,
      entries: [
        RankEntry(
          position: 0,
          drama: Drama(
            id: 'entry-$suffix-1',
            title: '剧名-$suffix-1',
            episodeCount: episodes.length,
          ),
          heat: '6182万热度',
          collect: '38万收藏',
        ),
        RankEntry(
          position: 1,
          drama: Drama(
            id: 'entry-$suffix-2',
            title: '剧名-$suffix-2',
            episodeCount: episodes.length,
          ),
          heat: '6038万热度',
        ),
      ],
    );
  }
}

/// 与 tv_library_surfaces_test.dart 相同的 app root：TvEnvironment 携带判定，
/// TvNavigation 是唯一的按键处理器。
Widget _tv(Widget child) => MaterialApp(
  theme: ThemeData(colorScheme: const ColorScheme.dark()),
  builder: (context, inner) =>
      TvEnvironment(enabled: true, child: TvNavigation(child: inner!)),
  home: child,
);

Future<void> _useTvView(WidgetTester tester) async {
  await tester.binding.setSurfaceSize(const Size(1920, 1080));
  addTearDown(() => tester.binding.setSurfaceSize(null));
}

/// 按 TvFocusable 的 label 找节点 —— 页面给的 focusNode 的 debugLabel 可能
/// 是稳定 id（如 tv-grid-xxx），和 label 不是一回事。
FocusNode? _nodeByLabel(WidgetTester tester, String needle) {
  final candidates = tester.widgetList<TvFocusable>(
    find.byWidgetPredicate((w) => w is TvFocusable && w.label.contains(needle)),
  );
  if (candidates.isEmpty) return null;
  FocusNode? node;
  void scan(Element element) {
    if (node != null) return;
    final widget = element.widget;
    if (widget is Focus && widget.focusNode != null) node = widget.focusNode;
    element.visitChildren(scan);
  }

  tester.element(find.byWidget(candidates.first)).visitChildren(scan);
  return node;
}

/// 赛道 chip 的 label 是「$label 赛道，按确认键切换赛道」，榜块 chip 不会
/// 带「赛道」二字，用这个后缀把两者分开。
TvFocusable _chip(WidgetTester tester, String label) =>
    tester.widget<TvFocusable>(
      find.byWidgetPredicate(
        (w) => w is TvFocusable && w.label.startsWith('$label 赛道'),
      ),
    );

List<String> _targets(WidgetTester tester) => tester
    .widgetList<TvFocusable>(find.byType(TvFocusable))
    .map((w) => w.label)
    .toList();

Future<void> _mount(
  WidgetTester tester,
  _BoardCatalog catalog,
  ValueNotifier<String> active, {
  Widget Function(Widget child)? wrap,
}) async {
  final runtime = FakeRuntime(catalog);
  addTearDown(runtime.dispose);
  addTearDown(active.dispose);
  Widget child = TvRankingPage(
    runtime: runtime,
    routeId: _route,
    active: active,
  );
  if (wrap != null) child = wrap(child);
  await tester.pumpWidget(_tv(child));
  await tester.pumpAndSettle();
}

void main() {
  group('TV 榜单', () {
    testWidgets('赛道按确认键才切换，方向键路过不改 ranking.track', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      await _mount(tester, catalog, ValueNotifier(_route));

      // 首次进入：seed 赛道 + 上游默认榜块。
      expect(catalog.requests, [('comic_series_rank', null)]);
      expect(_nodeByLabel(tester, '漫剧'), isNotNull);
      expect(_nodeByLabel(tester, '真人剧'), isNotNull);

      // 焦点从「漫剧」走到「真人剧」，只动焦点，不发请求。
      _nodeByLabel(tester, '漫剧')!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(
        _nodeByLabel(tester, '真人剧')!.hasFocus,
        isTrue,
        reason: '方向键走不到另一枚赛道 chip：${_targets(tester)}',
      );
      expect(catalog.requests, hasLength(1));

      // select 才切换赛道，并重置到该赛道的默认榜块。
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(catalog.requests, contains(('human', 'human_hot_play')));
      expect(_chip(tester, '真人剧').selected, isTrue);
      expect(_chip(tester, '漫剧').selected, isFalse);
      expect(tester.takeException(), isNull);
    });

    testWidgets('榜块焦点即筛选，方向键路过就换 feed 但不改赛道', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      await _mount(tester, catalog, ValueNotifier(_route));

      expect(catalog.requests, [('comic_series_rank', null)]);
      expect(_nodeByLabel(tester, '推荐榜'), isNotNull);
      expect(_nodeByLabel(tester, '热搜榜'), isNotNull);

      // 焦点落在当前默认榜块上，不发请求。
      _nodeByLabel(tester, '推荐榜')!.requestFocus();
      await tester.pumpAndSettle();
      expect(catalog.requests, hasLength(1));

      // 方向键走到下一块 → 焦点即筛选；只换 board，不重置赛道。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_nodeByLabel(tester, '热搜榜')!.hasFocus, isTrue);
      expect(catalog.requests.last, ('comic_series_rank', 'comic_series_new'));
      expect(catalog.requests, isNot(contains(('human', anything))));
      expect(_chip(tester, '漫剧').selected, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('标题沿用上游榜名，不拼出「热搜榜榜」', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      await _mount(tester, catalog, ValueNotifier(_route));

      final heading = find.byKey(const ValueKey('tv-rank-heading'));
      expect(heading, findsOneWidget);
      expect(
        tester.widget<Text>(heading).data,
        '漫剧 · 推荐榜',
        reason: '上游 show_name 已带「榜」，不能再补一次',
      );
      expect(find.textContaining('榜榜'), findsNothing);

      // 焦点换榜块后标题跟着走，仍然只出现一个「榜」。
      _nodeByLabel(tester, '推荐榜')!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(heading).data, '漫剧 · 热搜榜');
      expect(find.textContaining('榜榜'), findsNothing);

      // 换赛道同理：真人赛道的默认榜块也叫「热搜榜」。
      _nodeByLabel(tester, '真人剧')!.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();
      expect(tester.widget<Text>(heading).data, '真人剧 · 热搜榜');
      expect(find.textContaining('榜榜'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('位次列表一行一焦点、无加载更多、只一个热度、无趋势占位', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      await _mount(tester, catalog, ValueNotifier(_route));

      for (final title in ['剧名-default-1', '剧名-default-2']) {
        expect(
          tester
              .widgetList<TvFocusable>(find.byType(TvFocusable))
              .where((w) => w.label.contains(title)),
          hasLength(1),
          reason: '$title 必须恰好是一个焦点目标，行内不放二级链接',
        );
      }
      expect(find.text('加载更多'), findsNothing);
      expect(find.byKey(const ValueKey('rank-more')), findsNothing);
      // 热度取 rec_text_item，每卡一条；play_cnt 口径不同，不得并排出现。
      expect(find.text('6182万热度'), findsOneWidget);
      expect(find.text('6038万热度'), findsOneWidget);
      expect(find.textContaining('万次播放'), findsNothing);
      // 无语义的趋势占位会让焦点放大后的卡片底部被裁，整行移除。
      expect(find.byKey(const ValueKey('tv-rank-trend-unknown')), findsNothing);
      expect(find.text('趋势'), findsNothing);
      expect(find.textContaining('↑'), findsNothing);
      expect(find.textContaining('↓'), findsNothing);
      expect(find.byIcon(Icons.trending_up), findsNothing);
      expect(find.byIcon(Icons.trending_down), findsNothing);
      // 筛选项上方的操作提示移除，把高度让给位次网格。
      expect(find.textContaining('方向键只移动焦点'), findsNothing);
      expect(find.textContaining('焦点即筛选'), findsNothing);
      expect(tester.takeException(), isNull);
    });

    testWidgets('错误态的重试按钮遥控器可达，按 select 重新请求', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog()..failRanks = true;
      await _mount(tester, catalog, ValueNotifier(_route));

      final node = _nodeByLabel(tester, '加载失败');
      expect(node, isNotNull, reason: '错误态没有遥控器可达的重试按钮：${_targets(tester)}');
      node!.requestFocus();
      await tester.pumpAndSettle();
      expect(node.hasFocus, isTrue);

      catalog.failRanks = false;
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(catalog.requests.length, greaterThan(1));
      // 热度字段是这张卡真正加载出来的标志（封面还会再画一次剧名）。
      expect(find.byKey(const ValueKey('tv-rank-heat-0')), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('第 0 项向左回侧栏不卡死，Back 交给外层不自行拦截', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      var exits = 0, backs = 0;
      await _mount(
        tester,
        catalog,
        ValueNotifier(_route),
        wrap: (child) => TvBackScope(
          onBack: () => backs++,
          child: TvPaneBoundary(exitLeft: () => exits++, child: child),
        ),
      );

      final first = _nodeByLabel(tester, '剧名-default-1');
      expect(first, isNotNull);
      first!.requestFocus();
      await tester.pumpAndSettle();
      expect(first.hasFocus, isTrue);

      // 左边界交给 pane 的 exitLeft 回侧栏。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowLeft);
      await tester.pumpAndSettle();
      expect(exits, 1);

      // 回过侧栏后遥控器没有卡死：右键仍能落到下一张卡。
      await tester.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await tester.pumpAndSettle();
      expect(_nodeByLabel(tester, '剧名-default-2')!.hasFocus, isTrue);
      expect(exits, 1);

      // Back 由外层 TvBackScope 消费，页面自身不吞。
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(backs, 1);
      expect(find.byType(TvRankingPage), findsOneWidget);
      expect(tester.takeException(), isNull);
    });

    testWidgets('位次卡片确认后打开可返回的 TV 详情并恢复焦点', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      await _mount(tester, catalog, ValueNotifier(_route));

      final first = _nodeByLabel(tester, '剧名-default-1')!;
      first.requestFocus();
      await tester.pumpAndSettle();
      await tester.sendKeyEvent(LogicalKeyboardKey.select);
      await tester.pumpAndSettle();

      expect(find.byType(TvDetailPage), findsOneWidget);
      expect(find.text('山海之间'), findsWidgets);
      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();

      expect(find.byType(TvDetailPage), findsNothing);
      expect(find.byType(TvRankingPage), findsOneWidget);
      expect(first.hasFocus, isTrue);
      expect(tester.takeException(), isNull);
    });

    testWidgets('切到别的 pane 后 TickerMode 停活，不再申请焦点或预取', (tester) async {
      await _useTvView(tester);
      final catalog = _BoardCatalog();
      final active = ValueNotifier(_route);
      await _mount(tester, catalog, active);

      // 页面上不止一个 TickerMode（动画框架自己也挂了），取包着位次网格、
      // 且直接以 Column 为 child 的那一个 —— 正是 §3 契约的 isActive 包壳。
      final ticker = find.ancestor(
        of: find.byType(TvGrid),
        matching: find.byWidgetPredicate(
          (w) => w is TickerMode && w.child is Column,
        ),
      );
      expect(ticker, findsOneWidget);
      expect(tester.widget<TickerMode>(ticker).enabled, isTrue);
      expect(
        tester.widget<TvGrid>(find.byType(TvGrid)).navigationEnabled,
        isTrue,
      );

      final before = catalog.requests.length;
      active.value = 'other';
      await tester.pumpAndSettle();

      expect(tester.widget<TickerMode>(ticker).enabled, isFalse);
      expect(
        tester.widget<TvGrid>(find.byType(TvGrid)).navigationEnabled,
        isFalse,
      );
      // 停活的 pane 不预取，也不申请焦点。
      expect(catalog.requests, hasLength(before));

      active.value = _route;
      await tester.pumpAndSettle();
      expect(tester.widget<TickerMode>(ticker).enabled, isTrue);
      expect(tester.takeException(), isNull);
    });
  });
}
