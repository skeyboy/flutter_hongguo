import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hongguo_api/hongguo_api.dart';

import '../navigation/app_navigation.dart';
import '../personal/favorite_button.dart';
import '../personal/personal_library.dart';
import '../platform/runtime.dart';
import '../playback/playback_failure.dart';
import '../widgets/drama_cover.dart';
import 'immersive_feed_player.dart';
import 'player_page.dart';

/// 会话级首屏缓存，按 runtime 隔离：同一 tab 切走再回来不必再问一次上游，
/// 不同 runtime（测试、换源）互不污染。口径与 library_page 的 feedCache 一致，
/// 但本页无权改公用文件，所以缓存只在本页内部持有。
final Expando<_BrowseSnapshot> _feedCache = Expando<_BrowseSnapshot>();

/// 进入多集连播页（独立播放页）的真实出口：释放内嵌播放器后推入
/// [PlayerPage]，从 [episodeIndex] 开始播放、[offset] 续播。
Future<void> pushMultiEpisodePage(
  BuildContext context,
  AppRuntime runtime,
  DramaDetail detail,
  int episodeIndex,
  Duration offset,
) => pushAppPage<void>(
  context,
  AppScreen.player,
  (_) => PlayerPage(
    runtime: runtime,
    detail: detail,
    initialPosition: episodeIndex,
    initialOffset: offset,
    resumeLastEpisode: false,
  ),
);

/// [ImmersiveFeedPage.launchPlayer] 的签名：context 由卡片在推入时提供。
typedef FeedMultiEpisodeLaunch = Future<void> Function(
  BuildContext context,
  AppRuntime runtime,
  DramaDetail detail,
  int episodeIndex,
  Duration offset,
);

class _BrowseSnapshot {
  final List<Drama> items;
  final String? nextCursor;
  final DateTime updated;
  const _BrowseSnapshot(this.items, this.nextCursor, this.updated);
}

/// 把异常翻译成用户能看的一句人话：业务异常自带可读 message 就用它，其余
/// 交给 [PlaybackFailure] 的分类文案。页面任何位置都不再直接渲染
/// `error.toString()`——那会把 DioException 堆栈、三层来源清单等调试信息
/// 摆到用户眼前。
String friendlyFeedError(Object error) => switch (error) {
  CatalogError(:final message) => message,
  IncompleteCatalogResponse(:final message) => message,
  PlaybackRuntimeError(:final message) => message,
  PlaybackUnavailable(:final message) => message,
  _ => PlaybackFailure.classify(error).headline,
};

/// 首屏推荐排序策略：把已看过的剧沉到底部，其余保持上游的相对顺序但从随机
/// 起点轮转——这样每次冷启动开头那一批都不同，又不会造假数据、不改变热度
/// 榜内部次序。`watchedIds` 来自本地观看历史；`seed` 由每次进入页面时生成，
/// 测试注入固定 seed 即可得到确定的顺序。
///
/// 返回的仍是同一批真实 item，仅重排；调用方随后照常按 id 去重与分页。
List<Drama> orderFeed(
  List<Drama> items, {
  required Set<String> watchedIds,
  required int seed,
}) {
  if (items.length < 2) return List<Drama>.of(items);
  final fresh = <Drama>[];
  final watched = <Drama>[];
  for (final drama in items) {
    (watchedIds.contains(drama.id) ? watched : fresh).add(drama);
  }
  if (fresh.isEmpty) return List<Drama>.of(items);
  final start = seed % fresh.length;
  return [...fresh.sublist(start), ...fresh.sublist(0, start), ...watched];
}

/// 真沉浸式竖屏短剧 feed：一页一部剧，上下滑切剧并自动播放。
///
/// 只消费真实 catalog 数据：题材固定 `short_play`，排序固定 `hot_score`
/// （上游没有个性化推荐接口，所以顶部只诚实标注「热门」）。
///
/// 竖滑语义（推荐 tab 契约）：默认上下滑就是**切剧**——集内切集不占手势，
/// 多集连播交给独立播放页。当前页的一集自然播完后，若用户没有滑走，feed
/// 会按「点按进入」的同一条路径自动推入多集连播页，从下一集开始连播。
///
/// 自动播放（契约 §4 的降级口径已被推翻为「带播放器回来」）：feed 级持有
/// **至多一个** [FeedPlayer] 实例，只属于当前可见页——PageView 多页并存的
/// build 期间不会新建播放器，切页时旧实例先入队 pause+dispose，新实例在
/// 队列排空后才创建，libmpv 原生插件因此永远只有一个活体。测试注入
/// [playerFactory]，默认走 [createFeedPlayer]。
class ImmersiveFeedPage extends StatefulWidget {
  ImmersiveFeedPage({
    super.key,
    required this.runtime,
    this.playerFactory = createFeedPlayer,
    this.launchPlayer = pushMultiEpisodePage,
    int? feedSeed,
  }) : feedSeed = feedSeed ?? DateTime.now().microsecondsSinceEpoch;

  final AppRuntime runtime;
  final FeedPlayerFactory playerFactory;

  /// 「进入多集连播页」的唯一出口：点按卡片、播放按钮与单集播完后的自动
  /// 续播共用。测试注入替身以避免在 widget 测试里拉起真实播放页。
  final FeedMultiEpisodeLaunch launchPlayer;

  /// 首屏轮转种子。默认取微秒时间戳，保证每次冷启动看到不同的开头；测试
  /// 注入固定值以获得确定的卡片顺序。
  final int feedSeed;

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

  // ---- 内嵌播放（单实例）状态 -------------------------------------------
  // 所有播放器操作都串在 _playQueue 上：释放（pause+dispose）永远先于下一次
  // 创建完成，保证同一时刻至多一个 media_kit Player 活体。
  Future<void> _playQueue = Future.value();
  int _currentPage = 0;
  FeedPlayer? _player;
  int? _playerIndex;
  StreamSubscription<Object>? _playerFailures;

  /// 当前页的自动播放失败：非空时该页退化为静态卡片态并展示真实错误。
  int? _playbackErrorPage;
  Object? _playbackError;

  /// 落在翻页过渡期间的自动播放请求：卡片在 `onPageChanged` 之前就完成
  /// detail 加载并请求开播时，请求不能丢——先记下来，等翻页落定后若落定页
  /// 正是该请求的页则补放，否则视为滑过丢弃。
  ({int pageIndex, DramaDetail detail, int episodeIndex, Duration offset})?
  _deferredPlay;

  @override
  void initState() {
    super.initState();
    unawaited(_reload());
  }

  @override
  void dispose() {
    _scope.cancel();
    // 页面离开是最终释放：入队 pause+dispose，链上的闭包自持引用，
    // 与 State 生命周期解耦。
    _deferredPlay = null;
    _releasePlayer();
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
    return [
      for (final drama in source)
        if (seen.add(drama.id)) drama,
    ];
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
      // 历史去重：把本地看过的剧交给上游过滤（filter_ids），本地再按 seed
      // 轮转首屏顺序。两者叠加，冷启动不再是同一批、同一个开头的剧。
      final library = personalLibraryFor(widget.runtime);
      await library.load().catchError((Object _) {});
      final watchedIds = library.history.map((r) => r.drama.id).toSet();
      final page = await _ask(seen: watchedIds.toList());
      if (!mounted || current != _revision) return;
      final fresh = orderFeed(
        _dedupe(page.items),
        watchedIds: watchedIds,
        seed: widget.feedSeed,
      );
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

  /// 当前内嵌播放器正在播放的分集。进度写入以它为准，而不是卡片加载时的旧
  /// 续播位——后者在 feed 里播了几分钟后已经过时。
  ({DramaDetail detail, int episodeIndex})? _playing;
  StreamSubscription<Duration>? _progressSub;
  DateTime? _lastProgressSave;

  /// 把内嵌播放的实时进度写回共享个人库，使 feed 与独立播放页看到同一续播位。
  /// 节流 10 秒与 PlayerPage 一致；切集、点击进播放页、离页时强制写。
  void _saveFeedProgress({bool force = false}) {
    final playing = _playing;
    final player = _player;
    if (playing == null || player == null) return;
    final episodes = playing.detail.episodes;
    final index = playing.episodeIndex;
    if (index < 0 || index >= episodes.length) return;
    final position = player.positionValue;
    if (position <= Duration.zero && !force) return;
    final now = DateTime.now();
    if (!force &&
        _lastProgressSave != null &&
        now.difference(_lastProgressSave!).inSeconds < 10) {
      return;
    }
    _lastProgressSave = now;
    final episode = episodes[index];
    unawaited(
      personalLibraryFor(widget.runtime)
          .record(
            WatchRecord(
              drama: playing.detail.drama,
              vid: episode.vid,
              episode: episode.index,
              positionMs: position.inMilliseconds,
              durationMs: player.durationValue.inMilliseconds,
              updated: now,
              quality: settingsFor(widget.runtime).defaultQuality,
            ),
          )
          .catchError((Object _) {}),
    );
  }

  /// 把当前播放器的释放（pause + dispose）排到队列尾部；重复调用只排一次，
  /// 因为 _player 被立刻置空，闭包捕获的是局部引用。
  void _releasePlayer() {
    // 滑走/离页即落库：切断时钟前按缓存位置强制保存这一集，下一页（或再次
    // 滑回）经共享 PersonalLibrary 读到同一进度。
    _saveFeedProgress(force: true);
    _progressSub?.cancel();
    _progressSub = null;
    _playing = null;
    _lastProgressSave = null;
    _playerFailures?.cancel();
    _playerFailures = null;
    final player = _player;
    _player = null;
    _playerIndex = null;
    if (player == null) return;
    _playQueue = _playQueue.then((_) async {
      await player.pause();
      await player.dispose();
    });
  }

  void _onPageChanged(int index) {
    _currentPage = index;
    if (_playbackErrorPage != null || _player != null) {
      _playbackErrorPage = null;
      _playbackError = null;
      setState(() {});
    }
    // 旧页滑走即释放其播放器；新页的卡片加载完 detail 后经 _requestPlay
    // 排队创建新实例，队列保证创建发生在旧实例释放完成之后。
    _releasePlayer();
    // 翻页过渡期间被搁置的自动播放请求：落定页正好是它就补放，不是就丢弃。
    final deferred = _deferredPlay;
    _deferredPlay = null;
    if (deferred != null && deferred.pageIndex == index) {
      _requestPlay(
        index,
        deferred.detail,
        deferred.episodeIndex,
        deferred.offset,
      );
    }
    // 末尾那张是加载 / 重试卡，不是一部剧；靠近它就开始下一页。
    if (index >= _items.length - 1) unawaited(_more());
  }

  /// 卡片请求自动播放（切剧进入新页 / 集内切集 / 从独立播放页返回 / 重试）。
  /// 同页请求复用现有实例原地换源，绝不新建第二个播放器。
  void _requestPlay(
    int pageIndex,
    DramaDetail detail,
    int episodeIndex,
    Duration offset,
  ) {
    _playQueue = _playQueue
        .then((_) => _startPlayback(pageIndex, detail, episodeIndex, offset))
        // 队列必须存活：一条失败不能拖垮后续的释放与播放。
        .catchError((Object error, StackTrace trace) {});
    unawaited(_playQueue);
  }

  Future<void> _startPlayback(
    int pageIndex,
    DramaDetail detail,
    int episodeIndex,
    Duration offset,
  ) async {
    if (!mounted) return;
    // 翻页过渡期的请求不丢：记成待办，由 _onPageChanged 落定后补放或丢弃。
    if (pageIndex != _currentPage) {
      _deferredPlay = (
        pageIndex: pageIndex,
        detail: detail,
        episodeIndex: episodeIndex,
        offset: offset,
      );
      return;
    }
    final episodes = detail.episodes;
    if (episodes.isEmpty ||
        episodeIndex < 0 ||
        episodeIndex >= episodes.length) {
      return;
    }
    var player = _player;
    if (player == null || _playerIndex != pageIndex) {
      player = widget.playerFactory(widget.runtime);
      _player = player;
      _playerIndex = pageIndex;
      _playerFailures = player.failures.listen(
        (error) => _onPlaybackFailure(pageIndex, error),
      );
      if (mounted) setState(() {}); // 把 video surface 挂进当前页卡片
    }
    // 记录这次开播的分集：进度时钟只写给真正正在播的 vid。
    _playing = (detail: detail, episodeIndex: episodeIndex);
    _lastProgressSave = null;
    _progressSub ??= player.position.listen((_) => _saveFeedProgress());
    try {
      if (mounted && _playbackErrorPage == pageIndex) {
        setState(() {
          _playbackErrorPage = null;
          _playbackError = null;
        });
      }
      await player.open(episodes[episodeIndex].vid, offset: offset, play: true);
      // 起播即落一次库：即使这一集未播满 10 秒，点进播放页/滑走也能续到 offset。
      _saveFeedProgress(force: true);
    } catch (error) {
      _onPlaybackFailure(pageIndex, error);
    }
  }

  /// 取址或播放失败：释放播放器，当前页退化为静态卡片态并给出真实错误。
  /// 不崩溃、不造假数据；用户可点「重试播放」再试一次。
  void _onPlaybackFailure(int pageIndex, Object error) {
    if (!mounted || pageIndex != _currentPage) return;
    _releasePlayer();
    setState(() {
      _playbackErrorPage = pageIndex;
      _playbackError = error;
    });
  }

  /// 独立播放页要创建自己的 media_kit Player，内嵌实例必须先彻底释放，
  /// 否则同一时刻会有两个 libmpv。等队列排空再放行。
  Future<void> _suspendPlayback() async {
    _releasePlayer();
    await _playQueue;
  }

  /// 键盘 PgUp/PgDn 与手势上下滑等价：切到上/下一部剧，自动播放由落定后
  /// 的卡片加载流程负责。
  void _pageBy(int delta) {
    if (!_pageController.hasClients) return;
    final current = _currentPage + delta;
    if (current < 0 || current >= _items.length) return;
    unawaited(
      _pageController.animateToPage(
        current,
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
                  _error != null ? friendlyFeedError(_error!) : '$_notice',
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
      // 视频要顶到状态栏与手势条：整页不再套 SafeArea，安全区只作用在覆盖层
      // （标题、底部按钮）上，否则上下会各留一条纯黑边。
      body: AnnotatedRegion<SystemUiOverlayStyle>(
        value: SystemUiOverlayStyle.light,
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
                  message: friendlyFeedError(_error!),
                  onRetry: () => unawaited(_reload(force: true)),
                )
              else
                _terminalState(
                  key: const Key('immersive-feed-empty'),
                  icon: Icons.movie_outlined,
                  message: '暂无热门短剧，请稍后重试',
                )
            else
              CallbackShortcuts(
                bindings: {
                  const SingleActivator(LogicalKeyboardKey.pageDown): () =>
                      _pageBy(1),
                  const SingleActivator(LogicalKeyboardKey.pageUp): () =>
                      _pageBy(-1),
                },
                child: Focus(
                  autofocus: true,
                  child: PageView.builder(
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
                        // 只有当前页拿得到播放器；离屏页 build 的是纯静态卡。
                        player: _playerIndex == index ? _player : null,
                        playbackError: _playbackErrorPage == index
                            ? _playbackError
                            : null,
                        onPlay: _requestPlay,
                        onSuspend: _suspendPlayback,
                        launchPlayer: widget.launchPlayer,
                      );
                    },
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
    required this.player,
    required this.playbackError,
    required this.onPlay,
    required this.onSuspend,
    required this.launchPlayer,
  });

  final AppRuntime runtime;
  final Drama drama;
  final int index;
  final CatalogRequestScope scope;

  /// feed 级持有的单实例播放器，仅当前可见页非空；本卡不拥有其生命周期。
  final FeedPlayer? player;

  /// 自动播放失败的真实错误；非空时本卡退化为静态卡片态并给出重试。
  final Object? playbackError;
  final FeedPlayRequest onPlay;
  final FeedSuspend onSuspend;

  /// 进入多集连播页的唯一出口（点按/播放按钮/单集播完自动续播共用）。
  final FeedMultiEpisodeLaunch launchPlayer;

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

  /// 当前页播放器的「自然播完」订阅：随播放器实例的进出来回挂接。
  StreamSubscription<bool>? _playerCompleted;

  /// 自动续播已在路上（挂起播放器/推入连播页）时的一次性闸门，防止
  /// completed 的重复脉冲把用户推进两个连播页。
  bool _autoContinuing = false;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  @override
  void didUpdateWidget(covariant _FeedCard oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(widget.player, oldWidget.player)) return;
    _playerCompleted?.cancel();
    _playerCompleted = null;
    final player = widget.player;
    if (player != null) {
      _playerCompleted = player.completed.listen((finished) {
        if (finished) unawaited(_autoContinue());
      });
    }
  }

  @override
  void dispose() {
    _playerCompleted?.cancel();
    _playerCompleted = null;
    super.dispose();
  }

  /// 单集自然播完且用户没有滑走：按「点按进入」的同一条路径推入多集连播页，
  /// 从下一集开始自动连播。末集播完不推页——feed 停在原地，上滑即可换剧。
  Future<void> _autoContinue() async {
    if (!mounted || _autoContinuing || widget.player == null) return;
    final detail = _detail;
    if (detail == null || detail.episodes.isEmpty) return;
    final next = _selected + 1;
    if (next >= detail.episodes.length) return;
    _autoContinuing = true;
    try {
      await _openPlayer(startAt: next);
    } finally {
      if (mounted) _autoContinuing = false;
    }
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
      // 切剧（含首屏进入）完成后自动播放 playbackStart 定位的那一集。
      // feed 侧会校验本页仍是当前可见页，滑走了就静默丢弃。
      widget.onPlay(widget.index, detail, start.index, start.offset);
    } on RequestCancelled {
      return;
    } catch (e) {
      if (mounted) setState(() => _error = e);
    }
  }

  /// 点卡片进独立播放页（多集连播）。推送前先释放内嵌播放器，否则独立页与
  /// feed 内嵌实例会同时各持一个 libmpv（P2 契约 §4 的根因）。返回后按
  /// playbackStart(selected) 的真实续播位恢复内嵌自动播放。
  ///
  /// [startAt] 供单集播完的自动续播使用：直接落到下一集，避免重播刚看完的
  /// 这一集；点按入口不传，沿用当前选中集与既有续播位。
  Future<void> _openPlayer({int? startAt}) async {
    final detail = _detail;
    if (detail == null || detail.episodes.isEmpty) return;
    final target = (startAt ?? _selected).clamp(0, detail.episodes.length - 1);
    // 点进去的续播位取内嵌播放器的实时时钟，而不是这张卡片加载时的旧
    // _resumeOffset——否则 feed 里播了几分钟后点进去会倒退回去。
    final live = widget.player?.positionValue ?? Duration.zero;
    final offset = target == _selected && live > Duration.zero
        ? live
        : (target == _resumeIndex ? _resumeOffset : Duration.zero);
    await widget.onSuspend();
    if (!mounted) return;
    await widget.launchPlayer(context, widget.runtime, detail, target, offset);
    final library = personalLibraryFor(widget.runtime);
    await library.flush();
    if (!mounted) return;
    try {
      await library.load();
    } catch (_) {
      // 进度不可用就按当前集从头播放。
    }
    if (!mounted) return;
    final start = library.playbackStart(detail, selected: _selected);
    setState(() {
      _selected = start.index;
      _resumeIndex = start.index;
      _resumeOffset = start.offset;
    });
    widget.onPlay(widget.index, detail, _selected, _resumeOffset);
  }

  /// 播放失败后的手动重试：复用本卡当前选中集，续播位与首次自动播放一致。
  void _retryPlayback() {
    final detail = _detail;
    if (detail == null || detail.episodes.isEmpty) return;
    widget.onPlay(
      widget.index,
      detail,
      _selected,
      _selected == _resumeIndex ? _resumeOffset : Duration.zero,
    );
  }

  @override
  Widget build(BuildContext context) {
    // 页面整体已铺到系统栏下面，覆盖层自己躲开安全区。
    final insets = MediaQuery.paddingOf(context);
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
          // 封面之上、遮罩与信息之下：播放中即画面，失败/滑走即回到封面。
          // 首帧未解码前 Video 会渲染成黑色——此时保持它透明，让下面的封面
          // 露出来；ready 翻转后淡入真实画面。避免切剧/起播瞬间的黑屏空白。
          // Video 始终挂在树里（只是透明），解码照常进行。
          if (widget.player != null)
            Positioned.fill(
              child: ValueListenableBuilder<bool>(
                valueListenable: widget.player!.ready,
                builder: (context, frameReady, _) => AnimatedOpacity(
                  key: ValueKey('immersive-feed-frame-${widget.index}'),
                  opacity: frameReady ? 1 : 0,
                  duration: const Duration(milliseconds: 180),
                  child: widget.player!.view,
                ),
              ),
            ),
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
            top: insets.top + 12,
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
              // 竖滑不在此拦截：上下滑属于 PageView 切剧。点按进多集连播页，
              // 与「播放」按钮、单集播完自动续播共用同一条推入路径。
              child: GestureDetector(
                key: ValueKey('immersive-feed-picture-${widget.index}'),
                behavior: HitTestBehavior.opaque,
                onTap: _openPlayer,
                child: const SizedBox.expand(),
              ),
            ),
          Positioned(
            left: 16,
            right: 16,
            bottom: insets.bottom + 16,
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
          if (widget.playbackError != null)
            Positioned(
              left: 16,
              right: 16,
              bottom: insets.bottom + 72,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '自动播放失败：${friendlyFeedError(widget.playbackError!)}',
                    key: ValueKey(
                      'immersive-feed-playback-error-${widget.index}',
                    ),
                    maxLines: 2,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 13,
                      shadows: [Shadow(blurRadius: 6, color: Colors.black)],
                    ),
                  ),
                  const SizedBox(height: 8),
                  OutlinedButton(
                    key: ValueKey(
                      'immersive-feed-playback-retry-${widget.index}',
                    ),
                    onPressed: _retryPlayback,
                    child: const Text('重试播放'),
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
                    friendlyFeedError(_error!),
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
