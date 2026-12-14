import '../navigation/app_navigation.dart';
import '../navigation/catalog_theme_handoff.dart';

import 'dart:async';
import 'dart:convert';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter/services.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';

import 'catalog_grid.dart';
import 'immersive_feed_page.dart';
import '../personal/personal_library.dart';
import '../platform/background/host_policy.dart';
import '../platform/runtime.dart';
import '../widgets/anchored_panel.dart';
import '../widgets/brand.dart';
import '../widgets/continue_watching_band.dart';
import '../widgets/drama_card.dart';
import '../widgets/drama_cover.dart';
import '../widgets/hover_glow.dart';
import '../widgets/hover_peek.dart';
import '../widgets/horizontal_wheel.dart';
import '../widgets/sort_menu.dart';
import '../widgets/scroll_edge_shortcuts.dart';

export '../widgets/brand.dart';
export '../widgets/drama_card.dart';
export '../widgets/drama_cover.dart';
import '../catalog/library_cache.dart';
import '../search/search_history.dart';
import '../search/search_suggestions.dart';
import '../ranking/ranking_controller.dart';
import '../ranking/ranking_page.dart';
import '../ranking/rank_entry_card.dart';
import 'detail_page.dart';
import 'discover_filter_page.dart';
import 'library/library_page_state.dart';
import 'my_page.dart';

/// The three types, in the one place that names them: the level shared by both
/// pages and the parent name the theme rail carries. 与入口页共用同一张表，
/// 不持有第二套译名。
const _genreNames = discoverGenreNames;

/// Both filter rows -- the choices above and the theme rail below -- hold this
/// height in every state (chips, spinner, retry), so the two rows of one family
/// read as one block and pinning the rail can never nudge the rows below it.
const _filterRowHeight = 52.0;

/// 桌面二级行的行尾渐隐宽度：提示右侧还有更多题材的一小段，不是内容本身。
const _railFadeExtent = 28.0;

/// The 赛道 that ranks one type, which is the same domain under the ranking
/// endpoint's own name -- upstream publishes it in `cell_selector`, and four
/// samples gave the same three words back each time. 演员赛道 has no type behind
/// it, so it appears nowhere here: a card of a type never points at it.
const _rankTrackByGenre = {
  'short_play': 'human',
  'comic_series': 'comic_series_rank',
  'ai_series': 'ai_playlet',
};

class LibraryPage extends StatefulWidget {
  final AppRuntime runtime;
  const LibraryPage({super.key, required this.runtime});
  @override
  State<LibraryPage> createState() => _LibraryPageState();
}

class _LibraryPageState extends LibraryPageStateBase {
  /// 发现 and 分类 are two pages of one catalog, and both of them are alive for
  /// as long as a swipe is in flight -- so everything a page owns (its search
  /// field, its focus, its scroll position, its query text) is held once per
  /// page. A `TextEditingController` and a `ScrollController` can each only be
  /// attached to one live widget, which is what forces the split.
  ///
  /// The value itself is a top-level constant: `panes` is read by the methods
  /// that still live here, while the fields that were built from it now live one
  /// level up, and a `static` is not inherited.
  static const panes = kDiscoverPanes;

  /// 发现页首屏「继续观看」横带的数据源。与「我的」页共用同一份个人记录，
  /// 加载幂等（`PersonalLibrary.load` 只在首次取后端），刷新时通知本页重建横带。
  late final PersonalLibrary _watchLibrary;
  void _watchLibraryChanged() {
    if (mounted) setState(() {});
  }

  /// 横带点卡的续播：复用「我的」页同一条解析链，但只进详情页——详情头已有
  /// 「继续观看 / 重新观看 / 开始观看」三态与集数定位，避免在此复制整套播放准备。
  Future<void> _resumeFromBand(WatchRecord record) async {
    if (!mounted) return;
    await pushAppPage<void>(
      context,
      AppScreen.detail,
      (_) => DetailPage(runtime: widget.runtime, initial: record.drama),
    );
  }

  /// Which first-level page of the page the shell is asking about right now.
  /// Both pages answer with the shared 类型, which is the whole point of the
  /// cascade: 一级 means the same thing over there as it does here.
  String slotOfPane(int pane) => genre;

  ScrollController scrollAt(_ThemeFeed feed) =>
      feedScroll.putIfAbsent(feed.key, () {
        final controller = ScrollController();
        // Each list asks for its own next page, through the record that belongs
        // to it, and tells its own page whether the band above it has been
        // scrolled far enough to get out of the way.
        controller.addListener(() {
          _nearEnd(feed);
          _trackCollapse(feed);
        });
        return controller;
      });

  /// The list of one feed record, looked up through the record itself. A late
  /// response and a pending debounce only ever know the record they belong to.
  ScrollController scrollOf(_ThemeFeed feed) => scrollAt(feed);

  PageController levelAt(int pane, String slot) =>
      levelScroll[pane]!.putIfAbsent(
        slot,
        () => PageController(initialPage: level2IndexOf(pane, slot)),
      );

  /// 题材按父类型分桶：一级成为可横滑的页之后，拖拽中邻页也会铺出自己的二级栏，
  /// 而它要的是自己那个类型的题材，不是当前类型的那一份（换类型清空重转圈因此
  /// 没有了，一次上游返空也只脏它自己那一桶）。
  final themesByGenre = <String, _ThemeBucket>{};
  final autoScheduled = <_ThemeFeed>{};

  /// The bucket of the type currently on screen -- the rail the viewer is
  /// looking at, and what the live fixture reads back.
  List<CatalogFilter> get themes => themesOf(genre).values;
  bool get themesLoading => themesOf(genre).loading;
  String? get themesError => themesOf(genre).error;

  _ThemeBucket themesOf(String genre) =>
      themesByGenre.putIfAbsent(genre, _ThemeBucket.new);

  /// One entry per feed the viewer has opened, keyed by [feedKeyOf]. A theme the
  /// viewer already scrolled through keeps its rows, cursor and scroll offset
  /// here instead of being rebuilt from the disk snapshot on every visit.
  ///
  /// Both pages are alive at once, so every record carries the pane it belongs
  /// to and the key it was made under: a response that lands late has to be
  /// filed in the feed that asked for it, not in whichever page is on screen.
  final feeds = <String, _ThemeFeed>{};
  String _activeKey = '';
  late String _lastSourceIdentity;

  /// Opened layers carry a sequence number so one Back/Escape removes only the
  /// most recent logical layer, rather than every unrelated overlay at once.
  int _overlaySequence = 0;
  int _catalogLayerOrder = 0;
  int _suggestionsOrder = 0;
  int _sortOrder = 0;
  int _peekOrder = 0;
  int _activeSuggestionTicket = 0;

  /// One boundary answer per gesture: a long pull reports overscroll many times,
  /// but the viewer needs to be told once that the chain has ended (§7.10).
  bool _boundaryToastShown = false;
  int? _suppressSuggestionFocusPane;
  Timer? _suggestionFocusSuppression;
  FocusNode? _sortReturnFocus;
  FocusNode? _catalogReturnFocus;
  int _nextOverlayOrder() => ++_overlaySequence;

  bool get _catalogLayerOpen => mineOpen || rankOpen || feedOpen;
  bool get _sortMenuOpen => sortMenuKey.currentState?.isOpen ?? false;
  bool get _hasOverlays =>
      _catalogLayerOpen ||
      suggestionsPane != null ||
      _sortMenuOpen ||
      peekEntry != null;

  /// The request one list would ask for. The key carries its own first level and
  /// its own second level, so a swipe can show what the page next to it holds
  /// while the drag is still moving, and a response that lands late is filed
  /// where it was asked for. 类型 is the shared 一级 and 题材 the shared 二级 --
  /// both pages read them the same way, see
  /// docs/design/discover-catalog-cascade-tabs.md.
  /// Only stable source identities participate in a feed key. In particular,
  /// credentials and custom-source URLs never enter a cache key. The default
  /// enabled set keeps the legacy key so existing snapshots remain readable.
  List<String> get _enabledSourceIds {
    final sources = settingsFor(widget.runtime).sources;
    return [
      ...sources.builtin.entries
          .where((entry) => entry.key == 'hongguo' || entry.value)
          .map((entry) => entry.key),
      ...sources.customSources
          .where((source) => source.enabled)
          .map((source) => 'custom:${source.uuid}'),
    ]..sort();
  }

  List<String>? get _feedSources {
    final ids = _enabledSourceIds;
    const legacy = {'hongguo', 'xifan', 'hema'};
    if (ids.length == legacy.length && ids.every(legacy.contains)) return null;
    return ids;
  }

  String get _sourceIdentity => jsonEncode(_enabledSourceIds);

  String feedKeyAtLevel(int pane, String slot, String level2) => jsonEncode({
    'destination': pane,
    'query': queryOf(pane),
    // 推荐/最新 两枚 chip 让位给 L3 之后，这一维恒为默认值。键的形状保持原样：
    // 磁盘上已有一版保活快照是按这个形状存的，动它等于把观众已经翻过的页丢掉。
    'view': 'recommend',
    'genre': slot,
    'sort': sortFor(pane, slot),
    // 题材 narrows both pages' browse; 搜索 takes neither, so it stays out of
    // those keys rather than silently narrowing a feed that would ignore it.
    'theme': _themeOfLevel2(level2),
    // L2′ the same way, and only while something is actually picked: a key that
    // changed shape every time a viewer opened the app would throw away the
    // snapshot on disk for a dimension nobody used.
    if (_orderedDims.isNotEmpty) 'dims': _orderedDims,
    'sources': ?_feedSources,
  });
  String feedKeyAt(int pane, String slot) =>
      feedKeyAtLevel(pane, slot, level2At(pane, slot));

  /// The second level is a theme id, empty for 全部 and null while the endpoint
  /// would ignore it.
  String? _themeOfLevel2(String level2) => level2.isEmpty ? null : level2;

  /// [dims] in upstream's own key order: picking 设定 then 背景 and picking 背景
  /// then 设定 have to be one feed record, not two that ask the same question
  /// twice. 「不限」removes its key, so what is in here is what the viewer answered.
  Map<String, List<String>> get _orderedDims => {
    for (final key in catalogDimKeys) key: ?dims[key],
  };

  /// The dimensions a feed record was asked for, read back off its own key: the
  /// request that lands late belongs to the selection that made it, not to
  /// whichever chips the row holds now. 题材 is not in here -- it is the key's own
  /// `theme` field, the level the second row is made of.
  Map<String, List<String>> _dimsOfKey(String key) {
    final raw = paramsOf(key)['dims'];
    if (raw is! Map) return const {};
    return {
      for (final entry in raw.entries)
        '${entry.key}': [for (final id in entry.value as List) '$id'],
    };
  }

  /// The one word a second-level page is filed under in every key and controller
  /// that has to be unique inside its own first-level page.
  static String level2Slug(String level2) => level2.isEmpty ? 'all' : level2;

  String feedKeyOf(int pane) => feedKeyAt(pane, slotOfPane(pane));
  String get feedKey => feedKeyOf(destination);
  _ThemeFeed get feed => feedOf(destination);

  /// How many kept-alive feeds the shell holds. The disk snapshot is bounded by
  /// `LibraryCache` (80 keys, seven days); this is the same promise for the
  /// rows in memory, which a free-text search would otherwise grow without
  /// limit -- one retained page per term typed.
  static const _feedKeep = 32;

  _ThemeFeed feedAt(int pane, String slot) =>
      feedAtLevel(pane, slot, level2At(pane, slot));

  /// The record of one second-level page of one first-level page. A swipe lays
  /// the theme next to this one out while the drag is still moving, so the
  /// record has to be reachable by name rather than only through whichever
  /// choice the shell's state currently holds.
  _ThemeFeed feedAtLevel(int pane, String slot, String level2) {
    final key = feedKeyAtLevel(pane, slot, level2);
    final kept = feeds.putIfAbsent(
      key,
      () => _ThemeFeed(key, pane, slot, level2),
    );
    if (feeds.length > _feedKeep) _evictFeeds();
    return kept;
  }

  _ThemeFeed feedOf(int pane) => feedAt(pane, slotOfPane(pane));

  /// Drops the oldest feeds no page is reading. The two pages' own first-level
  /// pages stay whatever their state, and a record with a request still running
  /// stays too -- its response has somewhere to land.
  void _evictFeeds() {
    final keep = {for (final p in panes) feedKeyOf(p), _activeKey};
    for (final entry in feeds.values.toList()) {
      if (feeds.length <= _feedKeep) return;
      if (keep.contains(entry.key)) continue;
      if (entry.loading || entry.refreshing || entry.loadingMore) continue;
      entry.revision++;
      entry.scope.cancel();
      feeds.remove(entry.key);
      // The record's own list goes with it -- but only once nothing is laid out
      // under that key, since a controller with a live client is a page the
      // viewer can still see.
      final orphan = feedScroll.remove(entry.key);
      if (orphan != null) {
        if (orphan.hasClients) {
          feedScroll[entry.key] = orphan;
        } else {
          orphan.dispose();
        }
      }
      feedFilterTimer.remove(entry.key)?.cancel();
    }
  }

  /// Which page a feed record belongs to, read back out of its own key. A timer
  /// or a late response only ever knows the record, never the current screen.
  int paneOf(String key) => (jsonDecode(key) as Map)['destination'] as int;

  /// The request itself is asked of the record's own key, not of the shell's
  /// current state: with several first- and second-level pages alive at once,
  /// the record that is fetching is not necessarily the one on screen.
  Map<String, dynamic> paramsOf(String key) =>
      Map<String, dynamic>.from(jsonDecode(key) as Map);

  String queryOf(int pane) => paneQuery[pane]!;

  /// Which second-level page of one first-level page is on it, in the one
  /// notation the level-2 controllers, chips and swipe order all share.
  /// The shared 题材 pick counts only on the page it was made under: a
  /// neighbour page dragged in mid-swipe is a different type, and a theme id
  /// from this one means nothing there.
  String level2At(int pane, String slot) => slot == genre ? theme ?? '' : '';

  /// Where that page sits in its own level's swipe order. A theme the rail has
  /// not been given yet (its type's list is still on its way) reads as 全部, so
  /// the pager never points past what the page can paint.
  int level2IndexOf(int pane, String slot) {
    final wanted = level2At(pane, slot);
    final options = level2Options(pane, slot);
    for (final (index, option) in options.indexed) {
      if (option.id == wanted) return index;
    }
    return 0;
  }

  /// The id a second-level page names, read back out of its own option.
  ({String id, String label}) level2OptionAt(int pane, String slot, int index) {
    final options = level2Options(pane, slot);
    return options[index.clamp(0, options.length - 1)];
  }

  /// The second level of one first-level page, in swipe order: 全部 first, then
  /// the children of the type that page is about.
  List<({String id, String label})> level2Options(int pane, String slot) {
    if (queryOf(pane).isNotEmpty) {
      return const [(id: '', label: '全部')];
    }
    return [
      // The parent name rides along, so what this row is a child of is on
      // screen rather than remembered.
      (id: '', label: '全部 · ${_genreNames[slot] ?? slot}'),
      if (slot == genre)
        for (final e in themesOf(slot).values) (id: e.id, label: e.name),
    ];
  }

  /// 最新 is a mode the viewer picks, so it has to move the rows: it asks the
  /// catalog for the newest online date instead of the configured sort. The
  /// other modes keep whatever sort the viewer set in 设置.
  ///
  /// On the mouse family the L3 dropdown replaces both of those words and writes
  /// [paneSort] -- the one 档 actually in force, which is what its chip has to
  /// read back. A page that has not been touched keeps 设置's value, so 排序 stays
  /// a per-page state that never reaches behind the viewer's back into 设置.
  String sortFor(int pane, String slot) {
    final picked = paneSort[pane];
    if (picked != null) return picked;
    return settingsFor(widget.runtime).catalogSort;
  }

  /// Made once from the runtime's catalog and never replaced, so the boards the
  /// viewer already scrolled through are still there when they come back.
  RankingController? _ranking;
  RankingController get ranking {
    final existing = _ranking;
    if (existing != null) return existing;
    final controller = RankingController(catalog: widget.runtime.catalog)
      ..addListener(_applyRankDrill);
    // 触控族的入口卡把榜单的行借到发现页上来（§4「发现页唯一一处允许出现榜单内容」），
    // 所以这一页也得听见榜单的动静：卡上的行是等回来的，不是第一次铺就能有的那一帧。
    // 桌面没有这张卡，也就不多这一个重画。
    if (!desktopHost) controller.addListener(_onRankingFeed);
    return _ranking = controller;
  }

  /// 榜单那边有动静了，而这一页正把入口卡铺在 发现 上。榜自己盖着的时候不用重画：
  /// 那一页自己听着同一份内容。
  void _onRankingFeed() {
    if (!mounted || rankOpen) return;
    setState(() {});
  }

  /// 入口卡要的那一份内容，第一次铺 触控族 的 发现 页时去要一次。放在铺页之后而不是
  /// 铺页当中，因为建这一页不该顺手造出一个控制器来；`open()` 自己认「回过的榜不再
  /// 问」，所以这一趟要么真的发一次请求，要么立刻回来。
  bool _rankEntryWarmed = false;
  void _warmRankEntry() {
    if (_rankEntryWarmed) return;
    _rankEntryWarmed = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(ranking.open());
    });
  }

  /// 榜的名字用它自己的词：上游发的 赛道 与 榜块，一个都不写死（§5「禁止再写死榜名」
  /// 同一条规矩）。还没回话时没有名字可借，那时这张卡也还没有行可排。
  String get _rankEntryTitle {
    final controller = _ranking;
    if (controller == null) return '';
    final track = controller.selectedTrack?.label;
    String? board;
    for (final value in controller.boards) {
      if (value.id == controller.board) board = value.label;
    }
    return [?track, ?board].join(' · ');
  }

  /// Once the 赛道 tree is on screen, honour the drill that asked for it. A 榜 the
  /// 赛道 never published leaves the answer's own default alone -- upstream marked
  /// one `is_selected`, and that is a truer word than a guess.
  void _applyRankDrill() {
    final wanted = rankDrillTrack;
    if (wanted == null || ranking.tracks.isEmpty) return;
    final hot = _hotBoardOf(wanted);
    // 树已经到手却没有热播榜：这个赛道不欠这个名字，上游的默认榜作数，心愿到此为止。
    rankDrillTrack = null;
    if (hot == null || ranking.board == hot) return;
    ranking.selectBoard(hot);
  }

  /// Folded once the on-screen list is scrolled past the height of the band it
  /// is scrolling under, and unfolded again by any upward scroll, wherever the
  /// viewer stands. `_collapseAfter` keeps a list a little longer than a screen
  /// from folding the band on its first pixel; `_collapseBefore` is "back at the
  /// top", where the band shows even after an upward flick that never moved.
  static const _collapseAfter = 40.0, _collapseBefore = 8.0;

  /// The last offset each feed was seen at, so the fold reads the direction of
  /// the viewer's scroll rather than only where they stopped.
  final _lastFoldOffset = <String, double>{};

  /// A row -- or a page -- that has run out of width hands the rest of the drag
  /// one level up, which is what lets 推荐 → 最新 → 榜单 be reached from inside
  /// the chip rows, and 发现 → 分类 reached once the inner pages have run out.
  static const _edgePullExtent = 48.0;

  /// The levels a swipe can hand over clamp instead of rubber-banding. Only a
  /// clamping position reports the pull it could not apply as an
  /// `OverscrollNotification`, and that report is what every handover below
  /// counts: under the iOS bounce the same delta becomes out-of-range pixels,
  /// nothing bubbles up, and the level above never hears of the drag -- so on
  /// iPhone the edge would stop being an edge and just stretch.
  static const ScrollPhysics _handoverPhysics = PageScrollPhysics(
    parent: ClampingScrollPhysics(),
  );
  static const ScrollPhysics _rowPhysics = ClampingScrollPhysics();

  ScrollController rowAt(String key) =>
      rowScroll.putIfAbsent(key, ScrollController.new);

  GlobalKey rowContentAt(String key) =>
      rowContent.putIfAbsent(key, GlobalKey.new);

  /// Records what a row has to show and asks the frame after this one to move
  /// only that row. `Scrollable.ensureVisible` is not usable here: it walks
  /// every ancestor viewport, and these rows live inside the first-level pages,
  /// so one reveal could turn a level or the shell the drag never asked to.
  void _trackBandTarget(String rowKey, int index, [String content = '']) {
    if (index < 0) return;
    final pair = '$content|$index';
    if (bandShown[rowKey] == pair && !bandOwed.contains(rowKey)) return;
    bandShown[rowKey] = pair;
    bandOwed.add(rowKey);
    WidgetsBinding.instance.addPostFrameCallback(
      (_) => _revealBandTarget(rowKey, pair, index),
    );
  }

  /// The smallest movement of this row's own offset that puts the chip back
  /// inside the row. Nothing moves when it already is: the row the viewer is
  /// reading is not re-arranged under their finger because a level settled.
  void _revealBandTarget(String rowKey, String pair, int index) {
    if (!mounted || bandShown[rowKey] != pair) return;
    if (!rowScroll.containsKey(rowKey)) return;
    final content = rowContentAt(rowKey).currentContext?.findRenderObject();
    final controller = rowScroll[rowKey]!;
    if (content is! RenderBox || !controller.hasClients) return;
    final laidOut = <RenderBox>[];
    content.visitChildren((child) {
      if (child is RenderBox) laidOut.add(child);
    });
    if (laidOut.length <= index) return;
    final chip = laidOut[index];
    final viewport = RenderAbstractViewport.maybeOf(chip);
    if (viewport == null) return;
    final position = controller.position;
    if (position.isScrollingNotifier.value) return;
    // Leading edge of the row for a chip left behind, trailing edge for one not
    // yet reached -- whichever way it needs moving is the way that costs least.
    final revealStart = viewport.getOffsetToReveal(chip, 0.0).offset;
    final revealEnd = viewport.getOffsetToReveal(chip, 1.0).offset;
    // `revealEnd > revealStart` says the chip is wider than the row it has to be
    // shown in (the two offsets differ by exactly chipWidth - viewportWidth), so
    // no offset shows it whole and the promise has one part left to keep: the
    // leading edge, which is where the name is read from. Reaching for the
    // trailing edge here would slide that off the left -- and the pinned tail of
    // the touch family's row makes an ordinary 题材 name over-wide on a narrow
    // window.
    final double? wanted;
    if (revealEnd > revealStart) {
      wanted = (revealStart - position.pixels).abs() > 0.5 ? revealStart : null;
    } else {
      wanted = revealEnd > position.pixels
          ? revealEnd
          : revealStart < position.pixels
          ? revealStart
          : null;
    }
    bandOwed.remove(rowKey);
    if (wanted == null) return;
    unawaited(
      position.animateTo(
        wanted.clamp(position.minScrollExtent, position.maxScrollExtent),
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      ),
    );
  }

  /// 把这一页二级行里选中的 chip 动画滚到行的水平中心。一律推迟到本帧之后：
  /// 调用点要么刚 setState（chip 重铺、宽度还没落定），要么正在重建行本身，
  /// 只有下一帧的 RenderBox 才是可测量的目标。
  void _centerSelectedChip(int pane, String slot, {bool onlyIfHidden = false}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _centerSelectedChipNow(pane, slot, onlyIfHidden);
    });
  }

  /// [onlyIfHidden] 为真时只在选中 chip 不在视口内才动：切一级、恢复页签这类
  /// 不是「正在读这一枚」的动作，不该把读着的一行硬挪到中心；点选则是明示的
  /// 读取，总是居中。
  void _centerSelectedChipNow(int pane, String slot, bool onlyIfHidden) {
    final controller = rowScroll['rail-$pane'];
    if (controller == null || !controller.hasClients) return;
    final selected = level2At(pane, slot);
    final content = rowContentAt('rail-$pane').currentContext;
    if (content == null || !content.mounted) return;
    // 按键找 chip，而不是按 index 数子项：键就是这条 rail 的公开锚点
    // （ValueKey('theme-rail-${option.id}')），空 id 是 全部，同样有键。
    BuildContext? chipContext;
    void visit(Element element) {
      if (chipContext != null) return;
      if (element.widget.key == ValueKey('theme-rail-$selected')) {
        chipContext = element;
        return;
      }
      element.visitChildElements(visit);
    }

    content.visitChildElements(visit);
    final found = chipContext;
    if (found == null) return;
    final chip = found.findRenderObject();
    if (chip is! RenderBox || !chip.attached || !chip.hasSize) return;
    final viewport = RenderAbstractViewport.maybeOf(chip);
    if (viewport == null) return;
    final position = controller.position;
    // 观者的手正在行上拖或惯性未停时不动：一次无关的重建不抢滚动的方向盘。
    if (position.isScrollingNotifier.value) return;
    final revealStart = viewport.getOffsetToReveal(chip, 0.0).offset;
    final revealEnd = viewport.getOffsetToReveal(chip, 1.0).offset;
    // 两端对齐 offset 的中点就是「chip 中心落在视口中心」的那一格：窄 chip 时
    // revealEnd 比 revealStart 小一个 (视口宽 - chip 宽)，中点恰好抵掉一半。
    final target = ((revealStart + revealEnd) / 2).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    if (onlyIfHidden &&
        revealStart >= position.pixels - 0.5 &&
        revealEnd <= position.pixels + 0.5) {
      return;
    }
    if (MediaQuery.disableAnimationsOf(context)) {
      // 减少动态效果：直接到位，不做 200ms 的滑行。
      controller.jumpTo(target);
    } else {
      unawaited(
        position.animateTo(
          target,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  /// 桌面二级行的行尾渐隐与两端箭头。渐隐只在还有内容可滑时出现（滑到尽头就
  /// 撤掉遮罩，不再虚指右边）；箭头 hover 渐显、到边界隐藏，点击一次滑约
  /// 0.8 个视口——替被删掉的「更多 ▾」回答「右边还有什么」。
  Widget _desktopRailDecorations(int pane, Widget strip) {
    final rail = rowAt('rail-$pane');
    // controller 是在铺这一帧时才第一次挂上 client 的，本帧算出的 canSlide 还
    // 是「不可滑」：铺完补算一次，箭头与渐隐在第二帧就已就位。
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncRailArrows(pane);
    });
    final canSlide =
        rail.hasClients &&
        rail.position.maxScrollExtent > rail.position.minScrollExtent;
    final hovering = railHover[pane] ?? false;
    final (canLeft, canRight) = railArrowEdges[pane] ?? (false, canSlide);
    return MouseRegion(
      onEnter: (_) => _setRailHover(pane, true),
      onExit: (_) => _setRailHover(pane, false),
      child: NotificationListener<ScrollNotification>(
        onNotification: (notification) =>
            _refreshRailArrows(pane, notification),
        child: Stack(
          children: [
            // 行尾渐隐盖在内容之上：右侧还有内容时，行尾一小段淡出；滑到尽头后
            // 渐变整段改为不透明（遮罩不再吃掉任何像素）。遮罩这一层保持常驻，
            // 只换 shader——若是把 ShaderMask 从树里拆掉，strip 的元素会整个
            // 重建，新 position 从 initialScrollOffset 重新挂载，行会被瞬移回 0。
            ShaderMask(
              shaderCallback: (bounds) => LinearGradient(
                begin: Alignment.centerRight,
                end: Alignment.centerLeft,
                colors: [
                  canSlide && canRight ? Colors.transparent : Colors.white,
                  Colors.white,
                ],
                stops: [0, (_railFadeExtent / bounds.width).clamp(0.0, 1.0)],
              ).createShader(bounds),
              blendMode: BlendMode.dstIn,
              child: strip,
            ),
            if (hovering && canSlide && canLeft)
              Positioned(
                left: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _railArrow(
                    pane,
                    key: const ValueKey('theme-rail-arrow-left'),
                    icon: Icons.chevron_left_rounded,
                    tooltip: '向前滑动',
                    forward: false,
                  ),
                ),
              ),
            if (hovering && canSlide && canRight)
              Positioned(
                right: 4,
                top: 0,
                bottom: 0,
                child: Center(
                  child: _railArrow(
                    pane,
                    key: const ValueKey('theme-rail-arrow-right'),
                    icon: Icons.chevron_right_rounded,
                    tooltip: '向后滑动',
                    forward: true,
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  Widget _railArrow(
    int pane, {
    required Key key,
    required IconData icon,
    required String tooltip,
    required bool forward,
  }) => Tooltip(
    key: key,
    message: tooltip,
    child: Material(
      elevation: 2,
      shape: const CircleBorder(),
      color: Theme.of(context).colorScheme.surface,
      child: InkWell(
        customBorder: const CircleBorder(),
        onTap: () => _slideRailByViewport(pane, forward),
        child: SizedBox(
          width: 28,
          height: 28,
          child: Icon(
            icon,
            size: 20,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ),
  );

  void _setRailHover(int pane, bool hovering) {
    if ((railHover[pane] ?? false) == hovering) return;
    setState(() => railHover[pane] = hovering);
  }

  /// 只在跨过边界的那一次通知里刷新箭头与渐隐：滚动途中每一帧都 setState 会把
  /// 这一行变成重建风暴，而箭头的答案在两次边界之间根本不变。
  bool _refreshRailArrows(int pane, ScrollNotification notification) {
    if (notification is! ScrollUpdateNotification &&
        notification is! ScrollEndNotification) {
      return false;
    }
    _syncRailArrows(pane);
    return false;
  }

  void _syncRailArrows(int pane) {
    final controller = rowScroll['rail-$pane'];
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    final canLeft = position.pixels > position.minScrollExtent + 0.5;
    final canRight = position.pixels < position.maxScrollExtent - 0.5;
    final previous = railArrowEdges[pane] ?? (false, false);
    if (previous == (canLeft, canRight)) return;
    setState(() => railArrowEdges[pane] = (canLeft, canRight));
  }

  /// 箭头的一步：约 0.8 个视口，向着点击的方向滑动。减少动态效果时跳到位。
  void _slideRailByViewport(int pane, bool forward) {
    final controller = rowScroll['rail-$pane'];
    if (controller == null || !controller.hasClients) return;
    final position = controller.position;
    if (position.maxScrollExtent <= position.minScrollExtent) return;
    final target =
        (position.pixels + (forward ? 1 : -1) * position.viewportDimension * .8)
            .clamp(position.minScrollExtent, position.maxScrollExtent);
    if (MediaQuery.disableAnimationsOf(context)) {
      controller.jumpTo(target);
    } else {
      unawaited(
        position.animateTo(
          target,
          duration: const Duration(milliseconds: 250),
          curve: Curves.easeOutCubic,
        ),
      );
    }
  }

  bool _onNestedScroll(ScrollNotification notification) {
    // The page list itself is depth 0 and already pages on a swipe.
    if (notification.depth == 0) return false;
    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      edgePull = 0;
      _boundaryToastShown = false;
      return false;
    }
    if (notification is! OverscrollNotification) return false;
    final overscroll = notification.overscroll;
    // Only a drag: momentum has no intent behind it, and only a row lying
    // across the axis -- the list running out of rows vertically is not a
    // reason to leave the page.
    if (overscroll == 0 ||
        notification.dragDetails == null ||
        notification.metrics.axis != Axis.horizontal) {
      edgePull = 0;
      return false;
    }
    // Turning around at the edge is a new question, not a refund of the pull
    // already spent.
    if (overscroll.sign != edgePull.sign) edgePull = 0;
    edgePull += overscroll;
    if (edgePull.abs() < _edgePullExtent) return false;
    final forward = edgePull > 0;
    final wanted = destination + (forward ? 1 : -1);
    edgePull = 0;
    // 我的 is not in the swipe, and nothing lies before 发现. Both ends are now
    // an explicit answer rather than a silent drop (§7.10 双边界不可执行).
    if (panes.contains(wanted)) {
      // 横滑只在 catalog 的 pane 0/1 之间切换。P2 起 tab 0「推荐」是独立 feed
      // 路由，不能让 pane 1 向左滑回 pane 0 时误开沉浸 feed，故直接走 router。
      tabs?.setActiveIndex(wanted);
    } else if (!_boundaryToastShown) {
      _boundaryToastShown = true;
      _explain(_cascadeBoundaryMessage(forward));
    }
    return false;
  }

  /// The pinned second-level row of one page, asked about a drag that ran out of
  /// row width inside it. The row is the strip of the level the viewer is
  /// already on, so what is left of that pull belongs to the level above it --
  /// the type. What this page cannot spend (there is no type that way, or the
  /// mode takes no type at all) it hands to the shell with the count dropped, so
  /// the same pull is never spent twice.
  bool _onRowScroll(int pane, ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      bandEdgePull[pane] = 0;
      return false;
    }
    if (notification is! OverscrollNotification) return false;
    final overscroll = notification.overscroll;
    if (overscroll == 0 ||
        notification.dragDetails == null ||
        notification.metrics.axis != Axis.horizontal) {
      bandEdgePull[pane] = 0;
      return false;
    }
    var pull = bandEdgePull[pane] ?? 0;
    if (overscroll.sign != pull.sign) pull = 0;
    pull += overscroll;
    final tabs = innerTabs[pane];
    final wanted = tabs == null ? -1 : tabs.activeIndex + (pull > 0 ? 1 : -1);
    if (queryOf(pane).isNotEmpty ||
        tabs == null ||
        !slotSets[pane]!.asMap().containsKey(wanted)) {
      // Nothing lies that way inside this page. Hand the whole drag to the
      // shell from here, so what this level counted is not counted twice.
      bandEdgePull[pane] = 0;
      return false;
    }
    if (pull.abs() < _edgePullExtent) {
      bandEdgePull[pane] = pull;
      // Spent here, so it is not spent again one level up.
      return true;
    }
    bandEdgePull[pane] = 0;
    tabs.setActiveIndex(wanted);
    return true;
  }

  /// One page's own first level, asked about a drag whose innermost list has run
  /// out of pages. `depth` counts the viewports a notification bubbled through
  /// on the way here, so the listener wrapping a page's first-level pager hears
  /// that pager at 0 and the second-level pages inside it at 1 and deeper --
  /// which is what keeps one gesture to one level: the pull is spent on the
  /// narrowest question still open, and only what this level cannot spend is
  /// handed further up, where the other tab of the catalog waits.
  bool _onLevelScroll(int pane, ScrollNotification notification) {
    if (notification is ScrollStartNotification ||
        notification is ScrollEndNotification) {
      levelEdgePull[pane] = 0;
      return false;
    }
    // The first-level pager already pages on a swipe of its own; nothing here is
    // a handover from below.
    if (notification.depth == 0) return false;
    if (notification is! OverscrollNotification) return false;
    final overscroll = notification.overscroll;
    if (overscroll == 0 ||
        notification.dragDetails == null ||
        notification.metrics.axis != Axis.horizontal) {
      levelEdgePull[pane] = 0;
      return false;
    }
    var pull = levelEdgePull[pane] ?? 0;
    if (overscroll.sign != pull.sign) pull = 0;
    pull += overscroll;
    final tabs = innerTabs[pane];
    final wanted = tabs == null ? -1 : tabs.activeIndex + (pull > 0 ? 1 : -1);
    // 搜索 asks `search(query)`, which takes neither genre nor theme: three
    // identical type pages would be a false control, so the pull goes straight
    // up to the tab.
    final canPage = queryOf(pane).isEmpty;
    if (!canPage ||
        tabs == null ||
        !slotSets[pane]!.asMap().containsKey(wanted)) {
      levelEdgePull[pane] = 0;
      // Not spent here, so the level above gets the whole of it.
      return false;
    }
    if (pull.abs() < _edgePullExtent) {
      levelEdgePull[pane] = pull;
      // Counted here, so the shell cannot count the same pull a second time.
      return true;
    }
    levelEdgePull[pane] = 0;
    tabs.setActiveIndex(wanted);
    return true;
  }

  static const paneRoutes = ['CatalogDiscover', 'CatalogCategories'];

  /// The word every scoped key on a page carries. These are the page names the
  /// viewer sees -- 发现 and 分类 -- not a second word for the whole catalog.
  static String paneName(int pane) => pane == 0 ? 'discover' : 'categories';

  /// The key of the list the viewer is actually looking at: pane, 一级 and 二级 in
  /// one string. A swipe lays the neighbour out beside it, so "the results of
  /// this page" is only answerable by the two levels together -- which is what
  /// a test or a live fixture has to drag on to move a page.
  String resultsKey(int pane) {
    final slot = slotOfPane(pane);
    return 'catalog-results-${paneName(pane)}-$slot-'
        '${level2Slug(level2At(pane, slot))}';
  }

  /// The two catalog pages live behind their own router, the way the television
  /// build keeps its sidebar panes; `setActiveIndex` is the only way either page
  /// is entered, so the swipe and the navigation bar cannot drift apart.
  late final router = RootStackRouter.build(
    routes: [
      NamedRouteDef(
        name: 'CatalogShell',
        path: '/',
        initial: true,
        builder: (_, _) => _CatalogShell(this),
        children: [
          for (final pane in panes)
            NamedRouteDef(
              name: paneRoutes[pane],
              path: 'catalog-$pane',
              builder: (_, _) => _CatalogPane(state: this, pane: pane),
              children: [
                for (final slot in slotSets[pane]!)
                  NamedRouteDef(
                    name: slotRouteName(pane, slot),
                    path: slot,
                    // A first-level page the viewer swiped away from leaves the
                    // tree once the swipe settles. Nothing is lost: the rows,
                    // the cursor and where the list stood live in the feed
                    // record, and only the page on screen is on screen -- which
                    // is what keeps its search box and its chip rows the only
                    // ones of their name.
                    maintainState: false,
                    builder: (_, _) =>
                        _CatalogSlot(state: this, pane: pane, slot: slot),
                  ),
              ],
            ),
        ],
      ),
    ],
  );

  /// Stable route instances: a rebuilt shell hands the same list to the tabs
  /// router, which then knows the pages did not change.
  late final tabRoutes = [
    for (final pane in panes) NamedRoute(paneRoutes[pane]),
  ];

  /// The name one first-level page is routed under. Both pages keep their own
  /// route even where the slot is the same word, so a route never means two
  /// different lists.
  static String slotRouteName(int pane, String slot) =>
      'CatalogSlot$pane-$slot';

  /// The tabs of one page's own first level, in the order that page pages
  /// through them. Instances are stable for the same reason [tabRoutes] is.
  late final innerRoutes = <int, List<PageRouteInfo>>{
    for (final pane in panes)
      pane: [
        for (final slot in slotSets[pane]!)
          NamedRoute(slotRouteName(pane, slot)),
      ],
  };

  /// One stable listener per page -- a router keeps holding the closure it was
  /// handed, so a fresh one on every rebuild would leave the old ones attached.
  late final innerChanged = <int, VoidCallback>{
    for (final pane in panes) pane: () => _onInnerTabChanged(pane),
  };

  @override
  void setState(VoidCallback fn) {
    super.setState(fn);
    viewRev.value++;
  }

  /// The scroll, focus and query of the page currently on screen. Everything
  /// that still has to speak about "this page" reads through these, and every
  /// widget that renders a page passes its own pane index instead. The list
  /// itself belongs to a first-level page, so it is read through the record.
  ScrollController get scroll => scrollOf(feed);
  String get query => queryOf(destination);
  String get sort => sortFor(destination, slotOfPane(destination));
  @override
  void initState() {
    super.initState();
    final runtime = widget.runtime;
    _lastSourceIdentity = _sourceIdentity;
    _activeKey = feedKey;
    feedCache = runtime is LibraryCacheRuntime
        ? runtime.libraryCache
        : LibraryCache();
    lastSort = sort;
    lastCatalog = runtime.catalog;
    if (runtime is ConfigurableRuntime) {
      sortEvents = runtime.settingsChanges.listen((value) {
        if (!mounted) return;
        final clientChanged = !identical(lastCatalog, runtime.catalog);
        final sourcesChanged = _sourceIdentity != _lastSourceIdentity;
        if (value.catalogSort == lastSort &&
            !clientChanged &&
            !sourcesChanged) {
          return;
        }
        lastCatalog = runtime.catalog;
        lastSort = value.catalogSort;
        _lastSourceIdentity = _sourceIdentity;
        settingsChanged = true;
        // The active page reloads; the other one reloads when it is entered.
        // Source changes also alter search results, unlike a catalog sort.
        if (!mineOpen && !rankOpen && (query.isEmpty || sourcesChanged)) {
          _switchFeed();
          unawaited(_reload(feed, refreshThemes: false));
        }
      });
    }
    for (final pane in panes) {
      paneFocus[pane]!.addListener(() => _onSearchFocus(pane));
      paneSearch[pane]!.addListener(() => _onSearchText(pane));
    }
    _watchLibrary = personalLibraryFor(runtime);
    _watchLibrary.addListener(_watchLibraryChanged);
    unawaited(_watchLibrary.load().catchError((Object _) {}));
    catalogThemeHandoff.genre = genre;
    catalogThemeHandoff.addListener(_applyThemeAsk);
    unawaited(router.replaceAll([const NamedRoute('CatalogShell')]));
    // 启动这一次必须问到网络上：磁盘快照只负责第一帧不空白，它存的是上一次启动
    // 那一窗的行，而 <30 秒的免刷新会把它们原样再端一次。上游对同样的请求回同样
    // 的行，所以跳过这一问就是「每次启动看到同样的数据」。
    _reload(feed, force: true);
  }

  @override
  void dispose() {
    for (final entry in feeds.entries) {
      entry.value.revision++;
      entry.value.scope.cancel();
    }
    suggestionsEntry?.remove();
    suggestionsEntry = null;
    peekHide?.cancel();
    _suggestionFocusSuppression?.cancel();
    peekEntry?.remove();
    peekEntry = null;
    sortChipFocus.dispose();
    filterChipFocus.dispose();
    for (final bucket in themesByGenre.values) {
      bucket.revision++;
      bucket.scope.cancel();
    }
    unawaited(sortEvents?.cancel());
    catalogThemeHandoff.removeListener(_applyThemeAsk);
    _ranking?.removeListener(_applyRankDrill);
    _ranking?.removeListener(_onRankingFeed);
    _ranking?.dispose();
    for (final timer in feedFilterTimer.values) {
      timer?.cancel();
    }
    tabs?.removeListener(_onTabChanged);
    for (final pane in panes) {
      innerTabs[pane]?.removeListener(innerChanged[pane]!);
      for (final controller in levelScroll[pane]!.values) {
        controller.dispose();
      }
    }
    for (final pane in panes) {
      paneSearch[pane]!.dispose();
      paneFocus[pane]!.dispose();
    }
    for (final controller in feedScroll.values) {
      controller.dispose();
    }
    for (final controller in rowScroll.values) {
      controller.dispose();
    }
    _watchLibrary.removeListener(_watchLibraryChanged);
    router.dispose();
    viewRev.dispose();
    super.dispose();
  }

  Future<CatalogPage> _page(_ThemeFeed feed, {String? next}) =>
      feed.scope.run(() => _requestPage(feed, next: next));

  Future<CatalogPage> _requestPage(_ThemeFeed feed, {String? next}) {
    // Asked of the record's own key: three first-level pages can be alive at
    // once, so the shell's current choice is not necessarily the one fetching.
    final params = paramsOf(feed.key);
    final text = params['query'] as String;
    if (text.isNotEmpty) {
      return widget.runtime.catalog.search(text, cursor: next);
    }
    final genre = params['genre'] as String;
    final sort = params['sort'] as String;
    // 题材 is the second level of both pages, so a theme picked on either one
    // narrows the rows the same way -- `browse` really does take
    // `category_dim_theme` (hongguo_api's `_selection`).
    final theme = params['theme'] as String?;
    // The second dimension of that row is only carried by a catalog that reads
    // the whole `selector_rows` panel. With nothing picked there is nothing to
    // carry, and the request stays the one this app has always made.
    final extra = _dimsOfKey(feed.key);
    final catalog = widget.runtime.catalog;
    if (extra.isEmpty || catalog is! FilteredCatalogRepository) {
      return catalog.browse(
        genre: genre,
        sort: sort,
        theme: theme,
        cursor: next,
        seen: next == null ? [] : feed.items.map((d) => d.id).toList(),
      );
    }
    return catalog.browseFiltered(
      CatalogQuery(
        genre: genre,
        sort: sort,
        dims: {
          if (theme != null) categoryThemeKey: [theme],
          ...extra,
        },
        cursor: next,
        seen: next == null ? [] : feed.items.map((d) => d.id).toList(),
      ),
    );
  }

  /// Ask for the next page of one record once it has been laid out. The set
  /// holds the record, not the page index: inside one page there are three
  /// first-level lists, and each of them can be near its own end.
  void _scheduleMore(_ThemeFeed feed) {
    if (autoScheduled.contains(feed) || !mounted) return;
    autoScheduled.add(feed);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      autoScheduled.remove(feed);
      if (mounted) _nearEnd(feed);
    });
  }

  /// Only the list that is actually on screen pages itself: a record belonging
  /// to a first-level page that has been swiped away from, to a theme that is
  /// not the one being read, or to the other page of the shell, is asked to stay
  /// where it is.
  void _nearEnd(_ThemeFeed feed) {
    if (!isOnScreen(feed) ||
        suggestionsPane != null ||
        !settingsFor(widget.runtime).autoLoadMore) {
      return;
    }
    final controller = scrollOf(feed);
    if (feed.loading ||
        feed.refreshing ||
        feed.loadingMore ||
        feed.autoPaused ||
        feed.error != null ||
        feed.cursor == null ||
        !controller.hasClients) {
      return;
    }
    if (controller.position.extentAfter < 600) {
      _more(feed: feed, automatic: true);
    }
  }

  /// Whether the list this record owns is the one on screen -- a theme laid out
  /// next to it during a swipe has its own offset and must not fold the band of
  /// a page the viewer is not looking at.
  bool isOnScreen(_ThemeFeed feed) =>
      identical(feeds[feed.key], feed) &&
      feed.pane == destination &&
      feed.key == feedKeyOf(feed.pane);

  /// Driven by the on-screen list, so the fold follows the scroll instead of a
  /// tap: whatever the viewer does to the rows -- a fling, a pull-to-refresh, a
  /// swipe back to a page left deep -- is the same question answered from the
  /// same offset. 榜单 收展契约: down folds the whole band, up unfolds it wherever
  /// the viewer stands -- the filter band is a flick away mid-list, not a scroll
  /// back to the top.
  void _trackCollapse(_ThemeFeed feed) {
    if (!isOnScreen(feed) || mineOpen || rankOpen) return;
    final controller = feedScroll[feed.key];
    if (controller == null || !controller.hasClients) return;
    final offset = controller.offset;
    final last = _lastFoldOffset.putIfAbsent(feed.key, () => 0);
    _lastFoldOffset[feed.key] = offset;
    final collapsed = bandCollapsed[feed.pane] ?? false;
    if (!collapsed && offset > last && offset > _collapseAfter) {
      setState(() => bandCollapsed[feed.pane] = true);
    } else if (collapsed && (offset < last || offset <= _collapseBefore)) {
      setState(() => bandCollapsed[feed.pane] = false);
    }
  }

  /// Loads one feed from the first page. The record is captured rather than
  /// looked up again, so a late response can only ever land in the feed that
  /// asked for it.
  Future<void> _reload(
    _ThemeFeed feed, {
    bool refreshThemes = true,
    bool preserveContent = false,
    bool preserveScroll = false,
    bool force = false,
  }) async {
    feedFilterTimer[feed.key]?.cancel();
    feed.scope.cancel();
    feed.scope = CatalogRequestScope();
    final current = ++feed.revision;
    final key = feed.key, controller = scrollOf(feed);
    final params = paramsOf(key);
    setState(() {
      feed.loading = !preserveContent || feed.items.isEmpty;
      feed.refreshing = true;
      feed.refreshError = null;
      feed.cachedAt = null;
      feed.loadingMore = false;
      feed.autoPaused = false;
      feed.emptyPages = 0;
      feed.error = null;
      if (!preserveContent) feed.items.clear();
      feed.cursor = null;
    });
    if (!preserveScroll && controller.hasClients) controller.jumpTo(0);
    // Each type asks for its own children once. A bucket already filled, still
    // loading, or failed with a retry chip on it is left alone -- and because
    // the flight belongs to the type and not to the rail, a page left behind
    // with an older type can no longer cancel the one every 分类 is waiting on.
    if (refreshThemes && (params['query'] as String).isEmpty) {
      final bucket = themesOf(params['genre'] as String);
      if (bucket.values.isEmpty && bucket.error == null && !bucket.loading) {
        unawaited(_loadThemes(params['genre'] as String));
      }
    }
    final cached = await feedCache.readFeed(key);
    if (!mounted || current != feed.revision) return;
    if (cached != null) {
      setState(() {
        feed.items
          ..clear()
          ..addAll(cached.page.items);
        feed.cursor = cached.page.nextCursor;
        feed.firstPage = cached.page;
        feed.cachedAt = cached.updated;
        feed.loading = false;
      });
      final age = feedCache.now().difference(cached.updated);
      // 搜索是「用户刚刚问的这个词」，30 秒内的磁盘快照不能代替一次新请求：
      // 若上次命中恰是上游暂时空包，快照里的空列表会让下一次搜索直接显示
      // 「无结果」。目录浏览仍走原快捷路径。
      final isSearch = (params['query'] as String).isNotEmpty;
      if (!force &&
          !isSearch &&
          !age.isNegative &&
          age < const Duration(seconds: 30)) {
        setState(() => feed.refreshing = false);
        feed.visited = true;
        _scheduleMore(feed);
        return;
      }
    }
    try {
      final resume = _resumeCursor(key, cached);
      var page = resume == null
          ? await _page(feed)
          : await _page(feed, next: resume);
      // 续位那一发被 `seen` 清空了（内容池缩短，或上游把看过的又发一遍）就退回顶端
      // 再问一次：顶端是最新内容，比给客户看一个空页诚实。
      if (resume != null &&
          page.items.isEmpty &&
          mounted &&
          current == feed.revision) {
        page = await _page(feed);
      }
      if (!mounted || current != feed.revision) return;
      final seen = <String>{};
      setState(() {
        feed.items
          ..clear()
          ..addAll(page.items.where((d) => seen.add(d.id)));
        feed.cursor = page.nextCursor;
        feed.firstPage = page;
        feed.loading = false;
        feed.refreshing = false;
        feed.cachedAt = null;
      });
      feed.visited = true;
      // 这一档答上了，就不再欠它一次回滚。
      if (_askedSort(feed)) paneSortRollback.remove(feed.pane);
      await _saveSnapshot(feed, key, current);
      _scheduleMore(feed);
    } catch (e) {
      if (mounted && current == feed.revision) {
        setState(() {
          if (cached != null || feed.items.isNotEmpty) {
            feed.refreshError = cached != null
                ? '网络刷新失败，正在显示本地缓存。'
                : '网络刷新失败，仍显示上次结果。';
            feed.autoPaused = true;
          } else {
            feed.error = e;
          }
          feed.refreshing = false;
          feed.loading = false;
        });
        if (_askedSort(feed)) _rollBackSort(feed);
      }
    }
  }

  /// 多久之内还愿意「接着上次的位置往下走」。上游把同一个请求回成同一页，所以换
  /// 内容只能换 `offset`；而这一列按 `online_time` 排，顶端就是最新的一批，走太远
  /// 就把新的看不见。90 行（约 5 屏）之内接着走，越过它下一次直接回顶端。
  static const _maxResumeRows = 90;

  /// The offset a fresh ask of this feed starts at: where the previous session
  /// left off, so a relaunch answers with rows the viewer has not been shown.
  /// A search list has no such position, and an absent, zero or over-far cursor
  /// means the walk is over — the next ask goes back to the head, where the
  /// newest 内容 lives.
  String? _resumeCursor(String key, FeedSnapshot? cached) {
    if ((paramsOf(key)['query'] as String).isNotEmpty) return null;
    final at = int.tryParse(cached?.page.nextCursor ?? '');
    if (at == null || at <= 0 || at > _maxResumeRows) return null;
    return '$at';
  }

  /// Whether the request this record made is the 档 the L3 control now reads
  /// back -- the one flight a failed sort owes a rollback for, and the only one
  /// that can prove the 档 answered.
  bool _askedSort(_ThemeFeed feed) =>
      paramsOf(feed.key)['sort'] == paneSort[feed.pane];

  /// The 档 the viewer picked never answered, so the chip goes back to the one
  /// that did. Nothing is asked for again: the rows of that 档 are still the ones
  /// on screen (the switch seeded them and this request added none), so the
  /// label and the list agree again on their own.
  void _rollBackSort(_ThemeFeed feed) {
    final pane = feed.pane;
    final back = paneSortRollback.remove(pane);
    if (back == null || paneSort[pane] == back) return;
    setState(() => paneSort[pane] = back);
    _switchFeed(keepAlive: true, refresh: false);
  }

  /// Refreshes a feed the viewer already has on screen: only its head is
  /// re-requested, and the rows plus the cursor that produced them stay put
  /// unless the first page itself changed.
  Future<void> _refreshKept(_ThemeFeed feed) async {
    feedFilterTimer[feed.key]?.cancel();
    final current = ++feed.revision;
    // A refresh supersedes whatever page was on its way: that response is
    // dropped by the revision check in `_more`, so the flag has to be cleared
    // here or the footer keeps spinning for a request that already stopped
    // existing and paging stays blocked.
    setState(() {
      feed.refreshing = true;
      feed.loadingMore = false;
      feed.refreshError = null;
      feed.error = null;
    });
    try {
      final page = await _page(feed);
      if (!mounted || current != feed.revision) return;
      final head = feed.firstPage;
      final unchanged =
          head != null &&
          head.items.length == page.items.length &&
          List.generate(
            page.items.length,
            (i) => head.items[i].id == page.items[i].id,
          ).every((same) => same);
      setState(() {
        if (unchanged) {
          if (feed.items.length == page.items.length) {
            feed.cursor = page.nextCursor;
          }
        } else {
          final oldHead = head?.items.map((d) => d.id).toSet() ?? <String>{};
          final tail = feed.items
              .where((d) => !oldHead.contains(d.id))
              .toList();
          final ids = page.items.map((d) => d.id).toSet();
          feed.items
            ..clear()
            ..addAll(page.items)
            ..addAll(tail.where((d) => ids.add(d.id)));
          feed.cursor = page.nextCursor;
          feed.emptyPages = 0;
        }
        feed.firstPage = page;
        feed.loading = false;
        feed.refreshing = false;
        feed.cachedAt = null;
      });
      await _saveSnapshot(feed, feed.key, current);
      _scheduleMore(feed);
    } catch (_) {
      if (mounted && current == feed.revision) {
        setState(() {
          feed.refreshError = '网络刷新失败，仍显示上次结果。';
          feed.autoPaused = true;
          feed.refreshing = false;
          feed.loading = false;
        });
      }
    }
  }

  Future<void> _saveSnapshot(_ThemeFeed feed, String key, int current) async {
    // 搜索的空结果常是上游暂时抖动，不是「这个词永远没有剧」。写进 7 天
    // 快照后，下一次同样的搜索会先画出空列表，观感就是「第二次搜不到」。
    if ((paramsOf(key)['query'] as String).isNotEmpty && feed.items.isEmpty) {
      return;
    }
    final page = CatalogPage(List.of(feed.items), nextCursor: feed.cursor);
    try {
      await feedCache.writeFeed(key, page);
    } catch (_) {
      if (mounted && current == feed.revision) {
        setState(() => feed.refreshError = '内容已更新，但本地缓存保存失败。');
      }
    }
  }

  /// The next page of one record's own feed. The record is passed in rather
  /// than looked up from the screen: a footer button belongs to the list that
  /// painted it, and appending its second page to whichever list happens to be
  /// visible is exactly what the per-record feed layer exists to prevent.
  Future<void> _more({required _ThemeFeed feed, bool automatic = false}) async {
    if (feed.cursor == null ||
        feed.loadingMore ||
        feed.loading ||
        feed.refreshing ||
        (automatic && feed.autoPaused)) {
      return;
    }
    final current = feed.revision, requested = feed.cursor!, key = feed.key;
    setState(() {
      feed.loadingMore = true;
      feed.autoPaused = false;
      feed.error = null;
    });
    try {
      final page = await _page(feed, next: requested);
      if (!mounted || current != feed.revision) return;
      final seen = feed.items.map((d) => d.id).toSet(), fresh = <Drama>[];
      for (final drama in page.items) {
        if (seen.add(drama.id)) fresh.add(drama);
      }
      setState(() {
        feed.items.addAll(fresh);
        feed.loadingMore = false;
        feed.emptyPages = fresh.isEmpty ? feed.emptyPages + 1 : 0;
        if (page.nextCursor == requested) {
          feed.autoPaused = true;
          feed.error = '分页暂未推进，请稍后重试或刷新。';
        } else {
          feed.cursor = page.nextCursor;
        }
        if (feed.emptyPages >= 3 && feed.cursor != null) {
          feed.autoPaused = true;
          feed.error = '暂时没有更多新内容，可手动重试。';
        }
      });
      await _saveSnapshot(feed, key, current);
      _scheduleMore(feed);
    } catch (e) {
      if (mounted && current == feed.revision) {
        setState(() {
          feed.error = e;
          feed.loadingMore = false;
          feed.autoPaused = true;
        });
      }
    }
  }

  /// How long a switch waits before it touches the network. Rapid taps along the
  /// theme rail therefore cost one request for the theme finally stayed on.
  static const _switchWait = Duration(milliseconds: 220);

  /// Leaving a feed stops its requests but keeps its rows; entering one paints
  /// what it already holds before anything is fetched, which is what makes a
  /// theme the viewer already opened come back exactly as it was left.
  void _switchFeed({
    bool keepAlive = false,
    bool seed = false,
    bool refresh = true,
  }) {
    final key = feedKey;
    _ThemeFeed? outgoing;
    if (key != _activeKey) {
      outgoing = feeds[_activeKey];
      if (outgoing != null) {
        // Where the page being left had got to is read from the record's own
        // controller: during a swipe the destination has already moved, so the
        // page going out is not the one the active list belongs to.
        final leaving = scrollOf(outgoing);
        if (leaving.hasClients) outgoing.scroll = leaving.offset;
        outgoing.revision++;
        outgoing.scope.cancel();
        outgoing.scope = CatalogRequestScope();
        outgoing.loading = false;
        outgoing.loadingMore = false;
        outgoing.refreshing = false;
        // A page left before any of its rows landed is still empty and still
        // off screen; only the level it belongs to can ask for it again.
        outgoing.left = !outgoing.visited;
      }
      _activeKey = key;
      // 换的是眼前这份列表，那预览卡说的就不是它了。
      _closePeek();
    }
    final incoming = feed;
    feedFilterTimer[incoming.key]?.cancel();
    if (!keepAlive) {
      // A filter change keeps the previous rows on screen while the new query
      // is in flight; a theme switch never shows another theme's rows.
      if (seed &&
          !incoming.visited &&
          outgoing != null &&
          outgoing.items.isNotEmpty) {
        final seedFrom = outgoing;
        setState(() {
          incoming.items.addAll(seedFrom.items);
          incoming.loading = false;
          incoming.autoPaused = true;
        });
      }
      if (scroll.hasClients) scroll.jumpTo(0);
      return;
    }
    if (incoming.visited) {
      _restoreScroll(incoming, incoming.scroll);
      // 深跳恢复同理：回到这一页时选中的题材可能停在一行被别的类型停车的地方，
      // 不在视口里就把它居中带回来。
      _centerSelectedChip(incoming.pane, incoming.slot, onlyIfHidden: true);
      // Coming back from 我的 only restores the view; the rows and their cursor
      // are already the ones the viewer left.
      if (!refresh) return;
      feedFilterTimer[incoming.key] = Timer(_switchWait, () {
        // "Still the feed this page would ask for" is asked of the record's
        // own first-level page: the viewer may have swiped on while this was
        // waiting, and the page being left still gets the refresh it was
        // entered for.
        if (mounted && feedKeyAt(incoming.pane, incoming.slot) == key) {
          unawaited(_refreshKept(incoming));
        }
      });
      return;
    }
    setState(() {
      incoming.loading = true;
      // Entered again, so the request it was left without is owed to it now.
      incoming.left = false;
    });
    if (scroll.hasClients) scroll.jumpTo(0);
    final bucket = themesOf(incoming.slot);
    if (bucket.values.isEmpty && bucket.error == null && !bucket.loading) {
      // A rail that has not been given its parent's children is filled by the
      // page that shows it -- on either tab, since 题材 is the shared 二级. A load
      // already in flight is left alone: starting a second one for the same type
      // cancels the first and then joins its cancellation, which the viewer
      // would read as 题材加载失败. A failed load is left alone for the same
      // reason: the retry chip is the way back, not a silent re-request.
      unawaited(_loadThemes(incoming.slot));
    }
    feedFilterTimer[incoming.key] = Timer(_switchWait, () {
      if (mounted && feedKeyAt(incoming.pane, incoming.slot) == key) {
        unawaited(_reload(incoming, refreshThemes: false));
      }
    });
  }

  /// Put a kept-alive feed back at the offset it was left at. A jump is clamped
  /// by what is laid out at the moment it is asked for, and while the feed being
  /// left is still on screen that can be far shorter than the offset being
  /// restored -- so the same jump is repeated once the incoming rows have been
  /// laid out, which is what makes a theme come back where it was left.
  void _restoreScroll(_ThemeFeed target, double offset) {
    final controller = scrollOf(target);
    void jump() {
      if (!controller.hasClients) return;
      controller.jumpTo(offset.clamp(0, controller.position.maxScrollExtent));
    }

    jump();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) jump();
    });
  }

  /// A search field can remain laid out in an Offstage pane. Focus and text
  /// events from that pane must not reopen a layer over 我的/榜单 or another tab.
  bool _searchPaneAvailable(int pane) {
    if (!mounted || _catalogLayerOpen || pane != destination) return false;
    final context = paneField[pane]!.currentContext;
    if (context == null || !context.mounted) return false;
    final field = context.findRenderObject();
    return field is RenderBox && field.attached && field.hasSize;
  }

  void _suppressSuggestionReopen(int pane, {bool closeReopened = false}) {
    _suggestionFocusSuppression?.cancel();
    _suppressSuggestionFocusPane = pane;
    _suggestionFocusSuppression = Timer(const Duration(milliseconds: 100), () {
      if (_suppressSuggestionFocusPane == pane) {
        _suppressSuggestionFocusPane = null;
        if (closeReopened &&
            mounted &&
            suggestionsPane == pane &&
            !_catalogLayerOpen &&
            paneFocus[pane]!.hasFocus) {
          _closeSuggestions(restoreFocus: false, preserveFocus: true);
        }
      }
    });
  }

  void _restoreFocus(
    FocusNode? node, {
    bool suppressSuggestions = false,
    bool closeReopenedSuggestions = false,
  }) {
    if (node == null || node.context?.mounted != true) return;
    if (suppressSuggestions && identical(node, paneFocus[destination])) {
      _suppressSuggestionReopen(
        destination,
        closeReopened: closeReopenedSuggestions,
      );
    }
    if (!node.hasFocus) node.requestFocus();
  }

  void _onSearchFocus(int pane) {
    if (!_searchPaneAvailable(pane)) return;
    if (paneFocus[pane]!.hasFocus) {
      if (_suppressSuggestionFocusPane == pane) {
        return;
      }
      _openSuggestions(pane);
    } else if (suggestionsPane == pane) {
      _closeSuggestions(restoreFocus: false);
    }
  }

  void _onSearchText(int pane) {
    if (_searchPaneAvailable(pane) && paneFocus[pane]!.hasFocus) {
      _openSuggestions(pane);
    }
  }

  void _openSuggestions(int pane) {
    if (!_searchPaneAvailable(pane)) return;
    final opening = suggestionsEntry == null;
    final store = searchHistoryFor(widget.runtime);
    final text = paneSearch[pane]!.text;
    setState(() {
      suggestionsPane = pane;
      historyRows = store.matching(text);
      suggestionAnchor = _anchoredSearchRect(pane);
    });
    if (suggestionAnchor == null) {
      _closeSuggestions();
      return;
    }
    if (opening) _suggestionsOrder = _nextOverlayOrder();
    _showSuggestions();
    unawaited(_loadHistory(store, pane));
    // Recommendations only answer a blank field; a typed term already has the
    // results grid below it.
    if (text.isNotEmpty || suggestionsLoading) return;
    if (suggestionsGenre == genre && suggestionRows.isNotEmpty) return;
    unawaited(_loadSuggestions());
  }

  /// A fresh session holds nothing in memory yet, so the panel has to read what
  /// the last one left on disk. A damaged history file only costs the history
  /// rows, never the focus event. The overlay instance, pane and exact text are
  /// captured together: a late read may update only that same open question.
  Future<void> _loadHistory(SearchHistory store, int pane) async {
    final text = paneSearch[pane]!.text;
    final query = queryOf(pane);
    final entry = suggestionsEntry;
    try {
      await store.load();
    } on Object catch (_) {
      return;
    }
    if (!mounted ||
        entry == null ||
        !identical(suggestionsEntry, entry) ||
        !_searchPaneAvailable(pane) ||
        suggestionsPane != pane ||
        paneSearch[pane]!.text != text ||
        queryOf(pane) != query) {
      return;
    }
    final hits = store.matching(text);
    if (hits.isEmpty) return;
    setState(() => historyRows = hits);
    entry.markNeedsBuild();
  }

  /// The panel lives in the overlay because a box only receives taps inside its
  /// own size, and the dropdown has to reach above the filter row.
  void _showSuggestions() {
    final entry = suggestionsEntry;
    if (entry == null) {
      suggestionsEntry = OverlayEntry(builder: _suggestionOverlay);
      Overlay.of(context).insert(suggestionsEntry!);
    } else {
      entry.markNeedsBuild();
    }
  }

  Rect? _anchoredSearchRect(int pane) {
    final context = paneField[pane]!.currentContext;
    final field = context?.findRenderObject();
    final overlay = Overlay.of(this.context).context.findRenderObject();
    if (field is! RenderBox ||
        !field.attached ||
        !field.hasSize ||
        overlay is! RenderBox ||
        !overlay.attached ||
        !overlay.hasSize) {
      return null;
    }
    final origin = overlay.globalToLocal(field.localToGlobal(Offset.zero));
    return Rect.fromLTWH(
      origin.dx,
      origin.dy + field.size.height + 4,
      field.size.width,
      0,
    );
  }

  Future<void> _loadSuggestions() async {
    final pane = suggestionsPane;
    if (pane == null) return;
    final requestedGenre = genre;
    final text = paneSearch[pane]!.text;
    final query = queryOf(pane);
    final entry = suggestionsEntry;
    final ticket = ++suggestionsRevision;
    _activeSuggestionTicket = ticket;
    suggestionsLoading = true;
    final rows = await suggester.load(widget.runtime.catalog, genre: genre);
    if (!mounted ||
        ticket != suggestionsRevision ||
        ticket != _activeSuggestionTicket) {
      return;
    }
    _activeSuggestionTicket = 0;
    suggestionsLoading = false;
    // A board answer belongs to the blank field that asked for it. Closing the
    // panel, typing, turning a page or covering the catalog invalidates it even
    // when the suggestion service itself still has the rows cached.
    if (!_searchPaneAvailable(pane) ||
        suggestionsPane != pane ||
        entry == null ||
        !identical(suggestionsEntry, entry) ||
        requestedGenre != genre ||
        paneSearch[pane]!.text != text ||
        queryOf(pane) != query) {
      return;
    }
    setState(() {
      suggestionRows = rows;
      suggestionsGenre = requestedGenre;
    });
    if (rows.isEmpty && historyRows.isEmpty) {
      // Nothing to offer: leave the caret in the field instead of painting an
      // empty card over the feed.
      _closeSuggestions();
      return;
    }
    suggestionsEntry?.markNeedsBuild();
  }

  void _closeSuggestions({
    bool restoreFocus = true,
    bool preserveFocus = false,
  }) {
    suggestionsRevision++;
    _activeSuggestionTicket = 0;
    _suggestionsOrder = 0;
    suggestionsLoading = false;
    suggestionsEntry?.remove();
    suggestionsEntry = null;
    final pane = suggestionsPane;
    if (pane == null) return;
    if (mounted) {
      setState(() {
        suggestionsPane = null;
        suggestionAnchor = null;
      });
    }
    if (!preserveFocus && paneFocus[pane]!.hasFocus) {
      paneFocus[pane]!.unfocus();
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (restoreFocus &&
          mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          !_catalogLayerOpen &&
          !_sortMenuOpen &&
          pane == destination) {
        _suppressSuggestionReopen(pane);
        paneFocus[pane]!.requestFocus();
      }
    });
  }

  /// Escape and Back dismiss one logical layer. Opening another destination is
  /// different: that navigation intentionally clears every catalog layer first.
  void _closeOverlays({bool all = false}) {
    if (all) {
      _closeCatalogLayer();
      _closeSuggestions(restoreFocus: false);
      _closeSortMenu();
      _closePeek();
      return;
    }
    final layers = <String, int>{
      if (_catalogLayerOpen) 'catalog': _catalogLayerOrder,
      if (suggestionsPane != null) 'suggestions': _suggestionsOrder,
      if (_sortMenuOpen) 'sort': _sortOrder,
      if (peekEntry != null) 'peek': _peekOrder,
    };
    if (layers.isEmpty) return;
    final top = layers.entries.reduce((a, b) => a.value >= b.value ? a : b).key;
    switch (top) {
      case 'catalog':
        _closeCatalogLayer();
      case 'suggestions':
        _closeSuggestions();
      case 'sort':
        _closeSortMenu();
      case 'peek':
        _closePeek();
    }
  }

  /// 我的/榜单/推荐（桌面 overlay 形态）cover the catalog instead of replacing
  /// it. Closing either one restores the kept-alive feed and refreshes it only
  /// when settings changed.
  bool _closeCatalogLayer({bool restoreFocus = true}) {
    if (!_catalogLayerOpen) return false;
    final returnFocus = _catalogReturnFocus;
    _catalogReturnFocus = null;
    setState(() {
      mineOpen = false;
      rankOpen = false;
      feedOpen = false;
      _catalogLayerOrder = 0;
    });
    _switchFeed(keepAlive: true, refresh: settingsChanged);
    settingsChanged = false;
    _scheduleMore(feed);
    if (restoreFocus) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted &&
            ModalRoute.of(context)?.isCurrent == true &&
            !_catalogLayerOpen) {
          _restoreFocus(
            returnFocus,
            suppressSuggestions: true,
            closeReopenedSuggestions: true,
          );
        }
      });
    }
    return true;
  }

  /// 排序下拉是唯一一枚 hover 就会开的层，所以「关它」有一半的时候后面没有人。焦点
  /// 只在那一层真的开着时才需要归还——还错的焦点比不还更难读。
  void _closeSortMenu() {
    final menu = sortMenuKey.currentState;
    if (menu == null || !menu.isOpen) return;
    _sortOrder = 0;
    menu.close();
  }

  /// A single-key shortcut must not eat a letter the viewer is typing.
  VoidCallback _hotkey(VoidCallback action) => () {
    if (paneFocus.values.any((node) => node.hasFocus)) return;
    action();
  };

  void _pickHistory(String value) {
    final pane = suggestionsPane ?? destination;
    paneSearch[pane]!.text = value;
    _search(pane);
  }

  Future<void> _removeHistory(String value) async {
    final store = searchHistoryFor(widget.runtime);
    final pane = suggestionsPane;
    final entry = suggestionsEntry;
    final text = paneSearch[pane ?? destination]!.text;
    await store.remove(value);
    final query = queryOf(pane ?? destination);
    if (!mounted ||
        pane == null ||
        entry == null ||
        !identical(suggestionsEntry, entry) ||
        !_searchPaneAvailable(pane) ||
        suggestionsPane != pane ||
        paneSearch[pane]!.text != text ||
        queryOf(pane) != query) {
      return;
    }
    setState(() => historyRows = store.matching(text));
    if (historyRows.isEmpty && suggestionRows.isEmpty) {
      _closeSuggestions();
      return;
    }
    entry.markNeedsBuild();
  }

  void _openSuggestion(Suggestion row) {
    _closeSuggestions(restoreFocus: false);
    pushAppPage<void>(
      context,
      AppScreen.detail,
      (_) => DetailPage(runtime: widget.runtime, initial: row.drama),
    );
  }

  /// A search belongs to the page it was typed on: 发现 and 分类 keep their own
  /// term, so swiping back does not hand a title over to the other filter tree.
  void _search(int pane) {
    _closeSuggestions();
    final text = paneSearch[pane]!.text.trim();
    setState(() => paneQuery[pane] = text);
    if (text.isNotEmpty) {
      unawaited(searchHistoryFor(widget.runtime).record(text));
    }
    if (pane == destination) {
      _switchFeed();
      _reload(feed, refreshThemes: false);
    } else {
      unawaited(_reload(feedOf(pane), refreshThemes: false));
    }
  }

  /// The pages are switched through the tabs router, never by writing
  /// [destination]: that would let a swipe and a tap disagree about what is on
  /// screen, and [destination] is only ever refreshed from the router itself.
  /// 榜单 and 我的 are not router pages, so a tap on either is a layer over
  /// whichever catalog page the router is on -- and a tap back on 发现 or 分类 is
  /// that layer coming off.
  /// Tab 0「推荐」在移动端（compact）的沉浸式竖屏 feed：独立路由，不占用
  /// catalog 的横滑 pane，也不改 [destination]——这样从 feed 返回时，下面
  /// 两页的 rows 和滚动位置都还在。桌面侧栏布局不走这里（[_openFeedOverlay]
  /// 覆盖层形态，左 rail 常驻）。横滑越界传进来的 index 0/1 仍指向 catalog
  /// pane，由 [_onNestedScroll] 直接调 [tabs].setActiveIndex，不走 tab 点击。
  Future<void> _openImmersiveFeed() async {
    await pushAppPage<void>(
      context,
      AppScreen.immersiveFeed,
      (_) => ImmersiveFeedPage(runtime: widget.runtime),
    );
    if (mounted) _scheduleMore(feed);
  }

  /// 点击导航目的地（[index] 是 tab 位置：0 推荐 / 1 剧场 / 2 榜单 / 3 我的）。
  void _selectTab(int index) {
    if (index == 0) {
      if (compact) {
        // 移动端（compact）：全屏沉浸路由，符合 mobile-research §3 的全屏 feed。
        // 窗口缩窄后 overlay 形态若残留，先复位再走路由，避免两份 feed 并存。
        if (feedOpen) setState(() => feedOpen = false);
        unawaited(_openImmersiveFeed());
      } else {
        // 桌面侧栏布局：feed 是内容区覆盖层（pc-research：左 rail 常驻），
        // 侧栏不被盖住，点其他目的地直接切走。全屏路由会把 rail 盖住，
        // 观众就回不来了（v0.3.40 缺陷，见 pc-recommended-overlay-fix.md）。
        _openFeedOverlay();
      }
      return;
    }
    if (index == 2) {
      _openRanking();
      return;
    }
    if (index == 3) {
      _openMine();
      return;
    }
    // index 1「剧场」：回到 catalog 的首个 pane（发现页）。从 overlay 或 feed
    // 返回时保留 rows 与 cursor。
    final wasOverlay = _closeCatalogLayer();
    const catalogPane = 0;
    if (!wasOverlay && destination == catalogPane) return;
    tabs?.setActiveIndex(catalogPane);
    if (wasOverlay) _scheduleMore(feed);
  }

  /// 桌面端「推荐」：沉浸 feed 覆盖内容区，与 我的/榜单 同构。侧栏保持可见，
  /// 切换目的地由 [_closeCatalogLayer] 统一关层并恢复 catalog feed；Esc/Back
  /// 经 [_closeOverlays] 关最上层。feed 的加载与状态由页面自身持有。
  void _openFeedOverlay() {
    if (feedOpen) return;
    final returnFocus = _catalogLayerOpen
        ? _catalogReturnFocus
        : FocusManager.instance.primaryFocus;
    _closeOverlays(all: true);
    _catalogReturnFocus = returnFocus;
    final active = scrollOf(feed);
    if (active.hasClients) feed.scroll = active.offset;
    _catalogLayerOrder = _nextOverlayOrder();
    setState(() {
      feedOpen = true;
      mineOpen = false;
      rankOpen = false;
    });
    FocusManager.instance.primaryFocus?.unfocus();
  }

  void _openMine() {
    if (mineOpen) return;
    final returnFocus = _catalogLayerOpen
        ? _catalogReturnFocus
        : FocusManager.instance.primaryFocus;
    _closeOverlays(all: true);
    _catalogReturnFocus = returnFocus;
    final active = scrollOf(feed);
    if (active.hasClients) feed.scroll = active.offset;
    _catalogLayerOrder = _nextOverlayOrder();
    setState(() {
      mineOpen = true;
      rankOpen = false;
    });
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// 榜单 reads a different endpoint and a different shape of answer from the
  /// catalog pages, so it gets its own controller -- and the page it hands to
  /// the layer asks that controller for whatever it was left on, instead of
  /// starting over.
  void _openRanking() {
    if (rankOpen) return;
    final returnFocus = _catalogLayerOpen
        ? _catalogReturnFocus
        : FocusManager.instance.primaryFocus;
    _closeOverlays(all: true);
    _catalogReturnFocus = returnFocus;
    final active = scrollOf(feed);
    if (active.hasClients) feed.scroll = active.offset;
    _catalogLayerOrder = _nextOverlayOrder();
    setState(() {
      rankOpen = true;
      mineOpen = false;
    });
    FocusManager.instance.primaryFocus?.unfocus();
  }

  /// Called by the tabs router -- a settled swipe, or a tap that went through
  /// [_selectTab]. The feed layer keeps every page's rows, so entering a page
  /// shows what it already holds instead of starting a request.
  void _onTabChanged() {
    final next = tabs?.activeIndex;
    if (next == null || next == destination) return;
    if (suggestionsPane != next) _closeSuggestions();
    swipeHintSeen = true;
    setState(() => destination = next);
    // Both levels of this page may have moved while it was away -- 类型 and
    // 题材 are shared values, and a handover answers the page that was on
    // screen -- so the entered page is brought onto them before anything is
    // asked of it. Without this the router sits on the slot the viewer left
    // it on and lays out a first-level page the level no longer names.
    _syncInnerIndex(next);
    _syncLevelIndex(next, slotOfPane(next));
    _switchFeed(keepAlive: true);
    _scheduleMore(feed);
  }

  /// The panel one type published. A runtime that answers the whole
  /// `selector_rows` panel is asked for it; one that only ever served the 题材
  /// row is wrapped as that one row, so the second row reads the same either way
  /// and the drawer simply has nothing else to offer.
  Future<List<CatalogDim>> _vocabulary(String genre) {
    final catalog = widget.runtime.catalog;
    if (catalog is FilteredCatalogRepository) return catalog.filterRows(genre);
    return catalog
        .themes(genre)
        .then(
          (values) => [
            CatalogDim(
              key: categoryThemeKey,
              label: catalogDimRowNames[categoryThemeKey] ?? '主题',
              items: values,
            ),
          ],
        );
  }

  List<CatalogFilter> _themesOf(List<CatalogDim> rows) {
    for (final row in rows) {
      if (row.key == categoryThemeKey) return row.items;
    }
    return const [];
  }

  /// One flight per parent type. A second call for the type already loading
  /// would cancel the first and then join its cancellation, which the viewer
  /// reads as 题材加载失败 -- and both pages enter through here now, so the guard
  /// belongs to that type's own bucket. A late answer writes the bucket it was
  /// asked for, never whichever type is on screen, so a type the viewer swiped
  /// past keeps what it learned instead of losing it to the next one.
  ///
  /// One answer fills two layers: the 题材 of the second row and every other
  /// dimension of L2′ are the same `selector_rows` request.
  Future<void> _loadThemes(String requestedGenre) async {
    final bucket = themesOf(requestedGenre);
    if (bucket.loading && bucket.requested == requestedGenre) return;
    bucket.requested = requestedGenre;
    bucket.scope.cancel();
    final scope = bucket.scope = CatalogRequestScope();
    final ticket = ++bucket.revision;
    setState(() {
      bucket.loading = true;
      bucket.error = null;
    });
    try {
      final rows = await scope.run(() => _vocabulary(requestedGenre));
      if (mounted && ticket == bucket.revision) {
        setState(() {
          bucket
            ..rows = rows
            ..values = _themesOf(rows)
            ..asked = true
            ..loading = false;
        });
      }
    } catch (failure) {
      // The UI only ever says 题材加载失败, but the live evidence run has to
      // tell a cancelled flight from an upstream that answered nothing.
      debugPrint('catalog.themes($requestedGenre) failed: $failure');
      if (mounted && ticket == bucket.revision) {
        setState(() {
          bucket.loading = false;
          bucket.error = '题材加载失败';
        });
      }
    }
  }

  /// A choice made on one page changes that page's feed. [pane] comes from the
  /// row that painted the chip: both pages are alive, so a keyboard activation
  /// on the one that is not on screen must not be filed against whichever page
  /// happens to be visible. 类型 is the shared 一级 and 题材 the shared 二级, so
  /// either page's row moves the same two values.
  void _selectFilter(String group, String value, int pane) {
    if (group == 'genre') {
      // 类型 is one of this page's own first-level pages on either tab, not a
      // narrowing of the list already on it: the chip changes the page.
      _gotoSlot(pane, value);
      return;
    }
    if (group == 'sort') {
      // L3, the mouse family's one and only answer to 「看哪一路流」: one of the
      // three sorts upstream publishes, written for this page alone.
      final previous = sortFor(pane, slotOfPane(pane));
      _reQuery(() => paneSort[pane] = value, pane, rollbackTo: previous);
      return;
    }
    final before = feedKeyOf(pane);
    setState(() => _writeLevel2(value));
    if (before == feedKeyOf(pane)) return;
    // A tap along the row moves the same page a swipe would have turned to, so
    // the pager is put on it -- otherwise the two would disagree about which
    // second-level page is the one on screen.
    _syncLevelIndex(pane, slotOfPane(pane));
    if (pane != destination) {
      // The visible page keeps its rows, its cursor and the shell's active
      // feed; this one only re-arms its own record.
      _rearmFeed(feedOf(pane));
      return;
    }
    // Each theme is its own feed: switching to one the viewer already opened
    // restores it, switching to a new one loads it, and neither rebuilds the
    // rows of the one being left.
    _switchFeed(keepAlive: true);
  }

  /// Put a feed whose key just changed into its waiting shape: the rows cached
  /// for the new key come back as soon as the disk has them, and one debounced
  /// reload asks for the rest. Rapid taps along a row therefore cost one request
  /// for the choice finally stayed on.
  void _rearmFeed(_ThemeFeed target, {bool preserveScroll = false}) {
    final key = target.key, current = target.revision;
    setState(() {
      target.refreshing = true;
      target.loadingMore = false;
      target.autoPaused = true;
      target.cursor = null;
      target.error = null;
      target.refreshError = null;
    });
    unawaited(
      feedCache.readFeed(key).then((cached) {
        if (mounted && current == target.revision && cached != null) {
          setState(() {
            target.items
              ..clear()
              ..addAll(cached.page.items);
            target.cursor = cached.page.nextCursor;
            target.firstPage = cached.page;
            target.cachedAt = cached.updated;
            target.loading = false;
          });
        }
      }),
    );
    feedFilterTimer[target.key] = Timer(const Duration(milliseconds: 250), () {
      if (mounted) {
        _reload(
          target,
          refreshThemes: false,
          preserveContent: true,
          preserveScroll: preserveScroll,
        );
      }
    });
  }

  /// A parameter that narrows the same page rather than turning it -- L3 排序, or
  /// one line of L2′. The rows are replaced in place: the seed keeps what is on
  /// screen while the new answer is on its way, the debounced reload is the one
  /// request for the last choice made (a 档 picked while a page was still loading
  /// queues behind it rather than running next to it), and the offset the viewer
  /// had read to stays where it was -- which is the only way 「排序 ≠ 换页」is
  /// something you can see rather than something the design doc claims.
  void _reQuery(void Function() write, int pane, {String? rollbackTo}) {
    final leaving = scroll.hasClients ? scroll.offset : feed.scroll;
    final before = feedKeyOf(pane);
    if (rollbackTo != null) paneSortRollback[pane] = rollbackTo;
    setState(write);
    if (before == feedKeyOf(pane)) return;
    if (pane != destination) {
      // The other page's row re-arms its own record; the visible list is not
      // this page's to move.
      _rearmFeed(feedOf(pane));
      return;
    }
    _switchFeed(seed: true);
    _restoreScroll(feed, leaving);
    _rearmFeed(feed, preserveScroll: true);
  }

  /// L2′ 的一维选中：立刻发请求。入口页与发现页共用这同一个写入口——
  /// 一次只选一项是上游 `selection_type` 的实测语义，不是页面层加的限制。
  void _pickDim(String dimKey, String? itemId, int pane) {
    _reQuery(() {
      if (itemId == null) {
        dims.remove(dimKey);
      } else {
        // 实测每一维都是单选（主题行、`selection_type` 3 的赛道行都是），所以一维
        // 只留一项；真要并集得等上游把它做成多选。
        dims[dimKey] = [itemId];
      }
    }, pane);
  }

  /// 更多筛选入口页与发现页状态之间唯一的桥。入口页不持副本：[dims] 直接交出
  /// state 里那份 map 对象，genre/theme/sort 的写入全部走发现页自己的
  /// `_selectFilter`/`_pickDim`——返回发现页后 `_dimCount` 与请求参数天然一致，
  /// 不需要二次同步代码（模块 B1）。
  DiscoverFilterBinding _filterBindingFor(int pane) =>
      _PaneFilterBinding(this, pane);

  /// 第二行尾部的 `≡`。浮层路径已整条退场：两族的同一个入口都改成把「更多筛选」
  /// 推成一条独立路由，页内改动实时写回本页状态。
  void _openFilterPage(int pane) {
    // 桌面的 `F` 快捷键要焦点链才能答话：路由返回时把焦点还给打开前的控件，
    // 否则「关掉再按 F」是一次没人接的按键。
    // 一定还给入口 chip 自己的节点：打开瞬间的 primaryFocus 可能是 Navigator 的
    // modal scope（点按不必然把焦点落到按钮上），把它还回去等于没还——键事件
    // 仍旧落在路由层，桌面 F/O 两枚单键从此没人接。
    final returnFocus = desktopHost ? filterChipFocus : null;
    unawaited(
      pushAppPage<void>(
        context,
        AppScreen.discoverFilter,
        (_) => DiscoverFilterPage(
          runtime: widget.runtime,
          binding: _filterBindingFor(pane),
        ),
      ).whenComplete(() {
        if (!mounted) return;
        // 路由已经退场；此刻再问 `ModalRoute.isCurrent` 会读到将退未退的那一帧，
        // 焦点就会留在 popped route 的 modal scope 上，F/O 两枚单键从此失灵。
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) _restoreFocus(returnFocus);
        });
      }),
    );
  }

  int get _dimCount => dims.values.where((ids) => ids.isNotEmpty).length;

  /// §6.1.6 的卡面下钻。开在页面上而不是控件里，因为「鼠标移进预览卡就不收起」这条
  /// 只有握着浮层的页面能同时听见卡与预览两头的进出。
  void _showPeek(Drama drama, Rect anchor, BuildContext sourceContext) {
    _closePeek();
    _peekOrder = _nextOverlayOrder();
    var open = true;
    late final OverlayEntry entry;
    entry = showAnchoredPeek(
      context: context,
      anchor: anchor,
      anchorProvider: () {
        if (!sourceContext.mounted) return anchor;
        return globalRectOf(sourceContext) ?? anchor;
      },
      card: (context) => _peekCard(context, drama),
      onPointerEnter: () => peekHide?.cancel(),
      onPointerExit: _schedulePeekClose,
      onDispose: () {
        if (!open) return;
        open = false;
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted && identical(peekEntry, entry)) {
            peekEntry = null;
            _peekOrder = 0;
          }
        });
      },
    );
    peekEntry = entry;
  }

  /// 300ms，可 cancel——Netflix 那类界面被骂的点就是预览收不掉。
  void _schedulePeekClose() {
    peekHide?.cancel();
    peekHide = Timer(const Duration(milliseconds: 300), _closePeek);
  }

  void _closePeek() {
    peekHide?.cancel();
    peekHide = null;
    _peekOrder = 0;
    peekEntry?.remove();
    peekEntry = null;
  }

  Widget _peekCard(BuildContext context, Drama drama) {
    final label = drama.tagNames.firstOrNull ?? '';
    final title = drama.title.isEmpty ? '未命名短剧' : drama.title;
    return Padding(
      padding: const EdgeInsets.all(12),
      child: SingleChildScrollView(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // 预览用的就是那张封面，不做占位色：观众认的是画面，不是色块。
                SizedBox(
                  width: 72,
                  height: 96,
                  child: DramaCover(
                    key: ValueKey('peek-cover-${drama.id}'),
                    drama: drama,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        title,
                        key: ValueKey('peek-title-${drama.id}'),
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: const TextStyle(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          height: 1.35,
                        ),
                      ),
                      if (drama.episodeCount > 0 || label.isNotEmpty)
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            [
                              if (label.isNotEmpty) label,
                              if (drama.episodeCount > 0)
                                '${drama.episodeCount} 集',
                            ].join(' · '),
                            style: TextStyle(
                              fontSize: 12,
                              color: Theme.of(context)
                                  .colorScheme
                                  .onSurfaceVariant,
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
            if (drama.intro.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text(
                  drama.intro,
                  maxLines: 3,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    fontSize: 12,
                    height: 1.6,
                    color: Theme.of(context).colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Row(
                children: [
                  TextButton(
                    key: const ValueKey('peek-drill-theme'),
                    onPressed: () => _drillTheme(drama),
                    child: const Text('找同题材 ›'),
                  ),
                  TextButton(
                    key: const ValueKey('peek-drill-rank'),
                    onPressed: () => _drillRank(),
                    child: const Text('看它所在的榜 ›'),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 这部剧的题材词是不是这个类型主题行里的一个。上游的词是按类型发布的，所以命中
  /// 只许用「同名」或「剧面的词以它开头」这两种读法，不许就近找一个相近的。
  CatalogFilter? _themeFor(String label) {
    if (label.isEmpty) return null;
    for (final option in themes) {
      if (label == option.name || label.startsWith(option.name)) return option;
    }
    return null;
  }

  /// `找同题材 ›`：把这部剧的题材写进 L2，其余层一个字都不动。未命中时不硬凑——
  /// 主题退回「全部」，并把为什么写出来（实测漫剧榜上的「恋爱」就不在漫剧的 8 个
  /// 主题里）。
  void _drillTheme(Drama drama) {
    _closePeek();
    final label = drama.tagNames.firstOrNull ?? '';
    final hit = _themeFor(label);
    if (hit != null) {
      _selectFilter('theme', hit.id, destination);
      _explain('带着「${hit.name}」回到主题行；排序与滚动位置都不动。');
      return;
    }
    // 没命中和词表这次没回是两句话：前者的原因是这部剧的词不在表里，后者的原因是
    // 这张表这次根本没来，而后者还要顺手再要一次。
    _selectFilter('theme', '', destination);
    if (themes.isEmpty) {
      unawaited(_loadThemes(genre));
      _explain('这个类型的主题词表这次没回（selector_rows 缺行）→ 只退回全部主题，已再要一次。');
      return;
    }
    _explain(
      label.isEmpty
          ? '这部剧没有可读出的题材词（category_schema 没回）→ 只退回全部主题。'
          : '「$label」不在${_genreNames[genre] ?? genre}的主题词表里'
                '（本类型只有 ${themes.length} 个主题）→ 只退回全部主题，不硬凑一个相近的词。',
    );
  }

  /// 详情页标签行的一枚 chip 点下去的词。它和 `找同题材 ›` 走的是同一条路：写
  /// L2 的同一个值、由同一套 feed 语义换列表，其余层一个字都不动。词和 id 都来自
  /// 这一型的这张词表（`catalogThemeHandoff.genre` 就是本页 publish 出去的），所以
  /// 这里不需要再判一次它在不在表里。
  void _applyThemeAsk() {
    final theme = catalogThemeHandoff.take();
    if (theme == null || !mounted) return;
    // 这一页也可能是在「我的」或榜单那一层里点进来的：它们不是路由，pop 掉详情页
    // 不会把它们一起带下来，而这条承诺要观众看见的是被收窄的那一列。
    if (mineOpen || rankOpen) _selectTab(destination);
    _selectFilter('theme', theme.id, destination);
    _explain('带着「${theme.name}」回到主题行；排序与滚动位置都不动。');
  }

  /// `看它所在的榜 ›`：赛道 id 就是类型域的另一种写法（`human` 是真人剧、
  /// `ai_playlet` 是 AI 短剧），所以这里换的是一个名字，不是一个新问题。榜块由上游
  /// 发布，回过的树里认得出热播榜就用它，认不出就交给上游的默认榜——不猜一个 id。
  void _drillRank() {
    _closePeek();
    final track = _rankTrackByGenre[genre];
    if (track == null) {
      _explain('这个类型没有对应的赛道。');
      return;
    }
    _openRanking();
    ranking.selectTrack(track);
    final hot = _hotBoardOf(track);
    if (hot == null) {
      // 榜树只随第一次回答到达：心愿得活到那次 notify，而不是现在猜一个 id。
      rankDrillTrack = track;
      return;
    }
    rankDrillTrack = null;
    if (ranking.board != hot) ranking.selectBoard(hot);
  }

  String? _hotBoardOf(String track) {
    for (final value in ranking.tracks) {
      if (value.id != track) continue;
      for (final board in value.boards) {
        if (board.label.contains('热播') || board.id.endsWith('hot_play')) {
          return board.id;
        }
      }
      return null;
    }
    return null;
  }

  /// 下钻之后要说一句为什么，因为观众点的是「找同题材」，屏幕上却可能什么都没选上。
  void _explain(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        key: const ValueKey('discover-drill-readout'),
        content: Text(message),
      ),
    );
  }

  /// One wording for both ways of reaching a dead end -- a swipe that ran out
  /// of levels and an arrow key on a focused chip (§7.10 左/右对称).
  String _cascadeBoundaryMessage(bool forward) =>
      forward ? '右滑已到末项，无可切换项' : '左滑已到首项，无可切换项';

  /// The keyboard equivalent of the handover chain: 二级优先, then 一级, then an
  /// explicit boundary answer. It calls the very same writers a chip tap and a
  /// swipe use, so a direction key cannot grow a second state machine.
  void _cascadeStep(int pane, int delta) {
    if (queryOf(pane).isNotEmpty) return;
    final slot = slotOfPane(pane);
    final options = level2Options(pane, slot);
    final wanted = level2IndexOf(pane, slot) + delta;
    if (wanted >= 0 && wanted < options.length) {
      final id = options[wanted].id;
      if (id != level2At(pane, slot)) _selectFilter('theme', id, pane);
      return;
    }
    final slots = slotSets[pane]!;
    final next = slots.indexOf(slot) + delta;
    if (next >= 0 && next < slots.length) {
      _gotoSlot(pane, slots[next]);
      return;
    }
    _explain(_cascadeBoundaryMessage(delta > 0));
  }

  /// Arrow keys on a focused filter chip answer here; `handled` stops the key
  /// from also reaching the shell's Alt+← back shortcut.
  KeyEventResult _onFilterKey(int pane, KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) {
      return KeyEventResult.ignored;
    }
    final delta = switch (event.logicalKey) {
      LogicalKeyboardKey.arrowLeft => -1,
      LogicalKeyboardKey.arrowRight => 1,
      _ => 0,
    };
    if (delta == 0) return KeyEventResult.ignored;
    _cascadeStep(pane, delta);
    return KeyEventResult.handled;
  }

  void _diagnostics() {
    final checks = runCoreDiagnostics();
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('离线检查'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (final e in checks.entries)
              ListTile(
                dense: true,
                leading: Icon(
                  e.value ? Icons.check_circle_outline : Icons.error_outline,
                  color: e.value ? Colors.green : Colors.red,
                ),
                title: Text(e.key),
              ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  /// One search field per page. A [TextEditingController] can only be attached
  /// to one live widget, and both pages are live for as long as a swipe is in
  /// flight -- so the field is part of the page, and so is what it is looking
  /// for.
  Widget _searchBox(int pane) => RepaintBoundary(
    key: paneField[pane],
    child: TextField(
      key: ValueKey('search-field-${paneName(pane)}'),
      controller: paneSearch[pane],
      focusNode: paneFocus[pane],
      onTapAlwaysCalled: true,
      groupId: paneTapGroup[pane]!,
      textInputAction: TextInputAction.search,
      onTap: () => _openSuggestions(pane),
      onSubmitted: (_) => _search(pane),
      decoration: InputDecoration(
        hintText: '搜索剧名…',
        prefixIcon: const Icon(Icons.search_rounded),
        suffixIcon: IconButton(
          tooltip: '搜索',
          onPressed: () => _search(pane),
          icon: const Icon(Icons.arrow_forward_rounded),
        ),
      ),
    ),
  );

  Widget _suggestionOverlay(BuildContext context) {
    final anchor = suggestionAnchor;
    if (anchor == null) return const SizedBox.shrink();
    final viewport = MediaQuery.sizeOf(context);
    final pane = suggestionsPane ?? destination;
    final field = paneField[pane]!.currentContext?.findRenderObject();
    final fieldHole = field is RenderBox && field.attached && field.hasSize
        ? () {
            final fieldRect = field.localToGlobal(Offset.zero) & field.size;
            final overlayBox =
                Overlay.of(this.context).context.findRenderObject()!
                    as RenderBox;
            return overlayBox.globalToLocal(fieldRect.topLeft) & fieldRect.size;
          }()
        : null;
    return SizedBox.expand(
      child: Stack(
        children: [
          if (fieldHole == null)
            Positioned.fill(
              child: GestureDetector(
                key: const ValueKey('search-suggestions-dismiss'),
                behavior: HitTestBehavior.opaque,
                onTap: _closeSuggestions,
                child: const ColoredBox(color: Colors.transparent),
              ),
            )
          else ...[
            Positioned(
              left: 0,
              top: 0,
              width: viewport.width,
              height: fieldHole.top,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSuggestions,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
            Positioned(
              left: 0,
              top: fieldHole.bottom,
              width: viewport.width,
              height: viewport.height - fieldHole.bottom,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSuggestions,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
            Positioned(
              left: 0,
              top: fieldHole.top,
              width: fieldHole.left,
              height: fieldHole.height,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSuggestions,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
            Positioned(
              left: fieldHole.right,
              top: fieldHole.top,
              width: viewport.width - fieldHole.right,
              height: fieldHole.height,
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTap: _closeSuggestions,
                child: const ColoredBox(color: Colors.transparent),
              ),
            ),
          ],
          Positioned(
            left: anchor.left,
            top: anchor.top,
            width: anchor.width,
            child: _suggestionPanel(
              pane,
              (viewport.height - anchor.top - 24)
                  .clamp(120.0, 320.0)
                  .toDouble(),
            ),
          ),
        ],
      ),
    );
  }

  Widget _suggestionPanel(int pane, double maxHeight) {
    final latest = suggestionRows.any(
      (row) => row.mark == SuggestionMark.latest,
    );
    return TextFieldTapRegion(
      groupId: paneTapGroup[pane]!,
      child: Material(
        key: const ValueKey('search-suggestions'),
        elevation: 6,
        color: Theme.of(context).colorScheme.surface,
        borderRadius: BorderRadius.circular(12),
        clipBehavior: Clip.hardEdge,
        child: ConstrainedBox(
          constraints: BoxConstraints(maxHeight: maxHeight),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (historyRows.isNotEmpty) ...[
                  _suggestionLabel('最近搜索'),
                  for (final value in historyRows)
                    ListTile(
                      key: ValueKey('search-history-$value'),
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      leading: const Icon(Icons.history_rounded, size: 18),
                      title: Text(
                        value,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: IconButton(
                        key: ValueKey('search-history-remove-$value'),
                        tooltip: '删除',
                        icon: const Icon(Icons.close_rounded, size: 18),
                        onPressed: () => _removeHistory(value),
                      ),
                      onTap: () => _pickHistory(value),
                    ),
                ],
                if (suggestionRows.isNotEmpty) ...[
                  _suggestionLabel(latest ? '最新与热门' : '热门推荐'),
                  for (final row in suggestionRows)
                    ListTile(
                      key: ValueKey('search-suggest-${row.drama.id}'),
                      dense: true,
                      visualDensity: VisualDensity.compact,
                      title: Text(
                        row.drama.title,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                      ),
                      trailing: Tooltip(
                        message: row.mark == SuggestionMark.latest
                            ? '最新上架'
                            : '热度上榜',
                        child: Icon(
                          key: ValueKey('search-suggest-mark-${row.drama.id}'),
                          row.mark == SuggestionMark.latest
                              ? Icons.fiber_new_rounded
                              : Icons.local_fire_department_rounded,
                          size: 18,
                        ),
                      ),
                      onTap: () => _openSuggestion(row),
                    ),
                ] else if (suggestionsLoading)
                  const Padding(
                    padding: EdgeInsets.all(16),
                    child: Center(
                      child: SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _suggestionLabel(String value) => Padding(
    padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
    child: Text(
      value,
      style: Theme.of(context).textTheme.labelSmall
          ?.copyWith(color: Theme.of(context).colorScheme.outline),
    ),
  );

  /// The grid's own heading. The brand row and the 我的 shortcut are gone from
  /// the top of this page on purpose: the bottom bar, the navigation rail and
  /// the wide sidebar already carry them, so every pixel above the rows
  /// belongs to the content instead.
  ///
  /// It names the first-level page it sits above, not whichever page the shell
  /// is on: mid-swipe two of them are laid out at once, and each list has to
  /// say what it itself is holding.
  Widget _sectionTitleAt(int pane, String slot, String level2) {
    final text = queryOf(pane);
    if (text.isNotEmpty) {
      return Text(
        '“$text”',
        style: Theme.of(context).textTheme.titleLarge
            ?.copyWith(fontWeight: FontWeight.w600),
      );
    }
    final style = Theme.of(context).textTheme.titleLarge
        ?.copyWith(fontWeight: FontWeight.w600);
    // What this page holds, in the order its levels are reached: which stream,
    // which type, which theme inside it. Both pages answer in the same sentence
    // because both ask the same two questions.
    //
    // 「最新上架」 is the one heading the L3 档 can write on its own: 热度/收藏 are
    // both "the flow the app chose for you", so they share the default words
    // rather than invent a heading per 档 that no viewer asked for.
    final lead = pane != 0
        ? '符合筛选的故事'
        : sortFor(pane, slot) == 'online_time'
        ? '最新上架'
        : '为你发现';
    final themeName = level2Options(pane, slot)
        .where((option) => option.id == level2 && option.id.isNotEmpty)
        .map((option) => option.label)
        .firstOrNull;
    return Text(
      [lead, _genreNames[slot] ?? slot, ?themeName].join(' · '),
      style: style,
    );
  }

  void _clearSearch(int pane) {
    paneSearch[pane]!.clear();
    setState(() => paneQuery[pane] = '');
    if (pane == destination) {
      _switchFeed();
      _reload(feed);
    } else {
      unawaited(_reload(feedOf(pane)));
    }
  }

  /// The two levels of one page, in the same chip language as the theme rail:
  /// every option of a group is applied by one tap, the current value is the
  /// highlighted chip, and the row itself keeps the highlighted chip inside its
  /// own width -- a type arrived at by a swipe is as readable as one tapped.
  /// This row does not fold away with the search box: it is the only way to
  /// change the mode or the type without scrolling all the way back up.
  ///
  /// 发现 leads with 频道 (推荐 / 最新) and its second row is 类型; 分类 leads with
  /// 类型 and puts 题材, its real child, in the pinned rail under this row. 榜单 is
  /// neither of these rows -- it is a destination of its own, so no mode of a
  /// catalog page has to stop offering the level that page is built on.
  Widget _choiceRow(int pane, bool compact) {
    List<({Widget chip, bool chosen})> group(
      String name,
      String selected,
      Map<String, String> values, {
      String? keyPrefix,
    }) => [
      for (final e in values.entries)
        (
          chip: Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              key: ValueKey('filter-${keyPrefix ?? name}-${e.key}'),
              label: Text(
                e.value,
                style: TextStyle(
                  fontWeight: selected == e.key
                      ? FontWeight.w700
                      : FontWeight.w400,
                ),
              ),
              selected: selected == e.key,
              onSelected: (_) {
                if (selected != e.key) _selectFilter(name, e.key, pane);
              },
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
          chosen: selected == e.key,
        ),
    ];
    final text = queryOf(pane);
    // A search query replaces the level rather than sitting under it: the row
    // answers the one question the page is actually in -- what to leave behind.
    // 推荐/最新 is gone from this row on both families: it was the touch
    // family's two words for one request parameter, and 「推荐」 is not a sort
    // upstream publishes at all. L3 -- 行尾那一枚 -- owns 排序 now.
    final groups = <List<({Widget chip, bool chosen})>>[
      if (text.isNotEmpty)
        [
          (
            chip: Padding(
              padding: const EdgeInsets.only(right: 8),
              child: ActionChip(
                key: ValueKey('clear-search-${paneName(pane)}'),
                avatar: const Icon(Icons.close, size: 18),
                label: const Text('清除搜索'),
                onPressed: () => _clearSearch(pane),
              ),
            ),
            chosen: false,
          ),
        ]
      // 类型 is the 一级 of both pages, so it sits on this row on either tab.
      else
        group(
          'genre',
          genre,
          _genreNames,
          keyPrefix: 'genre-${paneName(pane)}',
        ),
    ];
    // The row is laid out with a seam between the two dimensions it holds, so
    // the chip the level names is not simply the one the group lists first.
    final children = <Widget>[];
    var target = -1;
    for (final (index, chips) in groups.indexed) {
      if (index > 0) {
        // 频道 answers "which stream", 类型/榜单 answers "which kind of
        // story"; the seam keeps the two from reading as one choice.
        children.add(
          Container(
            width: 1,
            height: 24,
            margin: const EdgeInsets.only(right: 12),
            color: Theme.of(context).colorScheme.outlineVariant,
          ),
        );
      }
      for (final item in chips) {
        if (item.chosen) target = children.length;
        children.add(item.chip);
      }
    }
    final rowKey = 'choices-$pane';
    _trackBandTarget(rowKey, target);
    final choices = rowAt(rowKey);
    return SizedBox(
      height: _filterRowHeight,
      child: Row(
        children: [
          Expanded(
            // 没有滚动条：这一行的横滑能力（拖拽、滚轮、方向键、点选居中）都还在，
            // 只是不再画 track/thumb 去抢 chip 那一点行高和 hover 注意力。
            child: SingleChildScrollView(
              key: ValueKey('filter-choices-${paneName(pane)}'),
              controller: choices,
              scrollDirection: Axis.horizontal,
              physics: _rowPhysics,
              padding: EdgeInsets.symmetric(
                horizontal: compact ? 12 : 24,
                vertical: 4,
              ),
              child: Focus(
                canRequestFocus: false,
                onKeyEvent: (node, event) => _onFilterKey(pane, event),
                child: Row(key: rowContentAt(rowKey), children: children),
              ),
            ),
          ),
        ],
      ),
    );
  }

  /// The chips of one type's 题材, in the order the vocabulary published them.
  ///
  /// All families render the whole list as one horizontally sliding strip: the
  /// mouse family no longer truncates to a head plus 更多 ▾, because a menu that
  /// hides the tail answers 「有哪些题材」 once while the strip answers it on
  /// every visit -- and the centering below needs every chip to be a laid-out
  /// child of the same row, not a word behind a popup.
  List<Widget> _themeChips(int pane, String slot, String selected) {
    final options = level2Options(pane, slot);
    return [
      // Whatever this row is a child of is on screen rather than remembered:
      // 全部 carries the type it belongs to.
      for (final option in options)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          // 与主线的卡片高亮同一套 rim：鼠标经过或键盘焦点落在题材 chip 上时
          // 抬起一档并亮边；选中的底色与加粗仍由 chip 自己说。半径跟 chip 的
          // M3 外形（RoundedRectangleBorder 8）走，亮边才不会落在 chip 内侧、
          // 读成第二道错位的边框。
          child: HoverGlow(
            focusAware: true,
            scale: 1.04,
            radius: 8,
            child: ChoiceChip(
              key: ValueKey('theme-rail-${option.id}'),
              // 这条 rail 现在两族都会横滑：选中的勾是 Material 3 淡入淡出的，它会
              // 改变这枚 chip 的宽度、把后面的每一枚在一次性 reveal 之后再挪几个点，
              // 点选居中的目标也因此漂移。选中的底色和加粗已经说了同一句话，所以
              // 这里把勾去掉——留在行尾的是稳定的偏移。
              showCheckmark: false,
              label: Text(
                option.label,
                style: TextStyle(
                  fontWeight: option.id == selected
                      ? FontWeight.w700
                      : FontWeight.w400,
                ),
              ),
              selected: option.id == selected,
              onSelected: (_) {
                if (option.id == selected) return;
                _selectFilter('theme', option.id, pane);
                // 点选之后这一枚就是正在读的那一句：把它滚到行内水平中心，而不是
                // 只保证它露个头。居中延迟到本帧之后，等 level 的重铺落定。
                _centerSelectedChip(pane, slot);
              },
              materialTapTargetSize: MaterialTapTargetSize.padded,
            ),
          ),
        ),
    ];
  }

  /// L2′ and L3, where each family keeps them: the fixed tail of the second row,
  /// so they never slide away with the content they narrow (§6.1.2③).
  ///
  /// [rowWidth] is the width this row has been given: the touch family pins the
  /// two controls *beside* a strip that has to keep sliding, so they are capped
  /// at half of it -- a `排序 · 最新上架 ▾` that eats the 题材 rail on a split-screen
  /// window would be a row with nothing left to narrow.
  List<Widget> _narrowControls(int pane, double rowWidth) {
    final catalog = widget.runtime.catalog;
    if (!desktopHost) {
      // 触控族的两枚在两个目录页都出现：原型把 `≡` 和 `排序` 钉在 `发现`/`分类`
      // 第二行的行尾，词表缺行那一态也不收——缺的是主题行，不是改请求的能力。这一族
      // 不铺 `SortMenu`：`MenuAnchor` 在 52 高的行尾没有地方开，它的 hover 计时在这
      // 里也没有对应的手；`SortSheet` 是同一份 `catalogSortKeys` 的另一种形状。
      final selected = sortFor(pane, slotOfPane(pane));
      return [
        ConstrainedBox(
          constraints: BoxConstraints(maxWidth: rowWidth * .5),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              // 和桌面同一个判断：只答 题材 一行的运行时没有别的维度可给，
              // 那样的入口页只是一间装着「重试」的房间，不如不画入口。
              if (catalog is FilteredCatalogRepository)
                Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ActionChip(
                    // 键按页分：甩动中两页一起铺，同一个键撞两次 `find.byKey` 就会
                    // 一次捞出两枚。所以唯一会开入口页的那一页（发现）拿桌面也用的
                    // 那个短名，分类那一页后缀自己的页名——和 `filter-choices-*`
                    // 同一套命名。
                    key: ValueKey(
                      pane == 0
                          ? 'filter-narrow'
                          : 'filter-narrow-${paneName(pane)}',
                    ),
                    onPressed: () => _openFilterPage(pane),
                    visualDensity: VisualDensity.compact,
                    label: Text(
                      // 原型：`≡${nPicked ? ' ${nPicked}' : ''}`。数字是已经选下的维数；
                      // 一枚都不选时行尾只留符号本身，390 宽的屏上它和主题行分同一行。
                      _dimCount == 0 ? '≡' : '≡ $_dimCount',
                      style: const TextStyle(fontSize: 13),
                    ),
                  ),
                ),
              Flexible(
                child: Padding(
                  padding: const EdgeInsets.only(right: 12),
                  child: ActionChip(
                    // The one key both families' 排序 answers to, so a test -- and
                    // the 「换排序不换页」promise it is checked by -- asks either
                    // shape. 分类那一枚按页改名：两页同时铺时短名只能用一次。
                    key: ValueKey(
                      pane == 0 ? 'sort-menu' : 'sort-menu-${paneName(pane)}',
                    ),
                    visualDensity: VisualDensity.compact,
                    onPressed: () => unawaited(
                      SortSheet.show(
                        context,
                        selected: selected,
                        onPick: (value) => _selectFilter('sort', value, pane),
                      ),
                    ),
                    label: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Flexible(
                          child: Text(
                            '排序 · ${catalogSortLabels[selected] ?? selected}',
                            // 行窄到装不下全名时省略号收掉的是档位名，不是这一枚：
                            // 弹层里三档的原文仍然写全，读回来也在 chip 的语义里。
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(fontSize: 13),
                          ),
                        ),
                        const Icon(Icons.arrow_drop_down, size: 18),
                      ],
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ];
    }
    if (pane != 0) return const [];
    return [
      // A runtime that only ever answers the 题材 row has no dimension to offer;
      // the drawer would be a room with a retry that cannot work in it.
      if (catalog is FilteredCatalogRepository)
        Padding(
          padding: const EdgeInsets.only(right: 8),
          // 入口也用 main 的 rim 说话：鼠标扫过或键盘走到它时同一种高亮。
          // OutlinedButton 是 StadiumBorder，40 高的按钮半径是 20；亮边跟着
          // 胶囊走，才不会在按钮里面浮出一圈小圆角。
          child: HoverGlow(
            focusAware: true,
            scale: 1.03,
            radius: 20,
            child: OutlinedButton(
              key: filterChipKey,
              focusNode: filterChipFocus,
              onPressed: () => _openFilterPage(pane),
              style: OutlinedButton.styleFrom(
                visualDensity: VisualDensity.compact,
                padding: const EdgeInsets.symmetric(horizontal: 10),
              ),
              child: Text(
                _dimCount == 0 ? '≡ 更多筛选' : '≡ 更多筛选 · $_dimCount',
                style: const TextStyle(fontSize: 13),
              ),
            ),
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(right: 12),
        child: SortMenu(
          key: sortMenuKey,
          focusNode: sortChipFocus,
          selected: sortFor(pane, slotOfPane(pane)),
          onPick: (value) => _selectFilter('sort', value, pane),
          onOpenChanged: (open) {
            if (open) {
              _sortReturnFocus = FocusManager.instance.primaryFocus;
              _sortOrder = _nextOverlayOrder();
            } else {
              _sortOrder = 0;
              final returnFocus = _sortReturnFocus;
              _sortReturnFocus = null;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                if (mounted &&
                    ModalRoute.of(context)?.isCurrent == true &&
                    !_sortMenuOpen) {
                  _restoreFocus(returnFocus, suppressSuggestions: true);
                }
              });
            }
          },
        ),
      ),
    ];
  }

  /// 词表缺行: the type answered with no 主题 row. Upstream sends the panel per
  /// request and four samples lost one to all three types, so this is the normal
  /// branch rather than an error -- the list still carries 类型 + 排序, and what
  /// the row owes is the way back, not an empty page.
  Widget _vocabularyMissing(bool compact, String slot) => Align(
    alignment: Alignment.centerLeft,
    child: Padding(
      padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
      child: desktopHost
          ? Row(
              children: [
                Flexible(
                  child: Text(
                    // The upstream name of the thing that is missing, so the
                    // sentence can be checked against the request log.
                    '上游这次没回该类型的 selector_rows —— 列表仍按类型+排序出内容',
                    key: const ValueKey('theme-rail-missing'),
                    style: TextStyle(
                      fontSize: 12,
                      color: Theme.of(context).colorScheme.onSurfaceVariant,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('theme-rail-retry'),
                  onPressed: () => unawaited(_loadThemes(slot)),
                  child: const Text('现在重试'),
                ),
              ],
            )
          // The touch family gets the same sentence as one pressable chip: a
          // dead label it cannot act on is the thing this state must not be.
          : ActionChip(
              key: const ValueKey('theme-rail-retry'),
              label: const Text(
                '主题词表这次没回 · 重试',
                style: TextStyle(fontSize: 13),
              ),
              onPressed: () => unawaited(_loadThemes(slot)),
            ),
    ),
  );

  /// The second level of the page on screen, pinned above its lists: the 题材 of
  /// the type being browsed.
  /// It folds away with the band (same collapse the search box follows), but
  /// while visible it is also the strip that names whichever page a sideways
  /// swipe landed on -- and because each chip opens a feed of its own, its
  /// loading and retry states keep a fixed height instead of pushing the grid
  /// around.
  Widget _level2Row(int pane, bool compact) {
    final slot = slotOfPane(pane);
    final selected = level2At(pane, slot);
    final bucket = themesOf(slot);
    // 搜索 eats both levels, so this row can offer nothing that still means
    // something; the way back out of the search is the chip above it.
    if (queryOf(pane).isNotEmpty) return const SizedBox.shrink();
    final themesPending = bucket.loading;
    final themesFailed = bucket.error != null && bucket.values.isEmpty;
    // A type that was asked and came back with no 主题 row is 缺行, not an empty
    // rail: the row says so where its chips would have been.
    final themesMissing =
        bucket.asked && bucket.values.isEmpty && !themesFailed;
    Widget body;
    if (themesPending) {
      body = const Center(
        key: ValueKey('theme-rail-loading'),
        child: SizedBox(
          width: 16,
          height: 16,
          child: CircularProgressIndicator(strokeWidth: 2),
        ),
      );
    } else if (themesFailed) {
      body = Align(
        alignment: Alignment.centerLeft,
        child: Padding(
          padding: EdgeInsets.symmetric(horizontal: compact ? 12 : 24),
          child: TextButton(
            key: const ValueKey('theme-rail-retry'),
            onPressed: () => unawaited(_loadThemes(slot)),
            child: Text('${bucket.error} · 重试题材'),
          ),
        ),
      );
    } else if (themesMissing) {
      body = _vocabularyMissing(compact, slot);
    } else {
      final rail = rowAt('rail-$pane');
      // 换类型重铺、或从留活的页签回到这一页时，选中 chip 可能不在视口里了：把
      // 它居中——已在视口内则一行都不动（[onlyIfHidden]）。去重按「内容|选中」
      // 标记：箭头的边界同步在滚动途中触发的同内容重建不再把观者拖着的行拽回
      // 选中那一枚。
      final contentMark = '$slot|$selected';
      if (railCenterShown[pane] != contentMark) {
        railCenterShown[pane] = contentMark;
        _centerSelectedChip(pane, slot, onlyIfHidden: true);
      }
      // The row is marked with the content it holds rather than only its index:
      // entering another type refills it with the children of that type, and index
      // 0 of the new content is a different question from index 0 of the chips the
      // row is still offset by.
      final strip = SingleChildScrollView(
        key: const ValueKey('theme-rail'),
        controller: rail,
        scrollDirection: Axis.horizontal,
        physics: _rowPhysics,
        padding: EdgeInsets.symmetric(
          horizontal: compact ? 12 : 24,
          vertical: 4,
        ),
        child: Focus(
          canRequestFocus: false,
          onKeyEvent: (node, event) => _onFilterKey(pane, event),
          child: Row(
            key: rowContentAt('rail-$pane'),
            children: _themeChips(pane, slot, selected),
          ),
        ),
      );
      // 桌面族：整词表横滑之后，这一行也归入 level machinery 的 reveal/居中
      // 契约（controller 同触控族），行尾渐隐 + hover 箭头替「更多 ▾」回答
      // 「右边还有」。鼠标拖拽只对本行放行。
      // 滚轮进这一行就横向走：桌面读者不必去够 hover 才出现的箭头。
      final wheeled = HorizontalWheel(controller: rail, child: strip);
      // 滚动条视觉（track/thumb）整条撤掉：横滑本身照旧——拖拽设备、滚轮横滑、
      // 方向键与点选居中都在这条 controller 上，行尾渐隐和 hover 箭头仍在回答
      // 「右边还有什么」。少一层 foregroundPainter，也不会再压到 chip 的亮边。
      body = desktopHost
          ? ScrollConfiguration(
              behavior: ScrollConfiguration.of(context).copyWith(
                dragDevices: const {
                  PointerDeviceKind.mouse,
                  PointerDeviceKind.touch,
                  PointerDeviceKind.trackpad,
                  PointerDeviceKind.stylus,
                  PointerDeviceKind.invertedStylus,
                },
              ),
              child: _desktopRailDecorations(pane, wheeled),
            )
          : wheeled;
    }
    return Material(
      color: Theme.of(context).scaffoldBackgroundColor,
      child: SizedBox(
        height: _filterRowHeight,
        // The row's own width is what the pinned tail is measured against: the
        // touch family's two controls share this row with a strip that has to
        // keep sliding, so they may take at most half of it (see
        // `_narrowControls`). A LayoutBuilder rather than a constant because the
        // half is a split-screen window's half, not a phone's.
        child: LayoutBuilder(
          builder: (context, box) {
            final trailing = _narrowControls(pane, box.maxWidth);
            return Row(
              children: [
                Expanded(child: body),
                ...trailing,
              ],
            );
          },
        ),
      ),
    );
  }

  /// One catalog page: the band it keeps on screen, then the first-level pages
  /// it slides sideways through. Both of these are built while a swipe is in
  /// flight, so nothing here may read the shell's "currently on screen"
  /// getters; every one of them is asked of [pane].
  Widget _pane(int pane, bool compact, double viewportWidth) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      // The whole filter band folds with the scroll, 榜单-style: down the list
      // the band gives its height to the rows, back near the top it returns --
      // the hysteresis in `_trackCollapse` keeps one fling from flickering it.
      // The search field folds offstage with its state maintained, so its text
      // and focus survive the round trip.
      AnimatedSize(
        duration: MediaQuery.disableAnimationsOf(context)
            ? Duration.zero
            : const Duration(milliseconds: 150),
        curve: Curves.easeOutCubic,
        alignment: Alignment.topCenter,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _paneTop(pane, compact, viewportWidth),
            if (!(bandCollapsed[pane] ?? false)) ...[
              // The first level: which stream, which type. It is outside the
              // handover listener below on purpose -- a pull that runs out of
              // this row's width is not a request to turn the level it belongs
              // to, and the type is already turned by the strip under it and by
              // the pages themselves.
              _choiceRow(pane, compact),
              NotificationListener<ScrollNotification>(
                onNotification: (notification) =>
                    _onRowScroll(pane, notification),
                child: _level2Row(pane, compact),
              ),
            ],
          ],
        ),
      ),
      // Every drag of a list inside this page reaches the handover below as a
      // notification that has already been answered by the level it came from --
      // or refused by it -- so the listener sits between the two levels.
      Expanded(
        child: NotificationListener<ScrollNotification>(
          onNotification: (notification) => _onLevelScroll(pane, notification),
          child: _innerPages(pane),
        ),
      ),
    ],
  );

  /// The part of the band that the list is allowed to scroll out of the way:
  /// the search box and the swipe hint. Folded, it is offstage rather than
  /// gone: the search field keeps its text, its focus node and the key the
  /// viewer's history overlay is anchored to, and comes back at the top of the
  /// same tap-free scroll up.
  Widget _paneTop(int pane, bool compact, double viewportWidth) {
    final padding = compact ? 16.0 : 28.0;
    return Visibility(
      key: ValueKey('pane-top-${paneName(pane)}'),
      visible: !(bandCollapsed[pane] ?? false),
      maintainState: true,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Padding(
            padding: EdgeInsets.fromLTRB(padding, compact ? 8 : 14, padding, 0),
            child: Row(
              children: [
                if (compact)
                  Expanded(child: _searchBox(pane))
                else
                  SizedBox(
                    width: (viewportWidth * .42).clamp(240.0, 440.0),
                    child: _searchBox(pane),
                  ),
                IconButton(
                  tooltip: '离线检查',
                  onPressed: _diagnostics,
                  icon: const Icon(Icons.verified_outlined),
                ),
              ],
            ),
          ),
          if (compact && !swipeHintSeen)
            Padding(
              padding: EdgeInsets.fromLTRB(padding, 0, padding, 8),
              child: Text(
                // Three levels are reachable from one gesture, so the sentence
                // names them in the order they are met: this page's own second
                // level first, then its type, then the other tab.
                '左右滑动切换题材，滑到尽头切换类型，再滑切换 发现 · 分类',
                key: const ValueKey('swipe-hint'),
                style: TextStyle(
                  fontSize: 12,
                  color: Theme.of(context).colorScheme.onSurfaceVariant,
                ),
              ),
            ),
        ],
      ),
    );
  }

  /// The page's own first level, as the tabs router of its route: the three
  /// types, on either tab -- 一级 is shared, so both pages page through the same
  /// three pages.
  Widget _innerPages(int pane) => AutoTabsRouter.pageView(
    routes: innerRoutes[pane]!,
    animatePageTransition: true,
    builder: (context, child, _) {
      _attachInnerTabs(pane, AutoTabsRouter.of(context));
      return child;
    },
  );

  /// One first-level page of one catalog page: the second-level pages it slides
  /// sideways through, which are the 题材 of this type. The controller is held
  /// per (page, type) because a swipe between types lays two of these out at
  /// once and a `PageController` attaches to one live `PageView`.
  Widget _slotPage(int pane, String slot, bool compact, double viewportWidth) {
    final options = level2Options(pane, slot);
    return PageView.builder(
      key: ValueKey('level2-${paneName(pane)}-$slot'),
      controller: levelAt(pane, slot),
      physics: _handoverPhysics,
      itemCount: options.length,
      // The settle is what writes the level, not the drag: a swipe that stops
      // halfway back is the viewer changing their mind.
      onPageChanged: (index) => _onLevel2PageChanged(pane, slot, index),
      itemBuilder: (context, index) =>
          _level2Page(pane, slot, options[index].id, compact, viewportWidth),
    );
  }

  /// One second-level page: its own rows, its own scroll position, its own
  /// pull-to-refresh.
  Widget _level2Page(
    int pane,
    String slot,
    String level2,
    bool compact,
    double viewportWidth,
  ) {
    final padding = compact ? 16.0 : 28.0;
    final f = feedAtLevel(pane, slot, level2);
    // Each list asks for its own next page as it gets laid out, so a swipe
    // that lays two of them out feeds both records rather than only the one
    // the shell says is on screen.
    _scheduleMore(f);
    // And a list that has never been asked for anything -- the theme next door,
    // spread on screen mid-drag -- asks for its first page now.
    _enterLevel2(f);
    // 入口卡借的那一份榜单内容，从这一页第一次铺出来时就开始要（§4）。
    if (pane == 0 && !desktopHost) _warmRankEntry();
    return ScrollEdgeShortcuts(
      controller: scrollOf(f),
      child: RefreshIndicator(
        onRefresh: () => _reload(f, refreshThemes: false, force: true),
        key: ValueKey(
          'catalog-results-${paneName(pane)}-$slot-${level2Slug(level2)}',
        ),
        child: CustomScrollView(
          controller: scrollOf(f),
          // Qualified by both levels: a second-level page that has not been
          // visited yet must not inherit where the page next to it was scrolled
          // to, since the scrollable it replaces is filed under the same pane.
          key: PageStorageKey(
            'catalog-feed-${paneName(pane)}-$slot-${level2Slug(level2)}',
          ),
          slivers: [
            SliverToBoxAdapter(
              child: Padding(
                padding: EdgeInsets.fromLTRB(padding, 12, padding, 10),
                child: _sectionTitleAt(pane, slot, level2),
              ),
            ),
            // P0「进入即接近内容」：发现页首屏的一条续播横带。只在发现页、无搜索词时
            // 出现；数据为空时组件自身返回 SizedBox.shrink，不占首屏高度。
            if (pane == 0 && queryOf(pane).isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: padding),
                  child: ContinueWatchingBand(
                    runtime: widget.runtime,
                    library: _watchLibrary,
                    onContinue: _resumeFromBand,
                  ),
                ),
              ),
            // §4 的第二入口：榜单升成目的地之后入口深了一层，触控族用这张卡补回来。它借的
            // 只是内容——`rankBoard` 不吃 genre/theme，所以点它只换目的地，不写这两页的层。
            // 没有行可排（这运行时没有榜）的时候它自己不占位；搜索吃了两层，它也跟着不在。
            if (pane == 0 && !desktopHost && queryOf(pane).isEmpty)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(horizontal: padding),
                  child: RankEntryCard(
                    title: _rankEntryTitle,
                    entries: _ranking?.entries ?? const [],
                    onOpen: _openRanking,
                  ),
                ),
              ),
            if (f.refreshing || f.cachedAt != null || f.refreshError != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.symmetric(
                    horizontal: padding,
                    vertical: 12,
                  ),
                  child: Row(
                    children: [
                      if (f.refreshing)
                        const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          f.refreshError ??
                              (f.cachedAt != null
                                  ? (f.refreshing ? '已显示本地缓存，正在刷新…' : '已显示本地缓存')
                                  : '正在更新内容…'),
                        ),
                      ),
                      if (!f.refreshing)
                        TextButton(
                          onPressed: () => _reload(
                            f,
                            refreshThemes: false,
                            preserveContent: true,
                            force: true,
                          ),
                          child: Text(f.refreshError == null ? '刷新' : '重试刷新'),
                        ),
                    ],
                  ),
                ),
              ),
            if (f.loading)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                sliver: SliverGrid(
                  gridDelegate: catalogGridDelegateFor(
                    viewportWidth: viewportWidth,
                    compact: compact,
                    desktopHost: desktopHost,
                  ),
                  delegate: SliverChildBuilderDelegate(
                    (_, _) => Container(
                      decoration: BoxDecoration(
                        color: Theme.of(context)
                            .colorScheme
                            .surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                    childCount: 10,
                  ),
                ),
              ),
            if (!f.loading && f.items.isNotEmpty)
              SliverPadding(
                padding: EdgeInsets.symmetric(horizontal: padding),
                sliver: SliverGrid(
                  gridDelegate: catalogGridDelegateFor(
                    viewportWidth: viewportWidth,
                    compact: compact,
                    desktopHost: desktopHost,
                  ),
                  delegate: SliverChildBuilderDelegate((context, index) {
                    final drama = f.items[index];
                    // 鼠标族的第二眼：指针停住 1.5s 才出预览卡，出去 300ms 收，
                    // 移进预览卡就收回那句话。触控族不套这层——点卡本来就是进详情。
                    return HoverPeek(
                      enabled: desktopHost && pane == destination,
                      onShow: (anchor, sourceContext) =>
                          _showPeek(drama, anchor, sourceContext),
                      onLeave: _schedulePeekClose,
                      dismissWhenCovered: () =>
                          suggestionsPane == null && !_sortMenuOpen,
                      child: DramaCard(
                        drama: drama,
                        onTap: () => pushAppPage<void>(
                          context,
                          AppScreen.detail,
                          (_) => DetailPage(
                            runtime: widget.runtime,
                            initial: drama,
                          ),
                        ),
                      ),
                    );
                  }, childCount: f.items.length),
                ),
              ),
            if (!f.loading && f.items.isEmpty && f.error == null)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(40),
                  child: Column(
                    children: [
                      Icon(Icons.search_off_rounded, size: 42),
                      SizedBox(height: 14),
                      Text('暂时没有找到内容'),
                      SizedBox(height: 8),
                      Text('试试其他剧名、题材，或稍后刷新。'),
                    ],
                  ),
                ),
              ),
            if (f.error != null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(
                    children: [
                      const Icon(Icons.cloud_off_outlined, size: 32),
                      const SizedBox(height: 12),
                      Text('${f.error}', textAlign: TextAlign.center),
                      const SizedBox(height: 10),
                      OutlinedButton(
                        onPressed: f.items.isEmpty
                            ? () =>
                                  _reload(f, refreshThemes: false, force: true)
                            : () => _more(feed: f),
                        child: const Text('重试'),
                      ),
                    ],
                  ),
                ),
              ),
            if (!f.loading && f.cursor != null && f.error == null)
              SliverToBoxAdapter(
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Center(
                    child: f.loadingMore
                        ? const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              SizedBox(
                                width: 18,
                                height: 18,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              ),
                              SizedBox(width: 12),
                              Text('正在加载更多…'),
                            ],
                          )
                        : TextButton(
                            onPressed: () => _more(feed: f),
                            child: const Text('加载更多'),
                          ),
                  ),
                ),
              ),
            if (!f.loading && f.cursor == null && f.items.isNotEmpty)
              const SliverToBoxAdapter(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Center(child: Text('已加载全部内容')),
                ),
              ),
            const SliverToBoxAdapter(child: SizedBox(height: 24)),
          ],
        ),
      ),
    );
  }

  /// The frame the two pages share: the navigation, and the swipeable stack.
  /// 榜单 and 我的 are layered over the stack instead of replacing it, because
  /// unmounting the pages would throw away the rows and the scroll positions the
  /// whole feed layer exists to keep.
  Widget _shell(BuildContext context) => LayoutBuilder(
    builder: (context, size) {
      this.compact = size.maxWidth < 720;
      final wide = size.maxWidth >= 1100;
      final compact = this.compact;
      final pages = AutoTabsRouter.pageView(
        routes: tabRoutes,
        // A click on the sidebar has already decided where the viewer wants to
        // go, so the 300ms slide only delays the answer; the touch hosts keep
        // it, because the same pager settles a drag a finger ends mid-page.
        // `false` is the package's jump path -- the `Duration.zero` it is
        // documented as equivalent to asserts inside `DrivenScrollActivity`.
        animatePageTransition: !desktopHost,
        builder: (context, child, _) {
          _attachTabs(AutoTabsRouter.of(context));
          return child;
        },
      );
      // P2 结构性改版：4 tab 语义对齐原型「推荐 / 剧场 / 榜单 / 我的」。
      // 「推荐」是沉浸式竖屏 feed，走独立路由（见 _selectTab 的 index 0），
      // 不占用 catalog 的横滑 pane；「剧场」沿用现 catalog 浏览页（pane 0/1）。
      const destinations = [
        NavigationDestination(
          icon: Icon(Icons.play_circle_outlined),
          selectedIcon: Icon(Icons.play_circle),
          label: '推荐',
        ),
        NavigationDestination(
          icon: Icon(Icons.grid_view_outlined),
          selectedIcon: Icon(Icons.grid_view_rounded),
          label: '剧场',
        ),
        NavigationDestination(
          icon: Icon(Icons.leaderboard_outlined),
          selectedIcon: Icon(Icons.leaderboard),
          label: '榜单',
        ),
        NavigationDestination(
          icon: Icon(Icons.person_outline),
          selectedIcon: Icon(Icons.person),
          label: '我的',
        ),
      ];
      // 「推荐」在桌面是内容区覆盖层（feedOpen），移动端是独立路由没有选中态；
      // catalog 页(0/1)一律显示「剧场」选中，榜单/我的仍按 overlay 选中。
      final selected = feedOpen
          ? 0
          : rankOpen
          ? 2
          : mineOpen
          ? 3
          : 1;
      return CallbackShortcuts(
        bindings: _shortcutBindings,
        child: Scaffold(
          bottomNavigationBar: compact
              ? NavigationBar(
                  key: const ValueKey('catalog-tabs'),
                  selectedIndex: selected,
                  onDestinationSelected: _selectTab,
                  destinations: destinations,
                )
              : null,
          body: SafeArea(
            child: Row(
              children: [
                if (!compact) ...[
                  if (wide)
                    SizedBox(
                      width: 200,
                      child: Material(
                        color: Theme.of(context).colorScheme.surface,
                        child: Column(
                          children: [
                            const Padding(
                              padding: EdgeInsets.all(24),
                              child: Brand(),
                            ),
                            const SizedBox(height: 16),
                            for (
                              var index = 0;
                              index < destinations.length;
                              index++
                            )
                              Padding(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 12,
                                  vertical: 4,
                                ),
                                child: ListTile(
                                  key: ValueKey('catalog-tab-$index'),
                                  leading: destinations[index].icon,
                                  title: Text(destinations[index].label),
                                  selected: selected == index,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                  selectedTileColor: Theme.of(context)
                                      .colorScheme
                                      .primaryContainer,
                                  onTap: () => _selectTab(index),
                                ),
                              ),
                            const Spacer(),
                            Padding(
                              padding: const EdgeInsets.all(24),
                              child: Text(
                                '每一集，都值得期待。',
                                style: TextStyle(
                                  fontSize: 12,
                                  color: Theme.of(context)
                                      .colorScheme
                                      .onSurfaceVariant,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    )
                  else
                    NavigationRail(
                      selectedIndex: selected,
                      labelType: NavigationRailLabelType.selected,
                      onDestinationSelected: _selectTab,
                      destinations: [
                        for (final item in destinations)
                          NavigationRailDestination(
                            icon: item.icon,
                            selectedIcon: item.selectedIcon,
                            label: Text(item.label),
                          ),
                      ],
                    ),
                  VerticalDivider(
                    width: 1,
                    color: Theme.of(context).dividerColor,
                  ),
                ],
                Expanded(
                  // StackFit.expand, because the pages under 我的 are laid out but
                  // not painted -- and an offstage child contributes no size, so a
                  // loose Stack would collapse to nothing and take 我的 with it.
                  child: Stack(
                    fit: StackFit.expand,
                    children: [
                      ExcludeFocus(
                        excluding: _catalogLayerOpen,
                        child: ExcludeSemantics(
                          excluding: _catalogLayerOpen,
                          child: Offstage(
                            offstage: _catalogLayerOpen,
                            // Whatever the chip rows and the inner pages cannot spend
                            // -- no page that way inside this one -- is spent here,
                            // where the other page of the catalog waits.
                            child: NotificationListener<ScrollNotification>(
                              onNotification: _onNestedScroll,
                              child: pages,
                            ),
                          ),
                        ),
                      ),
                      if (feedOpen)
                        Positioned.fill(
                          // 开层时 unfocus 会把焦点退到 route scope，够不到
                          // shell 的 CallbackShortcuts；焦点必须落进 feed 子树，
                          // Esc 才能沿焦点链冒泡到「关最上层」。
                          child: Focus(
                            autofocus: true,
                            child: ImmersiveFeedPage(
                              key: const ValueKey('immersive-feed-layer'),
                              runtime: widget.runtime,
                            ),
                          ),
                        ),
                      if (rankOpen)
                        Positioned.fill(
                          child: RankingPage(
                            key: const ValueKey('rank-page'),
                            runtime: widget.runtime,
                            controller: ranking,
                          ),
                        ),
                      if (mineOpen)
                        Positioned.fill(
                          child: MyPage(
                            key: const ValueKey('my-page'),
                            runtime: widget.runtime,
                            onSettingsChanged: () {
                              settingsChanged = true;
                            },
                          ),
                        ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  );

  /// 这一页的键盘。绑在整个界面上而不是绑在滑动的页面上：焦点可以在目的地栏，可以
  /// 在两行筛选，也可以在卡面——快捷键要在这种地方都答话。
  ///
  /// 播放页的 `F` 是全画面，在另一个路由的子树里，不会和这里相遇；搜索框拿到焦点时
  /// 两枚单键都让路（`_hotkey`），因为那里的一个字母不该是一次开关。
  Map<ShortcutActivator, VoidCallback> get _shortcutBindings => {
    const SingleActivator(LogicalKeyboardKey.escape): _closeOverlays,
    if (desktopHost) ...{
      const SingleActivator(LogicalKeyboardKey.keyF): _hotkey(
        () => _openFilterPage(destination),
      ),
      const SingleActivator(LogicalKeyboardKey.keyO): _hotkey(
        () => sortMenuKey.currentState?.toggle(),
      ),
    },
  };

  /// The tabs router is only reachable from inside its own builder, and it is
  /// the single thing allowed to change pages -- a swipe settles into it, and a
  /// tap on the navigation asks it.
  void _attachTabs(TabsRouter value) {
    if (identical(tabs, value)) return;
    tabs?.removeListener(_onTabChanged);
    tabs = value;
    value.addListener(_onTabChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _onTabChanged();
    });
  }

  /// The same, for one page's own first level. A page that has never been on
  /// screen starts its router at its first slot, so whatever that page's level
  /// actually holds has to be filed into the router before the viewer sees it.
  void _attachInnerTabs(int pane, TabsRouter value) {
    if (identical(innerTabs[pane], value)) return;
    innerTabs[pane]?.removeListener(innerChanged[pane]!);
    innerTabs[pane] = value;
    value.addListener(innerChanged[pane]!);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) _syncInnerIndex(pane);
    });
  }

  /// Put that page's router on the slot its own level says. A page reaches this
  /// from the other side of the catalog too -- 类型 is shared, so a pick over
  /// there names a page here -- and the router is the only thing allowed to say
  /// which page is on screen.
  void _syncInnerIndex(int pane) {
    final tabs = innerTabs[pane];
    if (tabs == null) return;
    final wanted = slotSets[pane]!.indexOf(slotOfPane(pane));
    if (wanted == -1 || wanted == tabs.activeIndex) return;
    tabs.setActiveIndex(wanted);
  }

  /// The router settled somewhere else -- a swipe inside the page, or a tap on
  /// one of its own chips -- so the level of that page is what changes.
  void _onInnerTabChanged(int pane) {
    final tabs = innerTabs[pane];
    if (tabs == null) return;
    final slot = slotSets[pane]![tabs.activeIndex];
    if (slot == slotOfPane(pane)) return;
    _applySlot(pane, slot);
  }

  /// A tap on one of a page's own first-level chips is a page change, not a
  /// filter change. The level moves and the router is filed to match, which is
  /// the only way a chip and a swipe can end on the same page: the router never
  /// hears a second answer for the choice already made, because the level it
  /// would report is the one just written.
  void _gotoSlot(int pane, String slot) {
    if (slot == genre) return;
    _applySlot(pane, slot);
    // 一级 is shared, so both pages follow the value the way their own chip would
    // have moved them -- whichever one the viewer lands on is already on it.
    _syncInnerIndex(0);
    _syncInnerIndex(1);
  }

  /// What a page's own level moving costs: the shared value is written, and the
  /// record it names is either shown -- when that page is the one on screen --
  /// or re-armed for the next time it is.
  void _applySlot(int pane, String slot) {
    setState(() => _writeSlot(slot));
    // The theme belonged to the type that just went away, so this page's own
    // second-level pager has to be put back on 全部 -- the page the level now
    // names, not the one the viewer left behind.
    _syncLevelIndex(pane, slot);
    if (pane != destination) {
      _rearmFeed(feedOf(pane));
      return;
    }
    // Entering one of this page's own first-level pages shows what it already
    // holds and asks for nothing: unlike a trip to 我的, nothing about this
    // record's request changed while it was away, so the rows and the offset
    // it was left at are the answer. A slot never opened yet takes the load
    // path below the visited check, which is cache-first.
    _switchFeed(keepAlive: true, refresh: false);
  }

  /// What the shared 一级 actually is, written once the page is agreed. 题材 is a
  /// child of the type, so leaving one drops the theme picked inside it rather
  /// than carrying an id that belongs to a different parent over to the next
  /// page; the children of the type being entered are asked for only when
  /// nobody has fetched them yet -- a type already walked keeps its own rail.
  void _writeSlot(String slot) {
    final clearedTheme = theme != null;
    genre = slot;
    // 详情页的标签 chip 要把这部剧的题材词映射成 id，只能对着这一页正在用的那张
    // 词表映射：词表按类型发布，换一型就是另一张表。
    catalogThemeHandoff.genre = slot;
    theme = null;
    // L2′ 和 题材 同一个父亲：换了类型，那些 `cate_*` 就不再指这一页的东西了，
    // 所以跟着归零——规格要的是同一条语义，不是第二套重置规则。
    dims.clear();
    final bucket = themesOf(slot);
    if (bucket.values.isEmpty && !bucket.loading && bucket.error == null) {
      unawaited(_loadThemes(slot));
    }
    // 清空不是静默发生的：二级词表跟着一级换了，被丢掉的题材要说出来。延到
    // 本帧之后，避免在 setState 回调里再动 ScaffoldMessenger 的状态。
    if (clearedTheme) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _explain('二级词表已更新，已选题材已清空');
      });
    }
  }

  /// Where a page's second level actually is, written once its own pager settles
  /// or one of its chips is tapped. 题材 is the only second level a catalog page
  /// has; the empty id is 全部, which means that type unfiltered.
  void _writeLevel2(String id) => theme = id.isEmpty ? null : id;

  /// The second-level pager of the page on screen settled somewhere new. A chip
  /// tap goes through [_selectFilter] and never reaches here; this is the swipe,
  /// and like a swipe between first-level pages it is a look at what the new
  /// page already holds rather than a reason to ask the upstream again.
  void _onLevel2PageChanged(int pane, String slot, int index) {
    if (pane != destination || slot != slotOfPane(pane)) return;
    final options = level2Options(pane, slot);
    if (!options.asMap().containsKey(index)) return;
    final id = options[index].id;
    if (id == level2At(pane, slot)) return;
    setState(() => _writeLevel2(id));
    _switchFeed(keepAlive: true, refresh: false);
    _scheduleMore(feed);
  }

  /// Put a page's second-level pager on the option its own level names. A pick
  /// from the chip row, and a type change that drops the theme with the type it
  /// belonged to, both move the list without a swipe -- so the pager has to be
  /// told, or it would sit on the page the viewer left.
  void _syncLevelIndex(int pane, String slot) {
    // Deferred to the frame that lays the new shape out: entering a type swaps
    // its children in for the last one's, and a jump asked for before that would
    // be clamped by the page count of the list being left.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || slot != slotOfPane(pane)) return;
      final controller = levelScroll[pane]![slot];
      if (controller == null || !controller.hasClients) return;
      final wanted = level2IndexOf(pane, slot);
      if ((controller.page ?? controller.initialScrollOffset).roundToDouble() ==
          wanted.toDouble()) {
        return;
      }
      controller.jumpToPage(wanted);
    });
  }

  /// Ask for the rows of a second-level page as it is laid out, when nothing has
  /// ever been asked of it: a swipe spreads the theme next door on screen while
  /// the drag is still moving, and a page never entered has no rows to show for
  /// it. The same debounce a tap waits out, so a long flick along the level costs
  /// the request for the page it lands on rather than one for each it passed.
  void _enterLevel2(_ThemeFeed target) {
    if (_level2Asked(target) ||
        (feedFilterTimer[target.key]?.isActive ?? false)) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || _level2Asked(target)) return;
      setState(() => target.loading = true);
      feedFilterTimer[target.key] = Timer(_switchWait, () {
        if (mounted &&
            identical(feeds[target.key], target) &&
            !target.visited) {
          unawaited(_reload(target, refreshThemes: false));
        }
      });
    });
  }

  static bool _level2Asked(_ThemeFeed target) =>
      target.visited ||
      target.left ||
      target.loading ||
      target.refreshing ||
      target.error != null ||
      target.items.isNotEmpty;

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !_hasOverlays,
    onPopInvokedWithResult: (didPop, _) {
      if (!didPop) _closeOverlays();
    },
    // This scope must sit above the catalog's nested Router. Inside it, Back
    // belongs to the tab route; outside, it belongs to the app's Catalog route.
    child: Router(routerDelegate: router.delegate()),
  );
}

/// The routed frame. `Router` re-renders its routed tree only when its own
/// delegate reports a change, so the shell watches the revision every `setState`
/// bumps instead of relying on a rebuild arriving from above.
class _CatalogShell extends StatelessWidget {
  final _LibraryPageState state;
  const _CatalogShell(this.state);
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: state.viewRev,
    builder: (context, _, _) => state._shell(context),
  );
}

/// One routed catalog page, kept alive so the other one stays visible in the
/// middle of a swipe and its rows survive the trip. Its own first level is the
/// tabs router inside it, so the band above that router is laid out once for
/// whichever page of it is on screen.
class _CatalogPane extends StatelessWidget {
  final _LibraryPageState state;
  final int pane;
  const _CatalogPane({required this.state, required this.pane});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: state.viewRev,
    builder: (context, _, _) => LayoutBuilder(
      builder: (context, constraints) => state._pane(
        pane,
        // The same rule the shell laid itself out by, from the same measure: a
        // page must not read as a phone while the navigation still is a rail.
        state.compact,
        constraints.maxWidth,
      ),
    ),
  );
}

/// One first-level page of one catalog page -- 推荐, or 漫剧. It is routed, so a
/// swipe inside the page lands on it the same way a chip tap does, and its rows
/// come from the feed record filed under that same slot.
class _CatalogSlot extends StatelessWidget {
  final _LibraryPageState state;
  final int pane;
  final String slot;
  const _CatalogSlot({
    required this.state,
    required this.pane,
    required this.slot,
  });
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: state.viewRev,
    builder: (context, _, _) => LayoutBuilder(
      builder: (context, constraints) =>
          state._slotPage(pane, slot, state.compact, constraints.maxWidth),
    ),
  );
}

/// Everything one feed of the catalog owns: its rows, where its pagination got
/// to, and the requests still in flight for it. One of these exists per feed the
/// viewer has opened, so a theme they come back to is the same list they left
/// rather than a fresh request that starts at the top.
class _ThemeFeed {
  final String key;
  final int pane;

  /// Which first-level page of that pane asked for these rows: 类型, the level
  /// both pages share. The list and its scroll position belong to this page and
  /// to the second-level page inside it, not to the pane.
  final String slot;

  /// Which second-level page inside that first-level page these rows are: a
  /// 题材, or 全部 for that type unfiltered. It is the level the viewer swipes
  /// through innermost, so each of them keeps its own rows.
  final String level2;
  _ThemeFeed(this.key, this.pane, this.slot, this.level2);
  final items = <Drama>[];
  CatalogRequestScope scope = CatalogRequestScope();
  CatalogPage? firstPage;
  String? cursor;
  Object? error;
  String? refreshError;
  DateTime? cachedAt;
  int revision = 0, emptyPages = 0;
  double scroll = 0;
  bool loading = true,
      loadingMore = false,
      refreshing = false,
      autoPaused = false,
      visited = false;

  /// Left with its first page still in flight, so its request was cancelled and
  /// nothing landed. It is not asked again until the viewer returns to the page
  /// it belongs to -- otherwise the level it was just swiped away from would
  /// spend a second request on the very call that was cancelled.
  bool left = false;
}

/// The children of one type, and the request that fills them. One of these per
/// 类型: a swipe lays the neighbour page out too, and it has to show its own
/// rail instead of the current type's -- or lose it to a re-load the moment the
/// viewer comes back.
class _ThemeBucket {
  List<CatalogFilter> values = const [];

  /// The whole panel the type answered with, 主题 included: upstream's
  /// `selector_rows` is one request, and the second row and L2′ are two readings
  /// of it. Empty for a runtime that only publishes the 题材 row.
  List<CatalogDim> rows = const [];

  /// A request came back and said something. An empty row list from a type that
  /// has one is 缺行 -- the state that draws 「现在重试」-- which is a different
  /// thing from a type nobody has asked about yet.
  bool asked = false;

  CatalogRequestScope scope = CatalogRequestScope();
  int revision = 0;
  String? requested;
  bool loading = false;
  String? error;
}

/// [_LibraryPageState] 与入口页之间的绑定实现：每个 setter 都委托回发现页自己的
/// 筛选写入方法，入口页因此不造第二套语义。[pane] 由按下入口 chip 的那一行给出，
/// 两页各有自己的行，键盘触发也只落到可见的那一页。
class _PaneFilterBinding implements DiscoverFilterBinding {
  final _LibraryPageState state;
  final int pane;
  const _PaneFilterBinding(this.state, this.pane);

  @override
  String get genre => state.genre;
  @override
  String? get theme => state.theme;
  @override
  Map<String, List<String>> get dims => state.dims;
  @override
  String get sort => state.sortFor(pane, state.slotOfPane(pane));
  @override
  void selectGenre(String genre) => state._selectFilter('genre', genre, pane);
  @override
  void selectTheme(String themeId) =>
      state._selectFilter('theme', themeId, pane);
  @override
  void pickDim(String dimKey, String? itemId) =>
      state._pickDim(dimKey, itemId, pane);
  @override
  void selectSort(String sort) => state._selectFilter('sort', sort, pane);
  @override
  void clearAll() => state._reQuery(() {
    state.theme = null;
    state.dims.clear();
  }, pane);
}
