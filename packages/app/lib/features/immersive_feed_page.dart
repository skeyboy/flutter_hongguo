import 'dart:async';

import 'package:flutter/material.dart';
import 'package:hongguo_api/hongguo_api.dart';

import '../navigation/app_navigation.dart';
import '../personal/favorite_button.dart';
import '../platform/runtime.dart';
import '../playback/episode_swipe.dart';
import '../widgets/drama_cover.dart';
import 'player_page.dart';

/// 会话级首屏缓存，按 runtime 隔离：同一 tab 切走再回来不必再问一次上游，
/// 不同 runtime（测试、换源）互不污染。口径与 library_page 的 feedCache 一致，
/// 但本页无权改公用文件，所以缓存只在本页内部持有。
final Expando<_BrowseSnapshot> _feedCache = Expando<_BrowseSnapshot>();

class _BrowseSnapshot {
  final List<Drama> items;
  final String? nextCursor;
  final DateTime updated;
  const _BrowseSnapshot(this.items, this.nextCursor, this.updated);
}

/// 真沉浸式竖屏短剧 feed：一页一部剧，上下滑切剧，剧内上下滑切集。
///
/// 只消费真实 catalog 数据：题材固定 `short_play`，排序固定 `hot_score`
/// （上游没有个性化推荐接口，所以顶部只诚实标注「热门」）。
class ImmersiveFeedPage extends StatefulWidget {
  const ImmersiveFeedPage({super.key, required this.runtime});

  final AppRuntime runtime;

  @override
  State<ImmersiveFeedPage> createState() => _ImmersiveFeedPageState();
}

class _ImmersiveFeedPageState extends State<ImmersiveFeedPage> {
  final PageController _pageController = PageController(viewportFraction: 1);
  CatalogRequestScope _scope = CatalogRequestScope();

  List<Drama> _items = const [];
  String? _cursor;
  int _revision = 0;
  bool _loading = true, _loadingMore = false;
  Object? _error;
  String? _notice;
  int _emptyPages = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _scope.cancel();
    _pageController.dispose();
    super.dispose();
  }

  Future<CatalogPage> _ask({String? cursor, List<String> seen = const []}) =>
      _scope.run(
        () => widget.runtime.catalog.browse(
          genre: 'short_play',
          sort: 'hot_score',
          cursor: cursor,
          seen: seen,
        ),
      );

  static List<Drama> _dedupe(Iterable<Drama> source) {
    final seen = <String>{};
    return [for (final drama in source) if (seen.add(drama.id)) drama];
  }

  /// 从第一页重取。请求挂在自己的 scope 与 revision 上：切 tab / 换源后迟到的
  /// 响应既被 scope 取消，也被 revision 挡掉，只会落到发起它的那一代页面上。
  Future<void> _reload({bool force = false}) async {
    _scope.cancel();
    _scope = CatalogRequestScope();
    final current = ++_revision;
    final cached = _feedCache[widget.runtime];
    setState(() {
      _loading = _items.isEmpty;
      _loadingMore = false;
      _error = null;
      _notice = null;
      _emptyPages = 0;
      _cursor = null;
      if (force || cached == null) _items = const [];
    });

    if (cached != null && !force) {
      final remembered = _dedupe(cached.items);
      if (remembered.isNotEmpty) {
        setState(() {
          _items = remembered;
          _cursor = cached.nextCursor;
          _loading = false;
        });
        final age = DateTime.now().difference(cached.updated);
        if (!age.isNegative && age < const Duration(seconds: 30)) return;
      }
    }

    try {
      final page = await _ask();
      if (!mounted || current != _revision) return;
      final fresh = _dedupe(page.items);
      setState(() {
        _items = fresh;
        _cursor = page.nextCursor;
        _loading = false;
      });
      _feedCache[widget.runtime] = _BrowseSnapshot(
        fresh,
        page.nextCursor,
        DateTime.now(),
      );
    } on RequestCancelled {
      return;
    } catch (e) {
      if (!mounted || current != _revision) return;
      setState(() {
        _error = e;
        _loading = false;
      });
    }
  }

  /// 滑到已有剧集末尾时取下一页。`seen` 把已展示的 id 交给上游，本地再按 id
  /// 去重一次——两道口径都与 library_page 的分页保护保持一致。
  Future<void> _more() async {
    final cursor = _cursor;
    if (cursor == null || _loading || _loadingMore || _error != null) return;
    final current = _revision;
    setState(() {
      _loadingMore = true;
      _notice = null;
    });
    try {
      final page = await _ask(
        cursor: cursor,
        seen: _items.map((drama) => drama.id).toList(),
      );
      if (!mounted || current != _revision) return;
      final seen = _items.map((drama) => drama.id).toSet();
      final fresh = <Drama>[];
      for (final drama in page.items) {
        if (seen.add(drama.id)) fresh.add(drama);
      }
      final combined = <Drama>[..._items, ...fresh];
      setState(() {
        _items = combined;
        _loadingMore = false;
        _emptyPages = fresh.isEmpty ? _emptyPages + 1 : 0;
        if (page.nextCursor == cursor) {
          _notice = '分页暂未推进，请稍后重试或刷新。';
        } else if (page.nextCursor != null) {
          _cursor = page.nextCursor;
        }
        if (_emptyPages >= 3 && _cursor != null) {
          _notice = '暂时没有更多新内容，可手动重试。';
        }
      });
      _feedCache[widget.runtime] = _BrowseSnapshot(
        combined,
        _cursor,
        DateTime.now(),
      );
    } on RequestCancelled {
      return;
    } catch (e) {
      if (!mounted || current != _revision) return;
      setState(() {
        _error = e;
        _loadingMore = false;
      });
    }
  }

  void _onPageChanged(int index) {
    // 末尾那张是加载 / 重试卡，不是一部剧；靠近它就开始下一页。
    if (index >= _items.length - 1) unawaited(_more());
  }

  void _goTo(int index) {
    if (index < 0 || index >= _items.length || !_pageController.hasClients) {
      return;
    }
    unawaited(
      _pageController.animateToPage(
        index,
        duration: const Duration(milliseconds: 260),
        curve: Curves.easeOut,
      ),
    );
  }

  void _retry() {
    setState(() {
      _error = null;
      _notice = null;
      _emptyPages = 0;
    });
    unawaited(_more());
  }

  Widget _terminalState({
    required Key key,
    required IconData icon,
    required String message,
    VoidCallback? onRetry,
  }) => Center(
    key: key,
    child: Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Icon(icon, size: 40, color: Colors.white70),
          const SizedBox(height: 16),
          Text(message, textAlign: TextAlign.center),
          if (onRetry != null) ...[
            const SizedBox(height: 16),
            OutlinedButton(onPressed: onRetry, child: const Text('重试')),
          ],
        ],
      ),
    ),
  );

  Widget _tail() => Center(
    child: _error != null || _notice != null
        ? Padding(
            padding: const EdgeInsets.all(32),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '${_error ?? _notice}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.white70),
                ),
                const SizedBox(height: 16),
                OutlinedButton(onPressed: _retry, child: const Text('重试')),
              ],
            ),
          )
        : const CircularProgressIndicator(
            key: Key('immersive-feed-loading-more'),
          ),
  );

  @override
  Widget build(BuildContext context) {
    final items = _items;
    final hasTail = _cursor != null;
    return Scaffold(
      key: const Key('immersive-feed-page'),
      backgroundColor: Colors.black,
      body: SafeArea(
        child: Stack(
          fit: StackFit.expand,
          children: [
            if (items.isEmpty)
              if (_loading)
                const Center(
                  key: Key('immersive-feed-loading'),
                  child: CircularProgressIndicator(),
                )
              else if (_error != null)
                _terminalState(
                  key: const Key('immersive-feed-error'),
                  icon: Icons.cloud_off_outlined,
                  message: '$_error',
                  onRetry: () => unawaited(_reload(force: true)),
                )
              else
                _terminalState(
                  key: const Key('immersive-feed-empty'),
                  icon: Icons.movie_outlined,
                  message: '暂无热门短剧，请稍后重试',
                )
            else
              PageView.builder(
                key: const Key('immersive-feed-page-view'),
                controller: _pageController,
                scrollDirection: Axis.vertical,
                itemCount: items.length + (hasTail ? 1 : 0),
                onPageChanged: _onPageChanged,
                itemBuilder: (context, index) {
                  if (index >= items.length) return _tail();
                  return _FeedCard(
                    key: ValueKey('immersive-feed-card-state-$index'),
                    runtime: widget.runtime,
                    drama: items[index],
                    index: index,
                    scope: _scope,
                    onNextDrama: () => _goTo(index + 1),
                    onPreviousDrama: () => _goTo(index - 1),
                  );
                },
              ),
            const Positioned(
              top: 12,
              left: 16,
              child: Text(
                '热门短剧 · 上滑下一集 · 末集进入下一部',
                key: Key('immersive-feed-label'),
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 13,
                  shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _FeedCard extends StatefulWidget {
  const _FeedCard({
    required super.key,
    required this.runtime,
    required this.drama,
    required this.index,
    required this.scope,
    required this.onNextDrama,
    required this.onPreviousDrama,
  });

  final AppRuntime runtime;
  final Drama drama;
  final int index;
  final CatalogRequestScope scope;
  final VoidCallback onNextDrama;
  final VoidCallback onPreviousDrama;

  @override
  State<_FeedCard> createState() => _FeedCardState();
}

class _FeedCardState extends State<_FeedCard> {
  DramaDetail? _detail;
  int _selected = 0;
  int _resumeIndex = 0;
  Duration _resumeOffset = Duration.zero;
  Object? _error;
  bool _loading = true;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final runtime = widget.runtime;
    final library = personalLibraryFor(runtime);
    try {
      await library.load();
    } catch (_) {
      // 进度不可用不该挡住浏览：playbackStart 会退回第一集。
    }
    try {
      final detail = await widget.scope.run(
        () => runtime.catalog.detail(widget.drama.id),
      );
      if (!mounted) return;
      final start = library.playbackStart(detail);
      if (!mounted) return;
      setState(() {
        _detail = detail;
        _resumeIndex = start.index;
        _selected = start.index;
        _resumeOffset = start.offset;
        _loading = false;
      });
    } on RequestCancelled {
      return;
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// 集号来自真实 episodes，±1 只在本剧集数范围内移动；越过末集/首集才交给
  /// PageView 翻剧。EpisodeSwipeArea 只收 touch/stylus，桌面误触不会切集。
  void _step(int delta) {
    final episodes = _detail?.episodes;
    if (episodes == null || episodes.isEmpty) return;
    final next = _selected + delta;
    if (next >= episodes.length) {
      widget.onNextDrama();
      return;
    }
    if (next < 0) {
      widget.onPreviousDrama();
      return;
    }
    setState(() => _selected = next);
  }

  /// 内嵌 PlayerPage 会在 widget 测试与多页 PageView 里同时实例化 media_kit
  /// 原生播放器（见契约 §4 的降级口径），因此这里走独立播放页；切集在详情页
  /// 由 PlayerPage 自己的 EpisodeSwipeArea 完成，feed 内只做选集与切剧。
  Future<void> _openPlayer() async {
    final detail = _detail;
    if (detail == null) return;
    final offset = _selected == _resumeIndex ? _resumeOffset : Duration.zero;
    await pushAppPage<void>(
      context,
      AppScreen.player,
      (_) => PlayerPage(
        runtime: widget.runtime,
        detail: detail,
        initialPosition: _selected,
        initialOffset: offset,
        resumeLastEpisode: false,
      ),
    );
    await personalLibraryFor(widget.runtime).flush();
    if (mounted) setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final drama = widget.drama;
    final episodes = _detail?.episodes ?? const <Episode>[];
    final current = episodes.isEmpty
        ? null
        : episodes[_selected.clamp(0, episodes.length - 1)];
    final display = Drama(
      id: drama.id,
      title: drama.title,
      cover: drama.cover,
      intro: drama.intro,
      episodeCount: episodes.isEmpty ? drama.episodeCount : episodes.length,
      tagNames: drama.tagNames,
    );

    return ColoredBox(
      key: ValueKey('immersive-feed-card-${widget.index}'),
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          Positioned.fill(child: DramaCover(drama: display)),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [Colors.black54, Colors.transparent, Colors.black87],
              ),
            ),
          ),
          Positioned(
            top: 40,
            left: 16,
            right: 16,
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  drama.title,
                  key: ValueKey('immersive-feed-title-${widget.index}'),
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    shadows: [Shadow(blurRadius: 8, color: Colors.black)],
                  ),
                ),
                if (current != null)
                  Text(
                    '第 ${current.index} 集 / 共 ${episodes.length} 集',
                    key: ValueKey('immersive-feed-episode-${widget.index}'),
                    style: const TextStyle(color: Colors.white70, fontSize: 14),
                  ),
                if (_selected == _resumeIndex && _resumeOffset > Duration.zero)
                  Text(
                    '续播 ${_resumeOffset.inSeconds} 秒',
                    key: ValueKey('immersive-feed-resume-${widget.index}'),
                    style: const TextStyle(color: Colors.white70, fontSize: 12),
                  ),
              ],
            ),
          ),
          if (episodes.isNotEmpty)
            Positioned.fill(
              child: EpisodeSwipeArea(
                blocked: () => false,
                onStep: _step,
                child: ColoredBox(
                  key: ValueKey('immersive-feed-picture-${widget.index}'),
                  color: Colors.transparent,
                ),
              ),
            ),
          Positioned(
            left: 16,
            right: 16,
            bottom: 16,
            child: Row(
              children: [
                FavoriteButton(
                  runtime: widget.runtime,
                  drama: display,
                  actionRow: true,
                ),
                const Spacer(),
                ElevatedButton(
                  key: ValueKey('immersive-feed-play-${widget.index}'),
                  onPressed: _detail == null ? null : _openPlayer,
                  child: const Text('播放'),
                ),
              ],
            ),
          ),
          if (_loading)
            const Center(
              key: Key('immersive-feed-card-loading'),
              child: CircularProgressIndicator(),
            )
          else if (_error != null)
            Center(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '$_error',
                    textAlign: TextAlign.center,
                    style: const TextStyle(color: Colors.white),
                  ),
                  OutlinedButton(
                    onPressed: () {
                      setState(() {
                        _error = null;
                        _loading = true;
                      });
                      unawaited(_load());
                    },
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
        ],
      ),
    );
  }
}
