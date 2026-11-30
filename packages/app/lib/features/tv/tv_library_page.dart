import 'dart:async';

import 'package:auto_route/auto_route.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_tv/hongguo_tv.dart';

import '../../localization/application_name.dart';
import '../../navigation/app_navigation.dart';
import '../../personal/personal_library.dart';
import '../../personal/resume_detail.dart';
import '../../platform/runtime.dart';
import '../my_page.dart';
import '../player_page.dart';
import 'tv_feed_page.dart';
import 'tv_ranking_page.dart';

/// A local router keeps the TV catalog isolated from the host's mobile routes.
class TvLibraryPage extends StatefulWidget {
  final AppRuntime runtime;
  const TvLibraryPage({super.key, required this.runtime});
  @override
  State<TvLibraryPage> createState() => _TvLibraryPageState();
}

class _TvLibraryPageState extends State<TvLibraryPage> {
  late final router = RootStackRouter.build(
    routes: [
      NamedRouteDef(
        name: 'TvCatalogShell',
        path: '/',
        initial: true,
        builder: (_, _) => _TvSidebarShell(runtime: widget.runtime),
        children: [
          // 首页(index 0) + 短剧/漫剧/AI 短剧(index 1/2/3) 四个内容目的地
          // 共用 _TvGenrePage；索引 0 即首页，继续观看 Hero 由它承接。
          for (var i = 0; i < 4; i++)
            NamedRouteDef(
              name: _sidebarRoutes[i],
              path: 'catalog-$i',
              builder: (_, data) => _TvSidebarPane(
                index: i,
                args: data.argsAs<_SidebarArgs>(),
                child: _TvGenrePage(
                  runtime: widget.runtime,
                  index: i,
                  activeSection: data.argsAs<_SidebarArgs>().active,
                ),
              ),
              children: [
                NamedRouteDef(
                  name: 'TvThemeFeed',
                  path: 'feed/:id',
                  usesPathAsKey: true,
                  builder: (_, data) {
                    final args = data.argsAs<_FeedArgs>();
                    return TvFeedPage(
                      key: args.pageKey,
                      runtime: widget.runtime,
                      genre: args.genre,
                      theme: args.theme,
                      routeId: args.id,
                      active: args.active,
                      searchQuery: args.searchQuery,
                    );
                  },
                ),
              ],
            ),
          NamedRouteDef(
            name: _sidebarRoutes[4],
            path: 'ranking',
            builder: (_, data) => _TvSidebarPane(
              index: 4,
              args: data.argsAs<_SidebarArgs>(),
              child: TvRankingPage(
                runtime: widget.runtime,
                routeId: _sidebarRoutes[4],
                active: data.argsAs<_SidebarArgs>().activeRoute,
              ),
            ),
          ),
          // 本地缓存已从一级目的地移除（MyPage 内保留 shortcut，不在此新建）。
          NamedRouteDef(
            name: _sidebarRoutes[5],
            path: 'my',
            builder: (_, data) => _TvSidebarPane(
              index: 5,
              args: data.argsAs<_SidebarArgs>(),
              child: MyPage(runtime: widget.runtime),
            ),
          ),
        ],
      ),
    ],
  );
  @override
  void initState() {
    super.initState();
    unawaited(router.replaceAll([const NamedRoute('TvCatalogShell')]));
  }

  @override
  void dispose() {
    router.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) =>
      Router(routerDelegate: router.delegate());
}

// 目的地真值：首页(0) / 短剧(1) / 漫剧(2) / AI 短剧(3) / 榜单(4) / 我的(5)。
// 本地缓存已从一级移除；routeId 与 index 解耦，'TvRanking' 字符串保持不变。
const _sidebarRoutes = [
  'TvHome',
  'TvShortCatalog',
  'TvComicCatalog',
  'TvAiCatalog',
  'TvRanking',
  'TvMy',
];

class _SidebarArgs {
  final ValueNotifier<int> active;

  /// §3 的 TvRankingPage.active 是 `ValueNotifier<String>`（routeId 判定），
  /// 而 active 是侧栏索引 int；这里并挂一枚随索引同步的 routeId 通知器。
  final ValueNotifier<String> activeRoute;
  final FocusScopeNode focus;
  final VoidCallback exitLeft;
  const _SidebarArgs(this.active, this.activeRoute, this.focus, this.exitLeft);
}

class _TvSidebarPane extends StatelessWidget {
  final int index;
  final _SidebarArgs args;
  final Widget child;
  const _TvSidebarPane({
    required this.index,
    required this.args,
    required this.child,
  });
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: args.active,
    builder: (_, selected, child) => TickerMode(
      enabled: selected == index,
      child: TvPaneBoundary(
        exitLeft: args.exitLeft,
        child: FocusScope(node: args.focus, child: child!),
      ),
    ),
    child: child,
  );
}

class _TvSidebarShell extends StatefulWidget {
  final AppRuntime runtime;
  const _TvSidebarShell({required this.runtime});
  @override
  State<_TvSidebarShell> createState() => _TvSidebarShellState();
}

class _TvSidebarShellState extends State<_TvSidebarShell> {
  static const labels = ['首页', '短剧', '漫剧', 'AI 短剧', '榜单', '我的'];
  final selected = ValueNotifier(0);
  late final activeRoute = ValueNotifier<String>(_sidebarRoutes[0]);
  final nav = List.generate(6, (i) => FocusNode(debugLabel: 'nav-$i'));
  // 主题入口独立于 6 个目的地索引，不进 nav[]，不碰两次 Back 的层级。
  final themeNode = FocusNode(debugLabel: 'tv-theme-toggle');

  /// 深色 / 浅色之间切换并即时持久化。主题模式本身由全局 appSettingsProvider
  /// 广播给 MaterialApp，这里只负责写入；虚线值（system）按当前亮度取反。
  Future<void> _toggleTheme() async {
    final runtime = widget.runtime;
    if (runtime is! ConfigurableRuntime) return;
    final current = runtime.settings.themeMode;
    final brightness = Theme.of(context).brightness;
    final isDark = current == 'dark' ||
        (current != 'light' && brightness == Brightness.dark);
    final next = isDark ? 'light' : 'dark';
    try {
      await runtime.saveSettings(runtime.settings.copyWith(themeMode: next));
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(next == 'dark' ? '已切换到深色' : '已切换到浅色')),
        );
      }
    } catch (_) {
      // 存储失败时保持原主题，不给遥控留下无反馈的空按。
    }
  }
  final panes = List.generate(
    6,
    (i) => FocusScopeNode(
      debugLabel: 'tv-pane-$i',
      directionalTraversalEdgeBehavior: TraversalEdgeBehavior.stop,
    ),
  );
  final remembered = <int, FocusNode>{};
  late final routes = [
    for (var i = 0; i < 6; i++)
      NamedRoute<_SidebarArgs>(
        _sidebarRoutes[i],
        args: _SidebarArgs(selected, activeRoute, panes[i], _exitLeft),
      ),
  ];
  TabsRouter? tabs;

  @override
  void initState() {
    super.initState();
    FocusManager.instance.addListener(_rememberFocus);
  }

  void _rememberFocus() {
    final focus = FocusManager.instance.primaryFocus;
    if (focus != null &&
        focus != panes[selected.value] &&
        focus.ancestors.contains(panes[selected.value])) {
      remembered[selected.value] = focus;
    }
  }

  void _change(int index) {
    if (selected.value == index) return;
    setState(() {
      selected.value = index;
      activeRoute.value = _sidebarRoutes[index];
      tabs?.setActiveIndex(index);
    });
  }

  void _exitLeft() {
    _rememberFocus();
    nav[selected.value].requestFocus();
  }

  void _enterRight() {
    final index = selected.value, previous = remembered[selected.value];
    if (previous?.context != null && previous!.canRequestFocus) {
      previous.requestFocus();
    } else {
      // A removed/off-screen card must not reset a genre to its first theme.
      // Prefer the selected control before falling back to ordinary traversal.
      for (final candidate in panes[index].descendants) {
        final control = candidate.context
            ?.findAncestorWidgetOfExactType<TvFocusable>();
        if (candidate.canRequestFocus && control?.selected == true) {
          candidate.requestFocus();
          return;
        }
      }
      panes[index].requestFocus();
      if (panes[index].focusedChild == null) panes[index].nextFocus();
    }
  }

  @override
  void dispose() {
    FocusManager.instance.removeListener(_rememberFocus);
    themeNode.dispose();
    for (final node in nav) {
      node.dispose();
    }
    for (final node in panes) {
      node.dispose();
    }
    selected.dispose();
    activeRoute.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AutoTabsRouter(
    routes: routes,
    duration: Duration.zero,
    transitionBuilder: (_, child, _) => child,
    builder: (context, child) {
      tabs = AutoTabsRouter.of(context);
      return Scaffold(
        body: SafeArea(
          child: TvNavigation(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(28, 28, 28, 12),
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  SizedBox(
                    // 10-foot UI 在 Android TV 把系统字号放大到 1.3~1.5x 时，
                    // 固定 170 会让「切换主题」入口与底部 D-pad 提示溢出被裁。
                    // 侧栏随字体缩放同比放宽；居中区是 Expanded，收窄有限，
                    // 但换来放大字号下入口/提示都完整可见可达。
                    width: 170 * MediaQuery.textScalerOf(context).scale(1.0),
                    child: FocusTraversalGroup(
                      child: ListView(
                        children: [
                          Padding(
                            padding: const EdgeInsets.all(12),
                            child: Text(
                              '${ApplicationName.of(context)} TV',
                              style: const TextStyle(
                                fontSize: 24,
                                fontWeight: FontWeight.bold,
                              ),
                            ),
                          ),
                          // 6 个一级目的地（首页/短剧/漫剧/AI 短剧/榜单/我的）
                          // 顺序真值见 _sidebarRoutes；主题入口独立于 nav[]，
                          // nav/panes/routes/remembered 仍按 index 0..5 对齐。
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 4, 12, 4),
                            child: Text(
                              '分类',
                              semanticsLabel: '分类入口',
                              style: TextStyle(
                                fontSize: 16,
                                fontWeight: FontWeight.bold,
                                color: Theme.of(context).colorScheme.primary,
                              ),
                            ),
                          ),
                          for (var i = 0; i < labels.length; i++)
                            Focus(
                              canRequestFocus: false,
                              onKeyEvent: (_, event) {
                                if (event is KeyUpEvent) {
                                  return KeyEventResult.ignored;
                                }
                                final key = event.logicalKey;
                                if (key == LogicalKeyboardKey.arrowRight) {
                                  _enterRight();
                                  return KeyEventResult.handled;
                                }
                                  if (key == LogicalKeyboardKey.arrowUp ||
                                      key == LogicalKeyboardKey.arrowDown) {
                                    final next =
                                        i +
                                        (key == LogicalKeyboardKey.arrowUp
                                            ? -1
                                            : 1);
                                    if (next >= 0 && next < nav.length) {
                                      nav[next].requestFocus();
                                    } else if (key ==
                                            LogicalKeyboardKey.arrowDown &&
                                        i == nav.length - 1) {
                                      // 最后一个目的地向下落到主题入口（不在
                                      // nav[] 里），D-pad 全程可达且不改索引。
                                      themeNode.requestFocus();
                                    }
                                    return KeyEventResult.handled;
                                  }
                                if (key == LogicalKeyboardKey.arrowLeft) {
                                  return KeyEventResult.handled;
                                }
                                return KeyEventResult.ignored;
                              },
                              child: TvFocusable(
                                label: labels[i],
                                focusNode: nav[i],
                                autofocus: i == 0,
                                selected: selected.value == i,
                                onActivate: () => _change(i),
                                onFocusChange: (focused) {
                                  if (focused) _change(i);
                                },
                                child: Padding(
                                  padding: const EdgeInsets.all(12),
                                  child: Text(
                                    labels[i],
                                    style: const TextStyle(fontSize: 21),
                                  ),
                                ),
                              ),
                            ),
                          // 主题入口：D-pad 从最后一个目的地向下可达，独立于
                          // nav[] 与两次 Back 层级；确认键在深/浅之间切换并持久化。
                          Focus(
                            canRequestFocus: false,
                            onKeyEvent: (_, event) {
                              if (event is KeyUpEvent) {
                                return KeyEventResult.ignored;
                              }
                              final key = event.logicalKey;
                              if (key == LogicalKeyboardKey.arrowUp) {
                                nav.last.requestFocus();
                                return KeyEventResult.handled;
                              }
                              if (key == LogicalKeyboardKey.arrowDown ||
                                  key == LogicalKeyboardKey.arrowLeft ||
                                  key == LogicalKeyboardKey.arrowRight) {
                                return KeyEventResult.handled;
                              }
                              return KeyEventResult.ignored;
                            },
                            child: TvFocusable(
                              key: const ValueKey('tv-theme-toggle'),
                              label: '切换主题',
                              focusNode: themeNode,
                              onActivate: _toggleTheme,
                              child: Padding(
                                padding: const EdgeInsets.all(12),
                                // 10-foot UI 在系统字号放大到 1.5x 时，固定宽
                                // 侧栏(170)里「图标 + 间距 + 切换主题」会溢出。
                                // 让文字可收缩省略，图标与入口始终可见可达。
                                child: Row(
                                  mainAxisSize: MainAxisSize.min,
                                  children: [
                                    Icon(
                                      Theme.of(context).brightness ==
                                              Brightness.dark
                                          ? Icons.dark_mode_outlined
                                          : Icons.light_mode_outlined,
                                      size: 20,
                                    ),
                                    const SizedBox(width: 10),
                                    const Flexible(
                                      child: Text(
                                        '切换主题',
                                        style: TextStyle(fontSize: 18),
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.fromLTRB(12, 8, 12, 12),
                            child: Text(
                              '上下切换栏目\n向右进入 · 向左返回',
                              style: TextStyle(
                                fontSize: 16,
                                color: Theme.of(context)
                                    .colorScheme
                                    .onSurface
                                    .withValues(alpha: 0.7),
                              ),
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 24),
                  Expanded(child: child),
                ],
              ),
            ),
          ),
        ),
      );
    },
  );
}

class _FeedArgs {
  final String genre, id;
  final String? theme;
  final ValueNotifier<String> active;
  final ValueNotifier<String>? searchQuery;
  final GlobalKey pageKey = GlobalKey();
  _FeedArgs(this.genre, this.id, this.active, {this.theme, this.searchQuery});
}

/// TV 首页「继续观看」Hero。卡片本身就是焦点目标：描边/辉光/缩放完全复用
/// [TvFocusable]，聚焦时在同一张卡内展开剧名/集数/进度，不另建预览浮层。
class _ContinueWatchingHero extends StatefulWidget {
  final WatchRecord record;
  final VoidCallback onActivate;
  const _ContinueWatchingHero({
    required this.record,
    required this.onActivate,
  });
  @override
  State<_ContinueWatchingHero> createState() => _ContinueWatchingHeroState();
}

class _ContinueWatchingHeroState extends State<_ContinueWatchingHero> {
  final node = FocusNode(debugLabel: 'tv-continue-hero');
  bool focused = false;

  void _onFocusChange(bool value) {
    if (!mounted || focused == value) return;
    setState(() => focused = value);
  }

  @override
  void dispose() {
    node.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final record = widget.record;
    final progress = record.completed
        ? '已看完，可重看'
        : '观看至 ${record.positionMs ~/ 60000}:'
            '${((record.positionMs ~/ 1000) % 60).toString().padLeft(2, '0')}';
    // 固定高度：焦点展开详情时不推动下方题材 rail，避免焦点几何来回跳动。
    return Padding(
      padding: const EdgeInsets.only(bottom: 10),
      child: TvFocusable(
        key: const ValueKey('tv-continue-hero'),
        focusNode: node,
        label: '继续观看 ${record.drama.title}',
        onActivate: widget.onActivate,
        onFocusChange: _onFocusChange,
        child: Container(
          key: const ValueKey('tv-continue-hero-card'),
          width: double.infinity,
          height: 92,
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Row(
                children: [
                  Icon(
                    Icons.play_circle_fill,
                    color: Theme.of(context).colorScheme.primary,
                  ),
                  const SizedBox(width: 10),
                  const Text(
                    '继续观看',
                    style: TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              if (focused)
                Text(
                  '${record.drama.title} · 第 ${record.episode} 集 · $progress',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 17),
                )
              else
                const Text(
                  '按确认继续观看',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(fontSize: 15),
                ),
            ],
          ),
        ),
      ),
    );
  }
}

class _TvGenrePage extends StatefulWidget {
  final AppRuntime runtime;
  final int index;
  final ValueNotifier<int> activeSection;
  const _TvGenrePage({
    required this.runtime,
    required this.index,
    required this.activeSection,
  });
  @override
  State<_TvGenrePage> createState() => _TvGenrePageState();
}

class _TvGenrePageState extends State<_TvGenrePage> {
  static const genres = ['short_play', 'comic_series', 'ai_series'];
  static const labels = ['首页', '短剧', '漫剧', 'AI 短剧', '榜单', '我的'];
  final nodes = <String, FocusNode>{};
  final themes = <String, List<CatalogFilter>>{};
  final selectedThemes = <String, String>{};
  final queries = {for (final genre in genres) genre: ValueNotifier('')};
  final active = ValueNotifier('short_play:');
  final search = TextEditingController();
  List<PageRouteInfo>? routes;
  bool themesLoading = false;
  String? themesError;
  final routeIds = <String>[];
  final mountedRoutes = <String>{};
  TabsRouter? tabs;
  int get section => widget.index;
  late String lastRouteId;
  late final PersonalLibrary library;
  // 首页(0)也落在 short_play；短剧/漫剧/AI 短剧(index 1/2/3)依次映射三档题材。
  String get genre => genres[(section - 1).clamp(0, 2)];
  String get selected => selectedThemes[genre] ?? '';
  FocusNode node(String id) =>
      nodes.putIfAbsent(id, () => FocusNode(debugLabel: id));

  @override
  void initState() {
    super.initState();
    lastRouteId = '$genre:';
    active.value = lastRouteId;
    library = personalLibraryFor(widget.runtime);
    library.addListener(_libraryChanged);
    widget.activeSection.addListener(_sidebarChanged);
    _registerRoutes(const []);
    unawaited(_initialize());
  }

  void _registerRoutes(List<CatalogFilter> values) {
    // Append only: existing route indexes, list state and search stay stable.
    final registered = [...?routes];
    for (final theme in ['', '__search__', ...values.map((v) => v.id)]) {
      final id = '$genre:$theme';
      if (routeIds.contains(id)) continue;
      routeIds.add(id);
      registered.add(
        NamedRoute<_FeedArgs>(
          'TvThemeFeed',
          params: {'id': id},
          args: _FeedArgs(
            genre,
            id,
            active,
            theme: theme.isEmpty || theme == '__search__' ? null : theme,
            searchQuery: theme == '__search__' ? queries[genre] : null,
          ),
        ),
      );
    }
    routes = registered;
  }

  Future<void> _initialize() async {
    if (themesLoading) return;
    setState(() {
      themesLoading = true;
      themesError = null;
    });
    try {
      final values = await widget.runtime.catalog.themes(genre);
      if (!mounted) return;
      final ids = <String>{};
      final valid = values
          .where((v) => v.id.isNotEmpty && v.name.isNotEmpty && ids.add(v.id))
          .toList();
      setState(() {
        themes[genre] = valid;
        _registerRoutes(valid);
      });
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        final index = routeIds.indexOf(lastRouteId);
        if (index >= 0 && tabs?.activeIndex != index) {
          tabs?.setActiveIndex(index);
        }
      });
    } catch (_) {
      if (mounted) setState(() => themesError = '题材加载失败');
    } finally {
      if (mounted) setState(() => themesLoading = false);
    }
  }

  void _activate(String id) {
    lastRouteId = id;
    active.value = widget.activeSection.value == section ? id : '';
    final index = routeIds.indexOf(id);
    if (index >= 0) tabs?.setActiveIndex(index);
  }

  void _selectTheme(String id) {
    if (selected == id && active.value == '$genre:$id') return;
    setState(() {
      selectedThemes[genre] = id;
    });
    _activate('$genre:$id');
  }

  void _sidebarChanged() {
    active.value = widget.activeSection.value == section ? lastRouteId : '';
  }

  void _libraryChanged() {
    if (mounted) setState(() {});
  }

  /// 新首页(index 0)承接继续观看 Hero：取历史里最近一条未完成记录；
  /// 短剧/漫剧/AI 短剧等内容目的地不再挂载 Hero。widget.index==0 即首页。
  WatchRecord? get heroRecord {
    if (widget.index != 0) return null;
    for (final record in library.history) {
      if (!record.completed) return record;
    }
    return null;
  }

  Future<void> _continueHero(WatchRecord record) async {
    final previous = FocusManager.instance.primaryFocus;
    try {
      final plan = await resolveResumeDetail(widget.runtime, record);
      if (!mounted) return;
      await pushAppPage<void>(
        context,
        AppScreen.player,
        (_) => PlayerPage(
          runtime: widget.runtime,
          detail: plan.detail,
          initialPosition: plan.start,
          initialOffset: plan.offset,
          cachedOnly: record.local,
          cachedQuality: record.quality,
        ),
      );
    } catch (_) {
      // 续播不可达时焦点留在 Hero 本身，不给遥控留下无目标的空白页。
    }
    if (mounted && previous?.context != null) {
      await WidgetsBinding.instance.endOfFrame;
      if (mounted) previous!.requestFocus();
    }
  }

  Widget _hero() {
    final record = heroRecord;
    if (record == null) return const SizedBox.shrink();
    return _ContinueWatchingHero(
      record: record,
      onActivate: () => unawaited(_continueHero(record)),
    );
  }

  Future<void> _searchDialog() async {
    final requestedGenre = genre;
    search.text = queries[requestedGenre]!.value;
    // TvNavigation hands a single-line box's 上下 back to the remote, but from
    // inside a modal its geometric move only ever found the button below — 向上
    // from this box landed nowhere. So the box walks the dialog's own ring: 下
    // to 取消, 上 wraps to 搜索, and both activate on 确认. 左右 stay caret keys
    // and 返回 still closes the dialog. The node comes from this page's registry
    // rather than living here: showDialog resolves while the dialog is still
    // animating out, and a node thrown away in that window is one the
    // TextField rebuilds against.
    final field = node('tv-search-field');
    field.onKeyEvent = (focus, event) {
      final where = focus.context;
      if (where == null || !focus.hasFocus) return KeyEventResult.ignored;
      if (event is! KeyDownEvent) return KeyEventResult.ignored;
      if (event.logicalKey == LogicalKeyboardKey.escape) {
        Navigator.of(where).pop();
        return KeyEventResult.handled;
      }
      final forward = switch (event.logicalKey) {
        LogicalKeyboardKey.arrowDown => true,
        LogicalKeyboardKey.arrowUp => false,
        _ => null,
      };
      if (forward == null) return KeyEventResult.ignored;
      final ring = FocusScope.of(where);
      forward ? ring.nextFocus() : ring.previousFocus();
      return KeyEventResult.handled;
    };
    final result = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text('搜索${labels[section]}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            TextField(
              autofocus: true,
              focusNode: field,
              controller: search,
              textInputAction: TextInputAction.search,
              onSubmitted: (value) => Navigator.pop(context, value),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 12),
              child: Text('上下键到按钮 · 返回键退出', style: TextStyle(fontSize: 15)),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, search.text),
            child: const Text('搜索'),
          ),
        ],
      ),
    );
    if (!mounted || result == null) return;
    final value = result.trim();
    if (value.isEmpty) {
      _selectTheme('');
      return;
    }
    queries[requestedGenre]!.value = value;
    setState(() {});
    _activate('$requestedGenre:__search__');
  }

  Widget action(
    String label,
    VoidCallback callback, {
    FocusNode? focusNode,
    bool autofocus = false,
    bool selected = false,
  }) => TvFocusable(
    label: label,
    onActivate: callback,
    focusNode: focusNode,
    autofocus: autofocus,
    selected: selected,
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Text(label, style: const TextStyle(fontSize: 21)),
    ),
  );

  Widget header() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Material(
        color: Theme.of(context).colorScheme.surface,
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
          child: Row(
            children: [
              Expanded(
                child: TvChoiceRail(
                  key: ValueKey('themes-$section'),
                  choices: [
                    const TvChoice('', '全部'),
                    for (final v in themes[genre] ?? <CatalogFilter>[])
                      TvChoice(v.id, v.name),
                  ],
                  selected: active.value.endsWith(':__search__')
                      ? '__search__'
                      : selected,
                  onSelected: _selectTheme,
                  trailingFocusNode: node('tv-search'),
                  lastChoiceFocusNode: node('tv-last-theme-$section'),
                ),
              ),
              const SizedBox(width: 8),
              SizedBox(
                width: 120,
                child: Focus(
                  canRequestFocus: false,
                  onKeyEvent: (_, event) {
                    if (event is KeyUpEvent ||
                        event.logicalKey != LogicalKeyboardKey.arrowLeft) {
                      return KeyEventResult.ignored;
                    }
                    node('tv-last-theme-$section').requestFocus();
                    return KeyEventResult.handled;
                  },
                  child: action(
                    '搜索',
                    _searchDialog,
                    selected: active.value.endsWith(':__search__'),
                    focusNode: node('tv-search'),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
      // Fixed height also prevents entering/leaving search from moving the grid.
      SizedBox(
        height: 28,
        child: active.value.endsWith(':__search__')
            ? Text(
                '搜索：${queries[genre]!.value}',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              )
            : themesLoading
            ? const Text('题材加载中', style: TextStyle(fontSize: 16))
            : themesError != null
            ? TvFocusable(
                label: '重试题材',
                onActivate: () => unawaited(_initialize()),
                child: const Text(
                  '题材加载失败 · 重试题材',
                  style: TextStyle(fontSize: 16),
                ),
              )
            // 分类语义标签：本栏即「分类 > {内容类型}」，题材 chip 的词表来自
            // CatalogDim 真值，卡片 feed 由 TvFeedPage 的 CatalogRequestScope 驱动。
            : Text(
                '分类 · ${labels[section]} · 题材为真值词表（复用现有 feed）',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(fontSize: 15),
              ),
      ),
    ],
  );

  @override
  void dispose() {
    widget.activeSection.removeListener(_sidebarChanged);
    library.removeListener(_libraryChanged);
    active.dispose();
    search.dispose();
    for (final q in queries.values) {
      q.dispose();
    }
    for (final n in nodes.values) {
      n.dispose();
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (routes == null) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    return AutoTabsRouter.builder(
      routes: routes!,
      onNavigate: (router) {
        // auto_route replaceAll defaults to the first same-name route. Restore
        // the logical selection before building, not one frame afterwards.
        final index = routeIds.indexOf(lastRouteId);
        if (index >= 0 && router.activeIndex != index) {
          router.setActiveIndex(index, notify: false);
        }
      },
      builder: (context, children, router) {
        tabs = router;
        mountedRoutes.add(routeIds[router.activeIndex]);
        return Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            _hero(),
            header(),
            Expanded(
              child: IndexedStack(
                index: router.activeIndex,
                children: [
                  for (var i = 0; i < children.length; i++)
                    ExcludeFocus(
                      excluding: i != router.activeIndex,
                      child: ExcludeSemantics(
                        excluding: i != router.activeIndex,
                        child: mountedRoutes.contains(routeIds[i])
                            ? children[i]
                            : const SizedBox.shrink(),
                      ),
                    ),
                ],
              ),
            ),
          ],
        );
      },
    );
  }
}
