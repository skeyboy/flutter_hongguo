import '../navigation/app_navigation.dart';
import '../personal/personal_library.dart';
import '../personal/favorite_button.dart';

import 'package:hongguo_tv/hongguo_tv.dart';

import 'dart:async';

import 'package:flutter/gestures.dart' show kBackMouseButton;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../platform/runtime.dart';
import '../platform/background/playback_platform.dart';
import '../platform/background/host_policy.dart';
import '../platform/macos_window.dart';
import '../platform/desktop_window.dart';
import '../playback/prefetch_window.dart';
import '../playback/tv_video_view.dart';
import '../playback/local_playlist.dart';
import '../playback/episode_workspace.dart';
import '../playback/episode_follow_swipe.dart';
import '../playback/episode_swipe.dart';
import '../playback/episode_reveal.dart';
import '../playback/compact_controls.dart';
import '../playback/playback_transport.dart';
import '../playback/playback_failure.dart';
import '../playback/screen_wake_lock.dart';
import '../playback/auto_next_recovery.dart';
import '../playback/player_center_overlay.dart';
import '../playback/video_fit.dart';
import '../playback/transport_player.dart';
import '../playback/capability_preferences.dart';
import '../cast/cast_device_sheet.dart';
import '../cast/cast_remote_page.dart';
import '../cast/cast_service.dart';
import '../widgets/drama_cover.dart';
import 'settings_page.dart';

const bool softwareVideo = bool.fromEnvironment('HONGGUO_SOFTWARE_VIDEO');

/// 影院模式与紧凑屏都不挂侧栏 EpisodeWorkspace，选集按钮必须走底部面板。
bool useEpisodeSheet({required bool compact, required bool theater}) =>
    compact || theater;

/// PointerEvent.buttons 是位掩码：鼠标后退键按下时对应位被置起。
bool isBackMouseButton(int buttons) => buttons & kBackMouseButton != 0;

/// 跟手翻页只看真阻塞态。视频 preparing 不是其中之一：集列表进入播放页时
/// 已完整可知，页面可以先翻、播放源随后再切；把 preparing 算进来会让首播和
/// 每次换集的加载期都锁死 PageView。桌面/TV 的阈值手势仍走原语义。
bool isEpisodeFollowSwipeBlocked({
  required bool preparing,
  required bool hasError,
  required bool sheetOpen,
  required bool menuOpen,
  required bool recommendationOpen,
  required bool castActive,
  required bool floating,
  required bool pip,
}) =>
    hasError ||
    sheetOpen ||
    menuOpen ||
    recommendationOpen ||
    castActive ||
    floating ||
    pip;

/// One underlying download, seen through two lease handles.
///
/// PrefetchWindow retires an entry as soon as its vid leaves the sliding
/// window. Once the player adopts a ready job, that retirement must not cancel
/// the file the player is about to open: the lease stays pinned until the
/// player itself releases it. Separate handles make the two ownerships
/// distinguishable even though both sides share one PlaybackJob.
class _ReusableLeaseState {
  _ReusableLeaseState(this.owner, this.inner, this.key);

  final ReusablePlaybackJobs owner;
  final PlaybackJob inner;
  final String key;
  bool ready = false;
  bool retired = false;
  bool adopted = false;
  bool releasedByPlayer = false;

  Future<String> get source => inner.source;

  void prefetchCancel() {
    if (adopted || retired) return;
    retired = true;
    owner._forget(this);
    inner.cancel();
  }

  void prefetchRelease() {
    if (adopted || retired) return;
    retired = true;
    owner._forget(this);
    inner.release();
  }

  void markReady() => ready = true;

  void adopt() {
    if (retired || releasedByPlayer) return;
    adopted = true;
  }

  void playbackCancel() {
    if (!adopted || releasedByPlayer) return;
    inner.cancel();
  }

  void playbackRelease() {
    if (!adopted || releasedByPlayer) return;
    releasedByPlayer = true;
    inner.cancel();
    inner.release();
  }
}

class _PrefetchLease implements PlaybackJob {
  _PrefetchLease(this.state);

  final _ReusableLeaseState state;

  @override
  Future<String> get source => state.source;

  @override
  void cancel() => state.prefetchCancel();

  @override
  void release() => state.prefetchRelease();
}

class _PlaybackLease implements PlaybackJob {
  _PlaybackLease(this.state);

  final _ReusableLeaseState state;

  @override
  Future<String> get source => state.source;

  @override
  void cancel() => state.playbackCancel();

  @override
  void release() => state.playbackRelease();
}

/// Keeps ready prefetch jobs available for a later switch back.
///
/// PrefetchWindow owns the leases while they sit in its sliding window; this
/// registry only hands out ones whose source already completed. Adoption is a
/// one-way transfer: the player must not call runtime.prepare again for a job
/// it has already downloaded and verified.
class ReusablePlaybackJobs {
  ReusablePlaybackJobs(this.runtime);

  final AppRuntime runtime;
  final _entries = <String, _ReusableLeaseState>{};

  PlaybackJob prepare(
    String vid, {
    String quality = 'best',
    void Function(PreparationProgress)? onProgress,
    bool background = false,
  }) {
    final key = '${vid}_$quality';
    final previous = _entries.remove(key);
    if (previous != null && !previous.retired) previous.prefetchRelease();
    final inner = runtime.prepare(
      vid,
      quality: quality,
      onProgress: onProgress,
      background: background,
    );
    final state = _ReusableLeaseState(this, inner, key);
    final lease = _PrefetchLease(state);
    _entries[key] = state;
    unawaited(
      inner.source
          .then<void>((_) {
            if (identical(_entries[key], state) && !state.retired) {
              state.markReady();
            }
          })
          .catchError((Object _) {
            _forget(state);
          }),
    );
    return lease;
  }

  /// Returns the already-ready lease for [vid]/[quality], or null when the
  /// prefetch has not finished or was retired before the user came back.
  PlaybackJob? take(String vid, String quality) {
    final key = '${vid}_$quality';
    final state = _entries[key];
    if (state == null || !state.ready || state.retired) return null;
    _entries.remove(key);
    state.adopt();
    return _PlaybackLease(state);
  }

  void _forget(_ReusableLeaseState state) {
    if (identical(_entries[state.key], state)) _entries.remove(state.key);
  }

  void dispose() {
    for (final state in _entries.values.toList()) {
      state.prefetchRelease();
    }
    _entries.clear();
  }
}

/// PrefetchWindow only needs [AppRuntime.prepare]. Giving it a thin wrapper
/// lets the player remember ready leases without changing the window itself.
class _PrefetchRuntime implements AppRuntime {
  _PrefetchRuntime(this.inner, this.jobs);

  final AppRuntime inner;
  final ReusablePlaybackJobs jobs;

  @override
  CatalogRepository get catalog => inner.catalog;

  @override
  PlaybackJob prepare(
    String vid, {
    String quality = 'best',
    void Function(PreparationProgress)? onProgress,
    bool background = false,
  }) => jobs.prepare(
    vid,
    quality: quality,
    onProgress: onProgress,
    background: background,
  );

  @override
  Future<void> evict(String vid, {String quality = 'best'}) =>
      inner.evict(vid, quality: quality);

  @override
  Future<int> cacheBytes() => inner.cacheBytes();

  @override
  Future<void> clearCache() => inner.clearCache();

  @override
  Future<void> dispose() => inner.dispose();
}

class PlayerPage extends StatefulWidget {
  final AppRuntime runtime;
  final DramaDetail detail;
  final int initialPosition;
  final Duration initialOffset;
  final bool cachedOnly, resumeLastEpisode;
  final String? cachedQuality;

  /// A merged product plays from the library's own file instead of a cached
  /// episode: [detail] then holds one synthetic episode whose vid is the merge
  /// id, and this names the resource the player should open.
  ///
  /// That id is not a catalog drama, so a product records no watch history: 我的
  /// 页 could not resolve it, and 继续观看 would offer a row that cannot resume.
  final String? mergeId;
  final PlaybackReturnRecommendations? returnRecommendations;
  const PlayerPage({
    super.key,
    required this.runtime,
    required this.detail,
    this.initialPosition = 0,
    this.initialOffset = Duration.zero,
    this.cachedOnly = false,
    this.resumeLastEpisode = false,
    this.cachedQuality,
    this.mergeId,
    this.returnRecommendations,
  });
  @override
  State<PlayerPage> createState() => _PlayerPageState();
}

class _PlayerPageState extends State<PlayerPage>
    with WidgetsBindingObserver, RouteAware {
  // macOS 窗口过去无条件强制深色，切到浅色后整页仍是深底；现在统一跟随
  // 全局亮度，视频画面照旧由 _video() 保持黑底，控制条/选集面板随主题变亮。
  ThemeData get playbackTheme => Theme.of(context);

  bool windowPinned = false;
  bool pinUpdating = false;
  ModalRoute<dynamic>? _observedRoute;
  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (macHost) {
      final route = ModalRoute.of(context);
      if (route is PageRoute<dynamic> && route != _observedRoute) {
        macPlaybackRoutes.unsubscribe(this);
        _observedRoute = route;
        macPlaybackRoutes.subscribe(this, route);
      }
    }
  }

  @override
  void didPush() {
    unawaited(MacWindow.playerVisible(this, true));
  }

  @override
  void didPopNext() {
    unawaited(MacWindow.playerVisible(this, true));
  }

  @override
  void didPushNext() {
    unawaited(MacWindow.playerVisible(this, false));
  }

  @override
  void didPop() {
    unawaited(MacWindow.releasePlayer(this));
    unawaited(screenWakeLock.release());
  }

  final playbackFocus = FocusNode(debugLabel: 'player-shortcuts');
  late final Player player;
  final platformPlayback = PlaybackPlatform();
  Future<void> platformUpdates = Future.value();
  bool appBackground = false, preparationInterrupted = false;
  bool fullscreen = false, menuOpen = false;

  /// 剧院模式：隐藏顶栏与侧栏选集，画面铺满；与全屏互斥。
  bool theater = false;

  /// 最近一次从解码器拿到的视频尺寸：影院模式据此把窗口调成无黑边比例。
  int? _videoWidth, _videoHeight;
  bool hasPlayed = false, returnEligible = false, recommendationOpen = false;
  int _recommendationTicket = 0;
  Timer? returnTimer;
  String? _historyVid;
  bool _episodePlayed = false, _episodeCompleted = false;
  DateTime? _historySaved;
  late Duration _resumeOffset;
  Duration _resumeSnapshotOffset = Duration.zero;

  void _saveHistory({bool force = false}) {
    if (widget.mergeId != null ||
        !_episodePlayed ||
        _historyVid == null ||
        _historyVid != sourceVid ||
        preparing) {
      return;
    }
    final at = DateTime.now();
    if (!force &&
        _historySaved != null &&
        at.difference(_historySaved!).inSeconds < 10) {
      return;
    }
    _historySaved = at;
    final episode = detail.episodes[position];
    final record = WatchRecord(
      drama: detail.drama,
      vid: episode.vid,
      episode: episode.index,
      positionMs:
          (tvBuild
                  ? tvPlayback.position
                  : platformPlayback.externalPosition ??
                        player.state.position) ==
              Duration.zero
          ? _resumeSnapshotOffset.inMilliseconds
          : (tvBuild
                    ? tvPlayback.position
                    : platformPlayback.externalPosition ??
                          player.state.position)
                .inMilliseconds,
      durationMs: (tvBuild ? tvPlayback.duration : player.state.duration)
          .inMilliseconds,
      updated: at,
      quality: quality,
      local: widget.cachedOnly,
      finished: _episodeCompleted,
    );
    unawaited(
      personalLibraryFor(widget.runtime).record(record).catchError((Object _) {
        if (mounted) _redraw(() => playbackNotice = '观看记录保存失败，请检查本地存储空间');
      }),
    );
  }

  static final recommendations = PlaybackReturnRecommendations();

  late final VideoController controller;
  final tvPlayback = TvPlaybackController();
  bool tvCompletionReported = false;
  final subscriptions = <StreamSubscription<dynamic>>[];
  PlaybackJob? job;
  late final PrefetchWindow prefetch;
  String quality = 'best';
  String? sourceVid, sourceQuality;
  CastService? castService;
  PreparationProgress? progress;
  final preparationStages = <String>[];
  Object? error;

  /// TV 首播的一次性自动重试预算。已经自动重试过就不再自动重试，
  /// 失败卡片交给用户；换集时重置，让新的一集有同样的机会。
  bool _firstPlayAutoRetryUsed = false;

  /// 自动连播的一次性延迟重播：上一集 platform view 拆除期间新 controller
  /// 可能瞬时打不开，晚一点重播即可；手动重试/选集不受影响。
  final autoNextRecovery = AutoNextRecovery();

  /// 「详情」是否展开。错误卡片第一眼只给一句原因，三层来源清单藏在里面。
  bool errorDetailOpen = false;
  String? audioNotice, playbackNotice;
  late final String cachedPreference;
  late EpisodePageTransition _episodeTransition;
  late final ReusablePlaybackJobs _prefetchJobs;
  late final _PrefetchRuntime _prefetchRuntime;
  bool preparing = true, autoNext = true, playing = false;

  /// TV 用 video_player 的 platform view，不带 media_kit_video 那种 wake lock。
  /// 只在 TV 播放期间持有屏幕锁，暂停/出错/离页即释放。
  final screenWakeLock = ScreenWakeLock();
  final episodeWorkspace = GlobalKey<EpisodeWorkspaceState>();
  final compactControls = GlobalKey<CompactControlsState>();
  final centerOverlay = GlobalKey<PlayerCenterOverlayState>();

  /// The two handles into the 选集 list. One pair serves both shapes of the
  /// panel -- the drawer on the wide surface, the sheet on the tall one --
  /// because only one of them is ever in the tree.
  final episodesScroll = ScrollController();
  final episodeGrid = GlobalKey();

  /// The control bar talks to this, never to [player] directly, so the bar can
  /// be mounted in a widget test with a fake behind the same interface.
  late final TransportPlayer transport;

  /// Recomputed every frame from the host, the orientation and the width; the
  /// episode panel reads it to know whether the bar already carries 清晰度.
  ControlSurface surface = ControlSurface.mobilePortrait;
  bool streamBuffering = false;
  double boostFrom = 1.0;
  bool _speedBoosted = false;

  /// The level M comes back to; 0 would not be a level worth returning to.
  double muteFrom = 100;
  Timer? edgeNoticeTimer;
  bool episodeHintDismissed = false;
  late int position;
  int generation = 0;

  /// 竖版切集页：页面只承载每集的遮罩，Video 单实例始终留在 Stack 底层。
  /// 移动端的拖拽由 [EpisodeFollowPager] 搬运，其它端由 EpisodeSwipeArea 的
  /// 阈值手势经 [_stepByPage] 驱动动画。
  late PageController _pageController;
  int _pageAnimationToken = 0;
  bool _pageAnimating = false;
  static const Duration _pageStepDuration = Duration(milliseconds: 220);

  /// 当前正在播放的剧详情。跨源自动回退命中后整体换成备选源的详情
  /// （剧名、集列表随之切换），失败兜底路径保持构造入参不变。
  late DramaDetail _detail;
  DramaDetail get detail => _detail;

  /// 自动跨源已试过的来源 id（含最初失败源），resolver 据此排除，防来回横跳。
  final Set<String> _crossTriedSources = <String>{};

  /// 一次播放会话里最多自动跨源两次，避免逐源搜索链无限拉长播放等待。
  int _crossAttempts = 0;
  List<TvQualityOption> tvQualities = const [TvQualityOption('best', '自动')];
  final tvQualityCache = <String, List<TvQualityOption>>{};
  bool tvQualitiesLoading = false;
  String? tvQualitiesError;
  int tvQualityTicket = 0;

  Future<void> _loadTvQualities() async {
    final vid = detail.episodes[position].vid;
    final ticket = ++tvQualityTicket;
    _redraw(() {
      tvQualitiesLoading = true;
      tvQualitiesError = null;
    });
    try {
      final runtime = widget.runtime;
      final List<TvQualityOption> values;
      if (widget.cachedOnly && runtime is LocalMediaRuntime) {
        final files = await runtime.localEpisodes();
        final available =
            files
                .where((f) => f.vid == vid)
                .map((f) => f.quality)
                .toSet()
                .toList()
              ..sort();
        values = [
          for (final q in available)
            TvQualityOption(
              q,
              q == 'best' || q == 'auto' ? '自动（已缓存）' : '$q（已缓存）',
            ),
        ];
      } else if (tvQualityCache.containsKey(vid)) {
        values = tvQualityCache[vid]!;
      } else if (runtime is VideoQualityRuntime) {
        values = [
          for (final q in await runtime.videoQualities(vid))
            TvQualityOption(
              q.value,
              q.label,
              detail: q.width > 0 && q.height > 0
                  ? '${q.width}×${q.height}'
                  : '',
            ),
        ];
        tvQualityCache[vid] = values;
      } else {
        throw StateError('当前播放来源未提供清晰度信息');
      }
      if (!mounted ||
          ticket != tvQualityTicket ||
          detail.episodes[position].vid != vid) {
        return;
      }
      _redraw(() {
        tvQualities = [
          if (!values.any((q) => q.value == quality))
            TvQualityOption(
              quality,
              quality == 'best' ? '自动（当前）' : '$quality（当前）',
            ),
          ...values,
        ];
        tvQualitiesLoading = false;
      });
    } catch (_) {
      if (mounted && ticket == tvQualityTicket) {
        _redraw(() {
          tvQualitiesLoading = false;
          tvQualitiesError = '清晰度信息暂不可用，可重试';
        });
      }
    }
  }

  Future<void> _changeTvQuality(String value) async {
    if (value == quality || !tvQualities.any((q) => q.value == value)) return;
    final offset = tvPlayback.position;
    final resume = error != null || tvPlayback.playing;
    quality = value;
    _resumeOffset = offset;
    await _play(position, resumePlaying: resume);
  }

  /// The same move the episode panel's dropdown used to make, now from the
  /// control bar: keep the clock and re-fetch the source at another level.
  void _changeSourceQuality(String value) {
    if (value == quality) return;
    final resume = playing;
    quality = value;
    _play(position, resumePlaying: resume);
  }

  Future<void> _seekTv(Duration target) async {
    if (preparing || tvDuration == Duration.zero) return;
    try {
      await tvPlayback.seek(target);
      _resumeSnapshotOffset = Duration.zero;
      if (target < tvDuration) _episodeCompleted = false;
      _saveHistory(force: true);
    } catch (_) {
      if (mounted) _redraw(() => playbackNotice = '进度调整失败，请重试');
    }
  }

  Duration tvPosition = Duration.zero, tvDuration = Duration.zero;
  final panelRevision = ValueNotifier<int>(0);
  bool sheetOpen = false;
  void _redraw(VoidCallback update) {
    if (!mounted) return;
    setState(update);
    panelRevision.value++;
  }

  @override
  void initState() {
    super.initState();
    // 跨源自动回退成功后 _detail 换成备选源的详情；其余路径恒等于构造入参。
    _detail = widget.detail;
    final runtime = widget.runtime;
    if (runtime is DownloadRuntime) runtime.downloads.playbackEntered();
    if (runtime is MergeRuntime) runtime.merges.playbackEntered();
    if (!widget.cachedOnly && runtime is LibraryCacheRuntime) {
      unawaited(
        rememberDramaMetadata(runtime, detail).catchError((Object _) {}),
      );
    }
    position = widget.initialPosition;
    _pageController = PageController(
      initialPage: position,
      viewportFraction: 1,
    );
    _resumeOffset = widget.initialOffset;
    final preferences = settingsFor(widget.runtime);
    _episodeTransition = preferences.episodePageTransition;
    cachedPreference = widget.cachedQuality ?? preferences.defaultQuality;
    quality = cachedPreference;
    tvQualities = [
      TvQualityOption(
        quality,
        quality == 'best' || quality == 'auto' ? '自动' : quality,
      ),
    ];
    autoNext = preferences.autoNext;
    episodeHintDismissed = preferences.episodeSwipeHintShown;
    _prefetchJobs = ReusablePlaybackJobs(widget.runtime);
    _prefetchRuntime = _PrefetchRuntime(widget.runtime, _prefetchJobs);
    prefetch = PrefetchWindow(
      runtime: _prefetchRuntime,
      episodes: detail.episodes,
      onChanged: () {
        if (mounted) _redraw(() {});
      },
    );
    WidgetsBinding.instance.addObserver(this);
    player = Player();
    transport = MediaKitTransport(player);
    if (tvBuild) tvPlayback.addListener(_tvChanged);
    if (!tvBuild) {
      controller = VideoController(
        player,
        configuration: const VideoControllerConfiguration(
          // GitHub-hosted macOS runners expose no accelerated OpenGL pixel format,
          // and media_kit_video force-unwraps CGLChoosePixelFormat's result, which
          // aborts the process. CPU rendering is the only native path available there.
          enableHardwareAcceleration: !softwareVideo,
          hwdec: softwareVideo ? 'no' : null,
        ),
      );
    }
    subscriptions.add(
      player.stream.error.listen((value) {
        if (mounted && value.isNotEmpty) {
          final lower = value.toLowerCase();
          if (lower.contains('audio device') || lower.contains('no sound')) {
            _redraw(() => audioNotice = '声音暂不可用，画面可以继续播放。请检查音频输出设备。');
          } else {
            _redraw(() => error = value);
          }
        }
      }),
    );
    subscriptions.add(
      player.stream.playing.listen((value) {
        if (value) {
          hasPlayed = true;
          _episodePlayed = true;
        }
        if (!value) _saveHistory(force: true);
        if (mounted && value != playing) _redraw(() => playing = value);
        // 非 TV 路径由 media_kit_video 自己持有 wake lock，这里只管 TV。
        unawaited(screenWakeLock.setActive(tvBuild && value && error == null));
      }),
    );
    subscriptions.add(
      player.stream.position.listen((value) {
        if (value > Duration.zero) _resumeSnapshotOffset = Duration.zero;
        if (player.state.playing) _saveHistory();
      }),
    );
    // 影院模式的无黑边窗口跟随真实视频比例（首帧之后才拿到尺寸）。
    subscriptions.add(
      player.stream.width.listen((value) {
        if (_videoWidth != value) _redraw(() => _videoWidth = value);
        _applyTheaterAspect();
      }),
    );
    subscriptions.add(
      player.stream.height.listen((value) {
        if (_videoHeight != value) _redraw(() => _videoHeight = value);
        _applyTheaterAspect();
      }),
    );
    subscriptions.add(
      player.stream.buffering.listen((value) {
        // A mid-clip stall is the backend's, not this page's preparing flag.
        if (mounted && value != streamBuffering) {
          _redraw(() => streamBuffering = value);
        }
      }),
    );
    HardwareKeyboard.instance.addHandler(_macEscape);
    platformPlayback.onWindowFocused = _restoreKeyboardFocus;
    platformPlayback.onExternalProgress = () =>
        _saveHistory(force: platformPlayback.externalPlaying == false);
    platformPlayback.onExternalCompleted = () => _completed(true);
    platformPlayback.floating.addListener(_platformChanged);
    platformPlayback.platformPip.addListener(_platformChanged);
    platformPlayback.nativeFullscreen.addListener(_nativeFullscreenChanged);
    if (castSupported(widget.runtime)) {
      // The session belongs to the app, so this page only borrows it.
      castService = castServiceFor(widget.runtime)..addListener(_onCastChanged);
    }
    if (runtime is ConfigurableRuntime) {
      subscriptions.add(
        runtime.settingsChanges.listen((_) {
          final latest = settingsFor(runtime);
          autoNext = latest.autoNext;
          _episodeTransition = latest.episodePageTransition;
          _configurePlatform();
          if (appBackground &&
              !allowBackgroundPlayback(
                tv: tvBuild,
                enabled: settingsFor(runtime).backgroundPlayback,
              ) &&
              !platformPlayback.floating.value) {
            _pausePlayback();
          }
          if (mounted) _redraw(() {});
        }),
      );
    }
    _configurePlatform();
    subscriptions.add(player.stream.completed.listen(_completed));
    _play(position, resumeSeries: widget.resumeLastEpisode);
  }

  @override
  void didUpdateWidget(covariant PlayerPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (identical(oldWidget.detail, widget.detail)) return;
    final next = widget.detail.episodes;
    if (next.isEmpty) return;
    final previous = oldWidget.detail.episodes;
    final oldVid = previous.isEmpty
        ? null
        : previous[position.clamp(0, previous.length - 1).toInt()].vid;
    var target = position.clamp(0, next.length - 1).toInt();
    // 集列表换了源时按 vid 对齐，裸集号会把用户带到另一集。
    if (oldVid != null) {
      final found = next.indexWhere((episode) => episode.vid == oldVid);
      if (found >= 0) target = found;
    }
    if (target != position || !identical(_detail, widget.detail)) {
      _redraw(() {
        _detail = widget.detail;
        position = target;
      });
    }
    prefetch.retarget(widget.detail.episodes);
    _syncPrefetch();
    _syncPageTo(target);
  }

  void _completed(bool value) {
    if (!value || !mounted || preparing || error != null) return;
    if (!_episodeCompleted) {
      _episodeCompleted = true;
      _episodePlayed = true;
      _saveHistory(force: true);
    }
    if (!autoNext || position + 1 >= detail.episodes.length) return;
    final current = detail.episodes[position],
        next = detail.episodes[position + 1];
    if (widget.cachedOnly && !localEpisodesAreConsecutive(current, next)) {
      _redraw(
        () =>
            playbackNotice = '第 ${current.index + 1} 集尚未缓存，已停止连播。可手动选择其他已缓存分集。',
      );
      return;
    }
    final target = position + 1;
    autoNextRecovery.begin(target);
    unawaited(
      _play(target).then((_) {
        final failure = error;
        if (failure == null) {
          autoNextRecovery.settle();
          return;
        }
        autoNextRecovery.fail(
          failure,
          active: () => mounted && position == target && !appBackground,
          retry: (next) => _play(next),
        );
      }),
    );
  }

  void _restoreKeyboardFocus() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted &&
          ModalRoute.of(context)?.isCurrent == true &&
          !sheetOpen &&
          !menuOpen &&
          !recommendationOpen) {
        playbackFocus.requestFocus();
      }
    });
  }

  // Native full-screen transitions can temporarily move Flutter focus to its
  // root scope. Escape must remain available during that window transition.
  bool _macEscape(KeyEvent event) {
    if (!macHost ||
        event is! KeyDownEvent ||
        event.logicalKey != LogicalKeyboardKey.escape ||
        !mounted ||
        ModalRoute.of(context)?.isCurrent != true ||
        sheetOpen ||
        menuOpen ||
        recommendationOpen) {
      return false;
    }
    _back();
    return true;
  }

  void _nativeFullscreenChanged() {
    final value = platformPlayback.nativeFullscreen.value;
    if (mounted && value != null && value != fullscreen) {
      _redraw(() => fullscreen = value);
      compactControls.currentState?.show();
      _restoreKeyboardFocus();
    }
  }

  void _platformChanged() {
    if (macHost) {
      unawaited(
        MacWindow.playerPinned(
          this,
          windowPinned && !platformPlayback.platformPip.value,
        ),
      );
    }
    if (mounted) _redraw(() {});
  }

  Future<void> _toggleWindowPin() async {
    if (pinUpdating) return;
    _redraw(() => pinUpdating = true);
    final next = !windowPinned;
    try {
      // This user action reports platform failures rather than claiming success.
      await MacWindow.channel.invokeMethod<void>('topmost', next);
      if (!mounted) {
        await MacWindow.releasePlayer(this);
        return;
      }
      await MacWindow.playerPinned(
        this,
        next && !platformPlayback.platformPip.value,
      );
      if (mounted) _redraw(() => windowPinned = next);
    } on PlatformException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('窗口置顶未能生效，请重试')));
      }
    } on MissingPluginException {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('当前运行环境不支持窗口置顶')));
      }
    } finally {
      if (mounted) _redraw(() => pinUpdating = false);
    }
  }

  void _tvChanged() {
    if (!mounted) return;
    final value = tvPlayback;
    final wasPlaying = playing;
    if (value.playing) {
      hasPlayed = true;
      _episodePlayed = true;
    }
    if (value.position > Duration.zero) _resumeSnapshotOffset = Duration.zero;
    _redraw(() {
      tvPosition = value.position;
      tvDuration = value.duration;
      playing = value.playing;
      // video_player 的平台错误只以字符串到达这里：包成类型后错误卡片能给出
      // 「播放器没能打开这一集」而不是一串平台文案；取源阶段已经落下的
      // 具体异常更精确，不要被字符串覆盖。
      if (value.error != null && error == null) {
        final runtimeFailure = PlaybackRuntimeError(value.error!);
        error = runtimeFailure;
        autoNextRecovery.fail(
          runtimeFailure,
          active: () => mounted && !appBackground,
          retry: (next) => _play(next),
        );
      }
    });
    if (playing) _saveHistory();
    if (wasPlaying && !playing) _saveHistory(force: true);
    // _tvChanged 只在 tvBuild 下注册，播放状态变化直接同步屏幕锁。
    unawaited(screenWakeLock.setActive(value.playing && value.error == null));
    if (value.completed && !tvCompletionReported) {
      tvCompletionReported = true;
      _completed(true);
    }
  }

  Future<void> _pausePlayback() =>
      tvBuild ? tvPlayback.pause() : player.pause();

  void _configurePlatform() {
    if (tvBuild) return;
    platformUpdates = platformUpdates.catchError((Object _) {}).then((_) async {
      if (!mounted) return;
      try {
        await platformPlayback.configure(
          player,
          tvBuild
              ? settingsFor(widget.runtime).copyWith(
                  backgroundPlayback: false,
                  backgroundDownloads: false,
                  floatingPlayback: false,
                )
              : settingsFor(widget.runtime),
          '${detail.drama.title} · 第 ${detail.episodes[position].index} 集',
          step: (offset) async => _step(offset),
          foregroundMedia: tvBuild,
        );
      } catch (_) {
        if (mounted) {
          _redraw(() => playbackNotice = '后台媒体控制暂不可用，请检查系统权限或返回设置重试。');
        }
      }
    });
  }

  Future<void> _configurePlatformForFloating() async {
    _configurePlatform();
    await platformUpdates;
  }

  Future<void> _floating() async {
    if (preparing || sourceVid == null) return;
    try {
      episodeWorkspace.currentState?.hide();
      if (fullscreen) await _setFullscreen(false);
      if (macHost) await platformPlayback.fullscreenUpdates;
      if (platformPlayback.floating.value) {
        await platformPlayback.exit(player);
      } else {
        if (macHost && !settingsFor(widget.runtime).floatingPlayback) {
          final runtime = widget.runtime;
          if (runtime is ConfigurableRuntime) {
            await runtime.saveSettings(
              settingsFor(runtime).copyWith(floatingPlayback: true),
            );
          }
          await platformUpdates;
          await _configurePlatformForFloating();
        }
        await platformPlayback.enter(
          player,
          player.state.playlist.medias.single.uri,
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              e is StateError ? e.message : '当前设备无法进入悬浮模式，请检查画中画权限或系统支持。',
            ),
          ),
        );
      }
    }
  }

  void _onCastChanged() {
    if (!mounted) return;
    final service = castService;
    // The television owns playback, so the phone yields instead of double audio.
    if (service != null && service.active && playing) {
      unawaited(_pausePlayback());
    }
  }

  Future<void> _cast() async {
    final service = castService;
    if (service == null || preparing || sourceVid == null) return;
    episodeWorkspace.currentState?.hide();
    compactControls.currentState?.hide();
    if (fullscreen) await _setFullscreen(false);
    if (!service.active) {
      unawaited(service.browse());
      final renderer = await showCastDevicePicker(context, service);
      if (renderer == null || !mounted) return;
      await service.open(
        detail: detail,
        index: position,
        renderer: renderer,
        quality: sourceQuality ?? quality,
        expectedDuration: player.state.duration == Duration.zero
            ? null
            : player.state.duration,
      );
      if (!mounted) return;
      if (!service.active) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(service.error ?? '电视拒绝接管播放，请稍后再试。')),
        );
        return;
      }
    }
    // A non-null result means the viewer pressed 退出投屏; closing the page leaves
    // the television running and the floating window holding the handle.
    final resumeAt = await showCastRemote(context, service);
    if (!mounted) return;
    if (resumeAt != null && resumeAt > Duration.zero) {
      await player.seek(resumeAt);
    }
    _saveHistory(force: true);
    _redraw(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed) _saveHistory(force: true);
    if (state == AppLifecycleState.resumed) {
      final returned = appBackground && returnEligible;
      appBackground = false;
      if (preparationInterrupted) {
        preparationInterrupted = false;
        _play(position);
      } else {
        _syncPrefetch();
      }
      if (returned) {
        returnEligible = false;
        returnTimer?.cancel();
        returnTimer = Timer(
          const Duration(milliseconds: 800),
          _recommendCapability,
        );
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      appBackground = true;
      autoNextRecovery.cancel();
      returnTimer?.cancel();
      returnEligible =
          hasPlayed &&
          !platformPlayback.floating.value &&
          !platformPlayback.transitioning;
      final preferences = settingsFor(widget.runtime);
      if (!allowBackgroundPreparation(
        tv: tvBuild,
        enabled: preferences.backgroundDownloads,
      )) {
        prefetch.clear();
        if (preparing &&
            !allowBackgroundPlayback(
              tv: tvBuild,
              enabled: preferences.backgroundPlayback,
            )) {
          preparationInterrupted = true;
          job?.cancel();
        }
      }
      if (!allowBackgroundPlayback(
            tv: tvBuild,
            enabled: preferences.backgroundPlayback,
          ) &&
          !platformPlayback.floating.value) {
        _pausePlayback();
      }
    }
    // inactive also covers notification permission dialogs and brief window
    // transitions; it must not interrupt audio or a PiP hand-off.
  }

  /// 播放失败自动跨源：只对「三层都没片源 / 地址不被支持」两类取源失败
  /// 触发，且仅在有线上的跨源门面、还有未试过的启用源、预算未用完时。
  /// 命中后整体换轨到备选源的详情并按同集号对齐，从该集开头续播；
  /// 返回 true 表示错误已由本次换轨接管，调用方不要再落失败卡片。
  Future<bool> _tryCrossSource(Object failure, int ticket) async {
    final kind = PlaybackFailure.classify(failure).kind;
    if (kind != PlaybackFailureKind.noSource &&
        kind != PlaybackFailureKind.sourceRejected) {
      return false;
    }
    if (widget.cachedOnly || widget.mergeId != null) return false;
    if (_crossAttempts >= 2) return false;
    final SourceSearchFacade? facade =
        widget.runtime.catalog is SourceSearchFacade
        ? widget.runtime.catalog as SourceSearchFacade
        : null;
    if (facade == null) return false;

    final resolver = SourceResolver(facade);
    final current = resolver.currentSourceId(detail.episodes[position].vid);
    final episodeIndex = detail.episodes[position].index;
    final match = await resolver.resolve(
      title: detail.drama.title,
      excludeId: current,
      excludeIds: _crossTriedSources,
      episodeIndex: episodeIndex,
    );
    // 搜索期间用户可能已换集或退出：旧 ticket 失效就放弃这次回退。
    if (!mounted || ticket != generation || match == null) return false;

    var aligned = 0;
    for (var i = 0; i < match.detail.episodes.length; i++) {
      if (match.detail.episodes[i].index == episodeIndex) {
        aligned = i;
        break;
      }
    }
    _crossAttempts++;
    _crossTriedSources.add(current);
    _crossTriedSources.add(match.sourceId);
    // 预取窗口换到新源集列表：撤销在途的旧源预热，避免后台继续下旧剧。
    prefetch.retarget(match.detail.episodes);
    _resumeOffset = Duration.zero; // 方案边界：切源后从该集开头播，不同步进度。
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text('当前片源无法播放，已自动切换到 ${match.sourceLabel}')),
    );
    _redraw(() => _detail = match.detail);
    await _play(aligned);
    return true;
  }

  /// TV 首播的一次性自动重试。TV 没有边下边看的早通道，整段下载/解密/校验
  /// 都在首帧之前，取源侧的瞬时故障很常见；这里用新的 generation 重新
  /// prepare、重新 open，旧 ticket 的回调与播放器代次一律失效。
  ///
  /// 只对「还没出过画面」的瞬时失败开放一次；取消、本地缺文件、源被拒都
  /// 不重试，后台生命周期造成的取消会在回到前台时由 _play 自己恢复。
  bool _tryFirstPlayRetry(Object failure, int ticket, bool? resumePlaying) {
    if (!mounted || ticket != generation) return false;
    if (!shouldRetryFirstPlay(
      error: failure,
      tv: tvBuild,
      played: hasPlayed,
      retryUsed: _firstPlayAutoRetryUsed,
      interrupted: preparationInterrupted,
      backgrounded: appBackground,
    )) {
      return false;
    }
    _firstPlayAutoRetryUsed = true;
    unawaited(
      _play(position, resumePlaying: resumePlaying, resumeSeries: false),
    );
    return true;
  }

  Future<void> _play(
    int selected, {
    bool? resumePlaying,
    bool resumeSeries = false,
  }) async {
    if (selected < 0 || selected >= detail.episodes.length) return;
    if (selected != position) {
      _resumeOffset = Duration.zero;
      _firstPlayAutoRetryUsed = false;
      tvQualityTicket++;
      tvQualitiesLoading = false;
      tvQualitiesError = null;
      tvQualities = [
        TvQualityOption(quality, quality == 'best' ? '自动' : quality),
      ];
    }
    _saveHistory(force: true);
    _historyVid = null;
    _episodePlayed = false;
    _episodeCompleted = false;
    tvCompletionReported = false;
    final ticket = ++generation;
    final startupClock = Stopwatch()..start();
    final openClock = Stopwatch();
    var preparationDuration = Duration.zero;
    Object? startupError;
    PlaybackJob? active;
    final keepPip = macHost && platformPlayback.platformPip.value;
    final previous = job;
    final discard = error != null;
    final oldVid = sourceVid, oldQuality = sourceQuality;
    job = null;
    previous?.cancel();
    if (!mounted) return;
    _redraw(() {
      position = selected;
      preparing = true;
      error = null;
      errorDetailOpen = false;
      audioNotice = null;
      playbackNotice = null;
      progress = const PreparationProgress('正在准备');
      preparationStages.clear();
    });
    _syncPageTo(selected);
    try {
      // Close the old data source before releasing the cache pin (Windows too).
      if (tvBuild) {
        await tvPlayback.close();
      } else {
        await player.stop();
      }
      if (!keepPip || discard) previous?.release();
      if (!widget.cachedOnly &&
          discard &&
          oldVid != null &&
          oldQuality != null) {
        await widget.runtime.evict(oldVid, quality: oldQuality);
      }
      if (!mounted || ticket != generation) return;
      try {
        final library = personalLibraryFor(widget.runtime);
        await library.flush();
        await library.load();
        if (!mounted || ticket != generation) return;
        final start = library.playbackStart(
          detail,
          selected: resumeSeries ? null : selected,
        );
        selected = start.index;
        if (_resumeOffset == Duration.zero) _resumeOffset = start.offset;
        if (position != selected) {
          _redraw(() => position = selected);
          _syncPageTo(selected);
        }
      } catch (_) {
        if (mounted) _redraw(() => playbackNotice = '观看记录暂不可用，将从头播放');
      }
      if (!mounted || ticket != generation) return;
      if (widget.cachedOnly && widget.mergeId == null) {
        final files = await (widget.runtime as LocalMediaRuntime)
            .localEpisodes();
        if (!mounted || ticket != generation) return;
        final available = localQualityFor(
          detail.episodes[selected].vid,
          files,
          quality,
        );
        if (available == null) throw StateError('该集本地缓存已不存在，连播已停止；不会自动联网下载。');
        quality = available;
      }
      // 回看已预取完成的集时直接接管那份租约：旧路径会对同一 vid 再 prepare
      // 一次，而预取租约随后又被窗口移出释放，缓存文件可能在二次命中前被
      // 回收，于是用户看到「这一集没能准备好」。ready 的源已在本地校验完，
      // 没有理由再走一次网络/下载竞态。
      final reusable = widget.mergeId == null && !widget.cachedOnly
          ? _prefetchJobs.take(detail.episodes[selected].vid, quality)
          : null;
      active =
          reusable ??
          (widget.mergeId != null
              ? (widget.runtime as MergeRuntime).prepareMerged(widget.mergeId!)
              : widget.cachedOnly
              ? (widget.runtime as LocalMediaRuntime).prepareLocal(
                  detail.episodes[selected].vid,
                  quality: quality,
                )
              : widget.runtime.prepare(
                  detail.episodes[selected].vid,
                  quality: quality,
                  onProgress: (p) {
                    if (mounted && ticket == generation) {
                      _redraw(() {
                        progress = p;
                        if (preparationStages.isEmpty ||
                            preparationStages.last != p.label) {
                          preparationStages.add(p.label);
                        }
                      });
                    }
                  },
                ));
      job = active;
      _syncPrefetch();
      sourceVid = detail.episodes[selected].vid;
      sourceQuality = quality;
      // A progressive lane serves the decrypted prefix over a local origin
      // while its transfer still runs. Opening that is the whole point of the
      // setting, so the finished file is awaited after the open instead of
      // before it: a second open would restart the video already on screen.
      // PiP hands its URL to the platform window, which expects a file.
      String? earlyUrl;
      if (!tvBuild &&
          !widget.cachedOnly &&
          !keepPip &&
          active is EarlyPlayableJob) {
        final early = await (active as EarlyPlayableJob).earlySource;
        if (!mounted || ticket != generation) {
          active.release();
          return;
        }
        if (early != null) earlyUrl = early;
      }
      final source = earlyUrl ?? await active.source;
      preparationDuration = startupClock.elapsed;
      if (!mounted || ticket != generation) {
        active.release();
        return;
      }
      bool mayPlay() =>
          (resumePlaying ?? true) &&
          (!appBackground ||
              allowBackgroundPlayback(
                tv: tvBuild,
                enabled: settingsFor(widget.runtime).backgroundPlayback,
              ) ||
              platformPlayback.floating.value);
      final offset = _resumeOffset;
      _resumeSnapshotOffset = offset;
      // Media.start is applied by the native file-loaded hook; an immediate
      // seek after open can run before the demuxer has loaded the timeline.
      openClock.start();
      if (tvBuild) {
        await tvPlayback.open(source, offset: offset, play: mayPlay());
      } else {
        await player.open(
          Media(source, start: offset > Duration.zero ? offset : null),
          play: mayPlay() && !(macHost && platformPlayback.platformPip.value),
        );
        if (keepPip) {
          final replaced = await platformPlayback.replaceFloating(
            player,
            source,
            offset: offset,
            play: mayPlay(),
          );
          if (replaced) {
            _episodePlayed = true;
            hasPlayed = true;
          } else if (mayPlay()) {
            await player.play();
          }
          previous?.release();
        }
      }
      openClock.stop();
      if (earlyUrl != null) {
        // The player is already watching the growing stream, so the finished
        // file is off the playback path. It is still awaited: that is what
        // reports a transfer which dies before its last byte, and the notice
        // says so without throwing away the frames already on screen.
        unawaited(
          active.source.then(
            (_) {},
            onError: (Object _) {
              if (mounted && ticket == generation) {
                _redraw(() => playbackNotice = '本集下载未完成，播放可能在结尾中断');
              }
            },
          ),
        );
      }
      if (!mounted || ticket != generation) return;
      _resumeOffset = Duration.zero;
      // The app can become hidden while the native player is opening a file.
      if (!mayPlay()) await _pausePlayback();
      if (!mounted || ticket != generation) return;
      _redraw(() => preparing = false);
      _historyVid = sourceVid;
      if (playing) _saveHistory(force: true);
      _syncPrefetch();
      _configurePlatform();
    } catch (e) {
      startupError = e;
      previous?.release();
      // 失败的这次取源也要归还租约；否则下一次重试带着旧租约重新排队。
      final failed = active;
      if (failed != null && !identical(failed, previous)) failed.release();
      if (identical(job, failed)) job = null;
      if (mounted && ticket == generation) {
        // 自动跨源：仅取源层明确「没片源 / 地址不被支持」且存在其它启用源时
        // 才换轨；网络/超时/取消这类与来源无关的错误不跨源，避免无意义搜索。
        // 换轨成功会在 _tryCrossSource 里重新 _play 并接管错误状态。
        final switched = await _tryCrossSource(e, ticket);
        if (switched) return;
        if (_tryFirstPlayRetry(e, ticket, resumePlaying)) return;
        prefetch.clear();
        _redraw(() {
          error = e;
          preparing = false;
        });
        // 取源/打开失败时立即释放，别让错误卡片继续占着屏幕锁。
        unawaited(screenWakeLock.release());
      }
    } finally {
      final runtime = widget.runtime;
      if (runtime is PlaybackDiagnosticsRuntime) {
        try {
          runtime.recordPlayerStartup(
            PlayerStartupTiming(
              preparation: preparationDuration == Duration.zero
                  ? startupClock.elapsed
                  : preparationDuration,
              open: openClock.elapsed,
              elapsed: startupClock.elapsed,
              failureType:
                  startupError?.runtimeType.toString() ??
                  (!mounted || ticket != generation
                      ? 'RequestCancelled'
                      : null),
            ),
          );
        } catch (_) {
          /* Diagnostics never affect playback. */
        }
      }
    }
  }

  void _syncPrefetch() {
    final preferences = settingsFor(widget.runtime);
    prefetch.sync(
      position: position,
      quality: quality,
      count: tvBuild
          ? preferences.prefetchEpisodes.clamp(0, 1)
          : preferences.prefetchEpisodes,
      enabled:
          !widget.cachedOnly &&
          preferences.prefetchEnabled &&
          (!appBackground ||
              allowBackgroundPreparation(
                tv: tvBuild,
                enabled: preferences.backgroundDownloads,
              )),
    );
  }

  Future<void> _settings() async {
    // Dismiss the transient panel before navigating so Back returns to video.
    episodeWorkspace.currentState?.hide();
    if (sheetOpen) {
      Navigator.of(context).pop();
      await WidgetsBinding.instance.endOfFrame;
      if (!mounted) return;
    }
    final changed = await pushAppPage<bool>(
      context,
      AppScreen.settings,
      (_) => SettingsPage(runtime: widget.runtime),
    );
    if (!mounted) return;
    compactControls.currentState?.show();
    if (changed == true) {
      final latest = settingsFor(widget.runtime);
      autoNext = latest.autoNext;
      _episodeTransition = latest.episodePageTransition;
      prefetch.clear();
      _syncPrefetch();
      _redraw(() {});
    }
  }

  Future<void> _setAutoNext(bool value) async {
    final previous = autoNext;
    _redraw(() => autoNext = value);
    final runtime = widget.runtime;
    if (runtime is ConfigurableRuntime) {
      try {
        await runtime.saveSettings(runtime.settings.copyWith(autoNext: value));
      } catch (_) {
        if (mounted) {
          _redraw(() => autoNext = previous);
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('连播偏好未能保存')));
        }
      }
    }
    if (mounted &&
        autoNext &&
        (tvBuild ? tvPlayback.completed : player.state.completed)) {
      _completed(true);
    }
  }

  @override
  void dispose() {
    macPlaybackRoutes.unsubscribe(this);
    if (theater) _leaveTheaterChrome();
    unawaited(screenWakeLock.dispose());
    autoNextRecovery.dispose();
    unawaited(MacWindow.releasePlayer(this));
    HardwareKeyboard.instance.removeHandler(_macEscape);
    playbackFocus.dispose();
    tvQualityTicket++;
    tvPlayback.removeListener(_tvChanged);
    _saveHistory(force: true);
    returnTimer?.cancel();
    edgeNoticeTimer?.cancel();
    if (fullscreen) unawaited(defaultExitNativeFullscreen());
    generation++;
    // The queues yielded their bandwidth to this page; leaving it hands it back.
    final runtime = widget.runtime;
    if (runtime is DownloadRuntime) runtime.downloads.playbackLeft();
    if (runtime is MergeRuntime) runtime.merges.playbackLeft();
    WidgetsBinding.instance.removeObserver(this);
    // Leaving the page must not stop the television: the cast service outlives
    // this state and the floating window is what brings the controls back.
    castService?.removeListener(_onCastChanged);
    prefetch.dispose();
    _prefetchJobs.dispose();
    panelRevision.dispose();
    episodesScroll.dispose();
    _pageAnimationToken++;
    _pageController.dispose();
    for (final subscription in subscriptions) {
      subscription.cancel();
    }
    final active = job;
    // Cancel preparation now, release a playing file only after player closes.
    if (preparing) active?.cancel();
    platformPlayback.floating.removeListener(_platformChanged);
    platformPlayback.platformPip.removeListener(_platformChanged);
    platformPlayback.nativeFullscreen.removeListener(_nativeFullscreenChanged);
    platformUpdates = platformUpdates
        .catchError((Object _) {})
        .then((_) async {
          await platformPlayback.dispose(player);
        })
        .catchError((Object _) {})
        .whenComplete(() async {
          await tvPlayback.close();
          tvPlayback.dispose();
          await player.dispose();
          active?.release();
        });
    unawaited(platformUpdates);
    super.dispose();
  }

  Future<void> _openEpisodes() async {
    if (sheetOpen) return;
    _redraw(() => sheetOpen = true);
    try {
      await showModalBottomSheet<void>(
        context: context,
        isScrollControlled: true,
        useSafeArea: true,
        showDragHandle: true,
        builder: (context) => SizedBox(
          height: MediaQuery.sizeOf(context).height * 0.65,
          child: ValueListenableBuilder<int>(
            valueListenable: panelRevision,
            builder: (_, _, _) => Column(
              children: [
                Row(
                  children: [
                    const SizedBox(width: 20),
                    const Expanded(child: Text('选集')),
                    IconButton(
                      key: const ValueKey('episode-settings'),
                      tooltip: '播放设置',
                      onPressed: _settings,
                      icon: const Icon(Icons.settings_outlined, size: 20),
                    ),
                    IconButton(
                      tooltip: '关闭选集',
                      onPressed: () => Navigator.pop(context),
                      icon: const Icon(Icons.close),
                    ),
                  ],
                ),
                Expanded(child: _episodePanel()),
              ],
            ),
          ),
        ),
      );
    } finally {
      if (mounted) _redraw(() => sheetOpen = false);
    }
  }

  void _selectEpisode(int index) {
    autoNextRecovery.cancel();
    // 选集/按钮/连播等所有直接切集入口都无动画对齐 PageView，
    // 保证 position 与页面始终一致，也不与手势动画抢同一个 ScrollPosition。
    _syncPageTo(index);
    _play(index);
    episodeWorkspace.currentState?.selected();
    compactControls.currentState?.hide();
    if (sheetOpen) Navigator.pop(context);
  }

  void _step(int offset) {
    autoNextRecovery.cancel();
    final target = position + offset;
    if (target >= 0 && target < detail.episodes.length) {
      _play(target);
      return;
    }
    _fleetingNotice(offset > 0 ? '已经是最后一集' : '已经是第一集');
  }

  /// PageView 与 [position] 的单向同步：只做无动画 jump，打断在途翻页。
  void _syncPageTo(int index) {
    final count = detail.episodes.length;
    final target = count == 0 ? 0 : index.clamp(0, count - 1).toInt();
    _pageAnimationToken++;
    _pageAnimating = false;
    if (!_pageController.hasClients) {
      // 首帧之前/无 PageView 的分支（TV、PiP）：把初始页留在控制器上，
      // 待 PageView 挂载后直接落在正确剧集，不回退第 0 集。
      if (_pageController.initialPage != target) {
        _pageController.dispose();
        _pageController = PageController(
          initialPage: target,
          viewportFraction: 1,
        );
      }
      return;
    }
    if ((_pageController.page?.round() ?? target) != target) {
      _pageController.jumpToPage(target);
    }
  }

  /// EpisodeSwipeArea 的 onStep：阈值手势只驱动 PageView 动画。
  Future<void> _stepByPage(int offset) async {
    if (_pageAnimating) return;
    autoNextRecovery.cancel();
    final target = position + offset;
    if (target < 0 || target >= detail.episodes.length) {
      _fleetingNotice(offset > 0 ? '已经是最后一集' : '已经是第一集');
      return;
    }
    // PiP/TV 分支没有 PageView，沿用原来的直接切集，不创建页面。
    if (!_pageController.hasClients) {
      _step(offset);
      return;
    }
    _pageAnimating = true;
    final token = ++_pageAnimationToken;
    try {
      await _pageController.animateToPage(
        target,
        duration: _pageStepDuration,
        curve: Curves.easeOutCubic,
      );
    } catch (_) {
      if (token == _pageAnimationToken) _pageAnimating = false;
      return;
    }
    if (token != _pageAnimationToken || !mounted) return;
    _pageAnimating = false;
    // 落定后才切播放源；动画中途页面路过别的集不算切集，一次手势只 _play 一次。
    _commitPage(target);
  }

  /// 跟手翻页落定后的一次提交：只有真正换了集才切播放源。
  void _commitPage(int index) {
    if (index == position) return;
    _selectEpisode(index);
  }

  /// 跟手翻页拉到首/末页之外：与阈值手势给同一条提示。
  void _onFollowBlocked(int direction) {
    _fleetingNotice(direction > 0 ? '已经是最后一集' : '已经是第一集');
  }

  /// `playbackNotice` otherwise survives until the next episode loads, which a
  /// boundary message should not.
  void _fleetingNotice(String text) {
    edgeNoticeTimer?.cancel();
    _redraw(() => playbackNotice = text);
    compactControls.currentState?.show();
    edgeNoticeTimer = Timer(const Duration(milliseconds: 2600), () {
      if (mounted && playbackNotice == text) {
        _redraw(() => playbackNotice = null);
      }
    });
  }

  void _seek(int seconds) {
    final requested = player.state.position + Duration(seconds: seconds);
    final clamped = requested < Duration.zero
        ? Duration.zero
        : requested > player.state.duration
        ? player.state.duration
        : requested;
    player.seek(clamped);
  }

  /// 数字键 n 跳到 n×10% 的位置（0→0% … 9→90%）。视频尚未就绪时 duration 为零，
  /// 此时按键不做跳转，只给一条会自行消失的提示。
  void _seekPercent(int digit) {
    final duration = player.state.duration;
    if (duration <= Duration.zero) {
      _fleetingNotice('视频尚未就绪，无法跳进度');
      return;
    }
    final target = Duration(
      milliseconds: (duration.inMilliseconds * digit / 10).round(),
    );
    player.seek(target > duration ? duration : target);
    compactControls.currentState?.show();
  }

  /// 退出剧院模式时恢复原生标题栏和窗口比例锁；重复调用是安全的。
  void _leaveTheaterChrome() {
    if (!desktopHost) return;
    unawaited(DesktopWindow.setTitleBarHidden(false));
    unawaited(DesktopWindow.resetVideoAspect());
  }

  void _applyTheaterAspect() {
    if (!theater || !desktopHost) return;
    final width = _videoWidth, height = _videoHeight;
    if (width == null || height == null || width <= 0 || height <= 0) return;
    unawaited(DesktopWindow.fitVideoAspect(width / height));
  }

  /// T 键切换剧院模式。进入前若已在全屏则先退出，保证两者互斥。
  void _toggleTheater() {
    if (theater) {
      _redraw(() => theater = false);
      _leaveTheaterChrome();
    } else {
      if (fullscreen) unawaited(_setFullscreen(false));
      _redraw(() => theater = true);
      if (desktopHost) unawaited(DesktopWindow.setTitleBarHidden(true));
      _applyTheaterAspect();
    }
    compactControls.currentState?.show();
  }

  /// A ±10s move from anywhere: the bar's buttons, a double tap on the picture,
  /// or J/L. The picture answers with the half that moved.
  void _nudge(int seconds) {
    _seek(seconds);
    centerOverlay.currentState?.flashSeek(seconds);
    compactControls.currentState?.show();
  }

  /// Hold to accelerate. Released, the clip goes back to whatever the speed
  /// menu says it should be — the boost is never a saved preference.
  void _speedBoost(bool on) {
    if (on) {
      if (_speedBoosted || player.state.rate >= 1.99) return;
      boostFrom = player.state.rate;
      _speedBoosted = true;
      unawaited(player.setRate(2.0));
    } else {
      // Gesture end/cancel can repeat. Only a boost started by this gesture owns
      // the restore; a 2x preference must never fall back to an old rate.
      if (!_speedBoosted) return;
      _speedBoosted = false;
      final restore = boostFrom;
      boostFrom = 1.0;
      unawaited(player.setRate(restore));
    }
    _fleetingNotice(on ? '2 倍速快进中，松手恢复' : '已恢复正常速度');
  }

  void _nudgeVolume(int step) {
    final next = (player.state.volume + step).clamp(0.0, 100.0);
    player.setVolume(next);
    compactControls.currentState?.show();
  }

  void _toggleMute() {
    final at = player.state.volume;
    if (at > 0) {
      muteFrom = at;
      player.setVolume(0);
    } else {
      player.setVolume(muteFrom <= 0 ? 100 : muteFrom);
    }
    compactControls.currentState?.show();
  }

  bool get castActive => castService?.active ?? false;

  /// 桌面/TV 的阈值手势与提示沿用原语义，准备中仍不算一次可提交的切集。
  bool _swipeBlocked() => preparing || _followSwipeBlocked();

  /// 移动端跟手翻页只看真阻塞态，加载中也能先把 PageView 翻过去。
  bool _followSwipeBlocked() => isEpisodeFollowSwipeBlocked(
    preparing: preparing,
    hasError: error != null,
    sheetOpen: sheetOpen,
    menuOpen: menuOpen,
    recommendationOpen: recommendationOpen,
    castActive: castActive,
    floating: platformPlayback.floating.value,
    pip: platformPlayback.platformPip.value,
  );

  void _swipeDropped(int offset) {
    // Dropping a flick silently would read as a broken gesture.
    if (castActive) {
      _fleetingNotice('投屏中请在投屏页或悬浮窗切换剧集');
      return;
    }
    if (preparing && desktopHost) {
      _fleetingNotice('正在准备播放，稍后再切换');
    }
  }

  String? _swipeHint() {
    if (episodeHintDismissed ||
        preparing ||
        error != null ||
        detail.episodes.length < 2 ||
        castActive ||
        platformPlayback.floating.value ||
        platformPlayback.platformPip.value) {
      return null;
    }
    return platformPlayback.mobile
        ? '上滑下一集 · 下滑上一集'
        : '↑ / ↓ 或 Page Up / Page Down 切换上下集';
  }

  void _episodeHintSeen() {
    if (episodeHintDismissed) return;
    // Remembered in memory first: a failed write only costs one more hint,
    // while an error dialog in the middle of playback costs the viewing.
    episodeHintDismissed = true;
    final runtime = widget.runtime;
    if (runtime is! ConfigurableRuntime) return;
    unawaited(
      runtime
          .saveSettings(
            settingsFor(runtime).copyWith(episodeSwipeHintShown: true),
          )
          .catchError((Object _) {}),
    );
  }

  Widget _touchVideo() {
    // 移动端把竖向滑动交给 PageView 自己跟手翻页：手指按住时页面随位移移动，
    // 松手按速度/距离吸附到上/下一集，翻页过程可见。准备中不是阻塞态——集列表
    // 已知，页面先翻、播放源随后切；面板/投屏/悬浮等真阻塞才锁死滚动。
    final followSwipe = platformPlayback.mobile && !_followSwipeBlocked();
    final pages = EpisodeFollowPager(
      pageViewKey: const ValueKey('player-episode-page-view'),
      controller: _pageController,
      itemCount: detail.episodes.length,
      itemBuilder: (_, index) => _episodePageOverlay(index),
      transition: _episodeTransition,
      // 移动端跟手翻页；其它端交给 EpisodeSwipeArea 的阈值手势。
      enabled: followSwipe,
      onSettled: _commitPage,
      onBlocked: _onFollowBlocked,
    );
    return EpisodeSwipeArea(
      blocked: _swipeBlocked,
      // 桌面鼠标主键拖拽也能切集；影院模式画面拖动留给窗口拖动。
      allowMouse: desktopHost && !theater,
      // 桌面/TV 仍由阈值手势驱动，移动端已交给 PageView，不再抢竞技场。
      drivesGesture: !followSwipe,
      onStep: _stepByPage,
      onBlocked: _swipeDropped,
      hintText: _swipeHint(),
      onHintSeen: _episodeHintSeen,
      child: ColoredBox(
        color: Colors.black,
        child: Stack(
          children: [
            Positioned.fill(child: _videoSurface()),
            Positioned.fill(
              // 跟手翻页的拖拽归 EpisodeFollowPager 自己；它关掉时（阻塞态、
              // 桌面、TV）手势仍归 EpisodeSwipeArea 的阈值判定。
              child: pages,
            ),
          ],
        ),
      ),
    );
  }

  /// 唯一的 Video 实例，永不随翻页重建；PiP 分支也复用它。
  Widget _videoSurface() => Video(
    controller: controller,
    // This page owns the background/PiP policy.
    pauseUponEnteringBackgroundMode: false,
    controls: NoVideoControls,
    // 按真实视频比例与屏幕宽高/方向自适应：接近才铺满，差别大就整帧显示。
    fit: adaptiveVideoFit(
      context,
      videoWidth: _videoWidth,
      videoHeight: _videoHeight,
    ),
  );

  /// PiP/系统悬浮窗的简化页：没有 PageView，只摆当前集的遮罩。
  Widget _video() => ColoredBox(
    color: Colors.black,
    child: Stack(
      children: [
        Positioned.fill(child: _videoSurface()),
        _episodePageOverlay(position),
      ],
    ),
  );

  /// 跟手翻页时露出的相邻集页面：让「上/下一集」在拖动过程中可见，而不是
  /// 一块空白。桌面与 TV 的 PageView 不滚动，这些页面永远不会出现，故只为
  /// 移动端构建，避免白付一份海报解码。
  Widget _episodePreview(int index) {
    if (!platformPlayback.mobile) return const SizedBox.expand();
    if (index < 0 || index >= detail.episodes.length) {
      return const SizedBox.expand();
    }
    return ColoredBox(
      color: Colors.black,
      child: Stack(
        fit: StackFit.expand,
        children: [
          // 同一部剧的各集共用一张海报，翻页时画面连续而不是跳到陌生图。
          DramaCover(drama: detail.drama),
          const DecoratedBox(
            decoration: BoxDecoration(
              gradient: LinearGradient(
                begin: Alignment.topCenter,
                end: Alignment.bottomCenter,
                colors: [
                  Color(0xd9000000),
                  Color(0x88000000),
                  Color(0xd9000000),
                ],
              ),
            ),
          ),
          Center(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  '第 ${index + 1} 集',
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 26,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(height: 8),
                Text(
                  detail.drama.title,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: Colors.white70, fontSize: 14),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  /// 当前集承载准备/失败遮罩，Video 始终留在最底层不被翻页重建。
  Widget _episodePageOverlay(int index) {
    if (index != position) return _episodePreview(index);
    return Stack(
      children: [
        if (preparing)
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black.withValues(alpha: 0.85),
              child: Center(
                child: SizedBox(
                  width: 240,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.local_movies_outlined,
                        color: Colors.white70,
                        size: 38,
                      ),
                      const SizedBox(height: 24),
                      LinearProgressIndicator(
                        value: progress?.fraction,
                        color: const Color(0xffef8a70),
                        backgroundColor: Colors.white12,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        progress?.label ?? '正在准备',
                        style: const TextStyle(color: Colors.white70),
                      ),
                      if (progress?.fraction != null)
                        Padding(
                          padding: const EdgeInsets.only(top: 8),
                          child: Text(
                            '${(progress!.fraction! * 100).clamp(0, 100).toStringAsFixed(0)}%',
                            style: const TextStyle(color: Colors.white54),
                          ),
                        ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        if (error != null)
          Positioned.fill(
            child: ColoredBox(
              color: Colors.black.withValues(alpha: 0.9),
              child: Center(
                child: SingleChildScrollView(
                  padding: const EdgeInsets.all(24),
                  child: Builder(
                    builder: (context) {
                      final failure = PlaybackFailure.classify(error!);
                      // 限免外的集失败时，三层来源都回空是上游策略而非
                      // 偶发抖动：别让用户以为重试就能解决。
                      final sourceFailure =
                          failure.kind == PlaybackFailureKind.noSource ||
                          failure.kind == PlaybackFailureKind.sourceRejected;
                      final hint =
                          _crossTriedSources.length > 1 && sourceFailure
                          ? '已在 ${_crossTriedSources.length} 个片源尝试，均未提供这一集；可在 设置 → 片源 中开启更多来源。'
                          : detail.episodes[position].beyondFree &&
                                sourceFailure
                          ? '这一集在官网限免范围之外；上游当前没有返回取址数据，重试未必有效。'
                          : failure.hint;
                      return Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          const Icon(
                            Icons.error_outline,
                            color: Colors.white70,
                            size: 36,
                          ),
                          const SizedBox(height: 14),
                          const Text(
                            '暂时无法播放',
                            style: TextStyle(color: Colors.white, fontSize: 20),
                          ),
                          const SizedBox(height: 10),
                          // 一句原因在前：三层来源的原始清单只在「详情」里，
                          // 第一眼摆出来只是一串主机名和业务码。
                          Text(
                            failure.headline,
                            textAlign: TextAlign.center,
                            style: const TextStyle(color: Colors.white70),
                          ),
                          const SizedBox(height: 6),
                          Text(
                            hint,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white38,
                              fontSize: 12,
                            ),
                          ),
                          if (failure.detail.trim().isNotEmpty) ...[
                            const SizedBox(height: 4),
                            TextButton(
                              onPressed: () => _redraw(
                                () => errorDetailOpen = !errorDetailOpen,
                              ),
                              child: Text(errorDetailOpen ? '收起详情' : '详情'),
                            ),
                            if (errorDetailOpen)
                              ConstrainedBox(
                                constraints: const BoxConstraints(
                                  maxWidth: 520,
                                ),
                                child: SelectableText(
                                  failure.detail,
                                  textAlign: TextAlign.center,
                                  style: const TextStyle(
                                    color: Colors.white38,
                                    fontSize: 12,
                                    height: 1.5,
                                  ),
                                ),
                              ),
                          ],
                          const SizedBox(height: 20),
                          Wrap(
                            spacing: 12,
                            alignment: WrapAlignment.center,
                            children: [
                              if (failure.retryable)
                                FilledButton(
                                  onPressed: () => _play(position),
                                  child: const Text('重新准备'),
                                ),
                              if (position + 1 < detail.episodes.length)
                                TextButton(
                                  onPressed: () => _step(1),
                                  child: const Text('换下一集'),
                                ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  /// The wide surfaces put 清晰度 in the control bar; the tall ones have no room
  /// for it there, so the episode panel keeps its dropdown. One entry per state,
  /// never two.
  bool get _qualityInBar =>
      !widget.cachedOnly &&
      (surface == ControlSurface.desktopWide ||
          surface == ControlSurface.mobileLandscape);

  /// The 选集 list, aimed at the episode playing. Both shapes of the panel hand
  /// this in rather than [_episodes] itself: the list opens at wherever it was
  /// last left, and a viewer deep in a long drama did not open it to look at
  /// 第 1 集.
  Widget _episodePanel() => EpisodeReveal(
    index: position,
    count: detail.episodes.length,
    scroll: episodesScroll,
    grid: episodeGrid,
    child: _episodes(),
  );

  Widget _episodes() => CustomScrollView(
    key: const PageStorageKey('episode-options'),
    controller: episodesScroll,
    slivers: [
      SliverToBoxAdapter(
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Align(
              alignment: Alignment.centerRight,
              child: FavoriteButton(
                runtime: widget.runtime,
                drama: detail.drama,
              ),
            ),
            if (prefetch.total > 0)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(
                  '已提前缓存 ${prefetch.ready} / ${prefetch.total} 集${prefetch.preparing > 0 ? ' · 正在准备' : ''}',
                  style: TextStyle(
                    fontSize: 12,
                    color: playbackTheme.colorScheme.onSurfaceVariant,
                  ),
                ),
              ),
            if (playbackNotice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(playbackNotice!),
              ),
            if (audioNotice != null)
              Padding(
                padding: const EdgeInsets.fromLTRB(20, 12, 20, 0),
                child: Text(
                  audioNotice!,
                  style: const TextStyle(
                    color: Color(0xff9a6418),
                    fontSize: 12,
                  ),
                ),
              ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 8),
              child: Text(
                '第 ${detail.episodes[position].index} 集',
                style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20),
              child: Wrap(
                alignment: WrapAlignment.spaceBetween,
                crossAxisAlignment: WrapCrossAlignment.center,
                spacing: 8,
                runSpacing: 4,
                children: [
                  if (!_qualityInBar)
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Text('清晰度'),
                        const SizedBox(width: 12),
                        DropdownButton<String>(
                          value: quality,
                          underline: const SizedBox(),
                          items: widget.cachedOnly
                              ? [
                                  DropdownMenuItem(
                                    value: quality,
                                    child: Text(
                                      quality == 'best' || quality == 'auto'
                                          ? '自动'
                                          : quality,
                                    ),
                                  ),
                                ]
                              : const [
                                  DropdownMenuItem(
                                    value: 'best',
                                    child: Text('自动'),
                                  ),
                                  DropdownMenuItem(
                                    value: '720p',
                                    child: Text('720p'),
                                  ),
                                  DropdownMenuItem(
                                    value: '1080p',
                                    child: Text('1080p'),
                                  ),
                                ],
                          onChanged: widget.cachedOnly
                              ? null
                              : (value) => _changeSourceQuality(value!),
                        ),
                      ],
                    ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Text('连播'),
                      Switch(
                        key: const ValueKey('episode-auto-next'),
                        value: autoNext,
                        onChanged: _setAutoNext,
                      ),
                    ],
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 8, 20, 16),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton(
                      onPressed: position > 0
                          ? () => _play(position - 1)
                          : null,
                      child: const Text('上一集'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton(
                      onPressed: position + 1 < detail.episodes.length
                          ? () => _play(position + 1)
                          : null,
                      child: const Text('下一集'),
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      SliverPadding(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        sliver: SliverGrid(
          key: episodeGrid,
          gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
            maxCrossAxisExtent: 80,
            mainAxisSpacing: 10,
            crossAxisSpacing: 10,
            childAspectRatio: 1.25,
          ),
          delegate: SliverChildBuilderDelegate((context, index) {
            // 标记收敛：有备选来源时不展示限免/锁定标注（点击失败由跨源
            // 解析兜底），只剩红果时如实标注。
            final hasAlternative = settingsFor(widget.runtime)
                .sources
                .hasAlternativeSources;
            final episode = detail.episodes[index];
            final restricted =
                !hasAlternative && (episode.beyondFree || episode.locked);
            final badge = restricted ? (episode.locked ? '不可播' : '限免外') : null;
            return Tooltip(
              message: badge == null ? '' : '这一集在当前唯一来源不可播；启用更多片源后可自动切换。',
              child: FilledButton.tonal(
                style: FilledButton.styleFrom(
                  padding: EdgeInsets.zero,
                  backgroundColor: index == position
                      ? playbackTheme.colorScheme.primary
                      : playbackTheme.colorScheme.surfaceContainerHighest,
                  foregroundColor: index == position
                      ? playbackTheme.colorScheme.onPrimary
                      : playbackTheme.colorScheme.onSurface,
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
                onPressed: () => _selectEpisode(index),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Text('${detail.episodes[index].index}'),
                    if (badge != null)
                      Text(
                        badge,
                        style: TextStyle(
                          fontSize: 9,
                          color: playbackTheme.colorScheme.error,
                        ),
                      )
                    else if (widget.cachedOnly ||
                        prefetch.phaseFor(
                              detail.episodes[index].vid,
                              quality,
                            ) ==
                            PrefetchPhase.ready)
                      const Text('已缓存', style: TextStyle(fontSize: 9)),
                  ],
                ),
              ),
            );
          }, childCount: detail.episodes.length),
        ),
      ),
    ],
  );
  Future<void> _recommendCapability() async {
    if (tvBuild) return;
    final runtime = widget.runtime;
    if (!mounted ||
        !platformPlayback.mobile ||
        appBackground ||
        preparing ||
        error != null ||
        sheetOpen ||
        recommendationOpen ||
        runtime is! ConfigurableRuntime ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final policy = widget.returnRecommendations ?? recommendations;
    final candidate = policy.next(runtime.settings);
    if (candidate == null) return;
    if (candidate == PlaybackCapability.floatingPlayback &&
        !await platformPlayback.supportsFloating()) {
      return;
    }
    if (!mounted ||
        appBackground ||
        ModalRoute.of(context)?.isCurrent != true) {
      return;
    }
    final ticket = ++_recommendationTicket;
    _redraw(() => recommendationOpen = true);
    try {
      await runtime.saveSettings(policy.markAsked(runtime.settings, candidate));
      if (!mounted ||
          !recommendationOpen ||
          ticket != _recommendationTicket ||
          appBackground ||
          ModalRoute.of(context)?.isCurrent != true) {
        return;
      }
      final enable = await confirmPlaybackCapability(
        context,
        candidate,
        true,
        recommendation: true,
      );
      if (enable &&
          mounted &&
          recommendationOpen &&
          ticket == _recommendationTicket &&
          !appBackground &&
          ModalRoute.of(context)?.isCurrent == true) {
        await runtime.saveSettings(candidate.apply(runtime.settings, true));
      }
    } catch (_) {
      if (mounted && recommendationOpen && ticket == _recommendationTicket) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('设置未能保存，请在设置页重试。')));
      }
    } finally {
      if (mounted && ticket == _recommendationTicket) {
        _redraw(() => recommendationOpen = false);
      }
    }
  }

  Future<void> _setFullscreen(bool value) async {
    if (value == fullscreen) return;
    if (value && platformPlayback.floating.value) {
      await platformPlayback.exit(player);
    }
    if (macHost) {
      _redraw(() {
        fullscreen = value;
        // 剧院与全屏互斥：进入全屏即退出剧院。
        if (value) theater = false;
      });
      if (value) _leaveTheaterChrome();
      try {
        await platformPlayback.setDesktopFullscreen(value);
      } on TimeoutException {
        if (mounted) {
          _redraw(
            () => fullscreen = platformPlayback.nativeFullscreen.value ?? false,
          );
          ScaffoldMessenger.of(context)
              .showSnackBar(const SnackBar(content: Text('全屏切换尚未完成，请稍后重试')));
        }
      }
      compactControls.currentState?.show();
      return;
    }
    if (platformPlayback.mobile) {
      await SystemChrome.setEnabledSystemUIMode(
        value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
      );
    } else {
      if (value) {
        await defaultEnterNativeFullscreen();
      } else {
        await defaultExitNativeFullscreen();
      }
    }
    if (mounted) {
      _redraw(() {
        fullscreen = value;
        if (value) theater = false;
      });
      if (value) _leaveTheaterChrome();
    }
    compactControls.currentState?.show();
  }

  bool _editorHasFocus() {
    final focusContext = FocusManager.instance.primaryFocus?.context;
    if (focusContext == null) return false;
    final editable = focusContext.findAncestorStateOfType<EditableTextState>();
    return editable != null && editable.widget.readOnly != true;
  }

  bool _buttonLikeHasFocus() {
    final focusedContext = FocusManager.instance.primaryFocus?.context;
    if (focusedContext == null) return false;
    var buttonFocused = false;
    bool check(Element element) {
      final widget = element.widget;
      final isButton =
          widget is ButtonStyleButton ||
          (widget is Semantics &&
              (widget.properties.button == true ||
                  widget.properties.onTap != null));
      buttonFocused = buttonFocused || isButton;
      return true;
    }

    check(focusedContext as Element);
    focusedContext.visitAncestorElements(check);
    return buttonFocused;
  }

  void _back() {
    if (sheetOpen) {
      Navigator.of(context).pop();
    } else if (menuOpen) {
      Navigator.of(context).pop();
    } else if (recommendationOpen) {
      _recommendationTicket++;
      _redraw(() => recommendationOpen = false);
    } else if (theater) {
      // Esc 在剧院模式下先退剧院，而不是退出播放器。
      _redraw(() => theater = false);
      _leaveTheaterChrome();
      compactControls.currentState?.show();
    } else if (episodeWorkspace.currentState?.visible == true) {
      episodeWorkspace.currentState?.hide();
    } else if (fullscreen) {
      _setFullscreen(false);
    } else {
      compactControls.currentState?.show();
    }
  }

  bool routeExitPending = false;
  Future<void> _exitPage() async {
    if (!mounted || routeExitPending) return;
    autoNextRecovery.cancel();
    final route = ModalRoute.of(context);
    if (route?.isCurrent == false) return;
    routeExitPending = true;
    try {
      episodeWorkspace.currentState?.hide();
      if (fullscreen) await _setFullscreen(false);
      if (macHost) await platformPlayback.fullscreenUpdates;
      if (platformPlayback.floating.value) await platformPlayback.exit(player);
      if (!mounted) return;
      await WidgetsBinding.instance.endOfFrame;
      if (mounted && route?.isCurrent != false) {
        await Navigator.of(context).maybePop();
      }
    } finally {
      if (mounted && route?.isCurrent != false) routeExitPending = false;
    }
  }

  Widget _title() => DecoratedBox(
    decoration: const BoxDecoration(
      gradient: LinearGradient(
        begin: Alignment.topCenter,
        end: Alignment.bottomCenter,
        colors: [Color(0x80000000), Color(0x00000000)],
      ),
    ),
    child: SafeArea(
      bottom: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 0, 16, 8),
        child: Row(
          children: [
            BackButton(
              key: const ValueKey('player-exit'),
              color: Colors.white,
              onPressed: _exitPage,
            ),
            Expanded(
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onPanStart: macHost ? (_) => MacWindow.invoke('drag') : null,
                child: Semantics(
                  header: true,
                  child: Text(
                    macHost ? '返回' : detail.drama.title,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                    style: const TextStyle(
                      color: Colors.white70,
                      fontSize: 14,
                      fontWeight: FontWeight.w400,
                    ),
                  ),
                ),
              ),
            ),
            if (macHost) ...[
              IconButton(
                key: const ValueKey('toggle-window-topmost'),
                tooltip: windowPinned ? '取消窗口置顶' : '窗口置顶',
                isSelected: windowPinned,
                onPressed: pinUpdating || platformPlayback.platformPip.value
                    ? null
                    : _toggleWindowPin,
                icon: const Icon(
                  Icons.push_pin_outlined,
                  color: Colors.white70,
                ),
                selectedIcon: const Icon(Icons.push_pin, color: Colors.amber),
              ),
            ],
            if (desktopHost) ...[
              IconButton(
                key: const ValueKey('minimize-player-window'),
                tooltip: '最小化窗口',
                onPressed: DesktopWindow.minimize,
                icon: const Icon(Icons.minimize, color: Colors.white70),
              ),
              IconButton(
                key: const ValueKey('toggle-player-window-maximize'),
                tooltip: '最大化 / 还原窗口',
                onPressed: DesktopWindow.toggleMaximize,
                icon: const Icon(
                  Icons.crop_landscape_outlined,
                  color: Colors.white70,
                ),
              ),
              IconButton(
                key: const ValueKey('hide-player-window'),
                tooltip: '隐藏窗口（继续播放）',
                onPressed: DesktopWindow.hide,
                icon: const Icon(Icons.close, color: Colors.white70),
              ),
            ],
          ],
        ),
      ),
    ),
  );

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, viewport) {
      if (TvEnvironment.of(context)) {
        return Scaffold(
          backgroundColor: Colors.black,
          body: TvPlayerSurface(
            video: TvVideoView(controller: tvPlayback),
            title:
                '${detail.drama.title} · 第 ${detail.episodes[position].index} 集',
            playing: playing,
            busy: preparing,
            // TV 卡片沿用主播放页的分类文案：原始异常（含三层来源清单）
            // 不该直接摆给遥控器用户，那只是一串主机名和业务码。
            error: error == null
                ? null
                : PlaybackFailure.classify(error!).headline,
            position: tvPosition,
            duration: tvDuration,
            toggle: () {
              tvPlayback.toggle();
            },
            seek: _seekTv,
            previous: () => _step(-1),
            next: () => _step(1),
            exit: () => _exitPage(),
            retry: () => _play(position),
            episodeLabels: [for (final e in detail.episodes) '第 ${e.index} 集'],
            episode: position,
            selectEpisode: (i) => _play(i),
            quality: quality,
            selectQuality: _changeTvQuality,
            qualityOptions: tvQualities,
            qualitiesLoading: tvQualitiesLoading,
            qualitiesError: tvQualitiesError,
            loadQualities: _loadTvQualities,
            notice: playbackNotice,
            videoInfo: tvPlayback.video?.value.isInitialized == true
                ? '${tvPlayback.video!.value.size.width.toInt()}×${tvPlayback.video!.value.size.height.toInt()}'
                : null,
            progress: progress?.label,
          ),
        );
      }
      final size = Size(viewport.maxWidth, viewport.maxHeight);
      final floating = platformPlayback.floating.value;
      final compact =
          (size.width < 720 && size.height >= size.width) || floating;
      if (platformPlayback.platformPip.value ||
          (platformPlayback.restoringPip && size.width < 280)) {
        if (macHost) {
          return Scaffold(
            backgroundColor: Colors.black,
            body: Stack(
              children: [
                Center(
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      const Icon(
                        Icons.picture_in_picture_alt,
                        color: Colors.white54,
                        size: 48,
                      ),
                      const SizedBox(height: 16),
                      Text(
                        detail.drama.title,
                        style: const TextStyle(color: Colors.white),
                      ),
                      const SizedBox(height: 12),
                      if (preparing)
                        Text(
                          progress?.label ?? '正在准备下一集',
                          style: const TextStyle(color: Colors.white70),
                        ),
                      if (error != null) ...[
                        const Text(
                          '下一集准备失败',
                          style: TextStyle(color: Colors.amber),
                        ),
                        Padding(
                          padding: const EdgeInsets.only(top: 4),
                          child: Text(
                            PlaybackFailure.classify(error!).headline,
                            textAlign: TextAlign.center,
                            style: const TextStyle(
                              color: Colors.white54,
                              fontSize: 12,
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: () => _play(position),
                          child: const Text('重试'),
                        ),
                      ],
                      FilledButton.icon(
                        key: const ValueKey('restore-pip'),
                        onPressed: _floating,
                        icon: const Icon(Icons.open_in_full),
                        label: const Text('返回此窗口播放'),
                      ),
                    ],
                  ),
                ),
                _title(),
              ],
            ),
          );
        }
        return Scaffold(backgroundColor: Colors.black, body: _video());
      }
      void episodes() {
        compactControls.currentState?.show();
        // 剧院模式没有挂侧栏 EpisodeWorkspace，选集按钮改走底部选集面板，
        // 否则 currentState 为 null，点按看起来毫无反应。
        if (useEpisodeSheet(compact: compact, theater: theater)) {
          _openEpisodes();
        } else {
          episodeWorkspace.currentState?.toggle();
        }
      }

      final episodeVisible =
          !compact && (episodeWorkspace.currentState?.visible ?? false);
      final landscape = size.width >= size.height;
      surface = platformPlayback.mobile
          ? (landscape
                ? ControlSurface.mobileLandscape
                : ControlSurface.mobilePortrait)
          : (!compact && size.width >= 720
                ? ControlSurface.desktopWide
                : ControlSurface.desktopNarrow);
      final chrome = CompactControls(
        key: compactControls,
        // 影院模式窗口标题栏已隐藏：按住画面左键拖动即移动整个播放器窗口。
        video: theater && desktopHost
            ? GestureDetector(
                behavior: HitTestBehavior.translucent,
                onPanStart: (_) => unawaited(DesktopWindow.startDrag()),
                child: _touchVideo(),
              )
            : _touchVideo(),
        // 剧院模式隐藏顶栏（返回/窗口按钮），靠 T / Esc 或控制条按钮还原。
        header: theater ? null : _title(),
        playing: playing,
        busy:
            preparing ||
            error != null ||
            sheetOpen ||
            (!macHost && episodeVisible) ||
            menuOpen ||
            recommendationOpen,
        touch: platformPlayback.mobile,
        center: PlayerCenterOverlay(
          key: centerOverlay,
          playing: playing,
          busy: preparing || error != null,
          buffering: streamBuffering,
          touch: platformPlayback.mobile,
          onPlay: () {
            compactControls.currentState?.show();
            player.playOrPause();
          },
        ),
        onTogglePlay: () => player.playOrPause(),
        onSeekBy: _nudge,
        onSpeedBoost: platformPlayback.mobile ? _speedBoost : null,
        controls: PlaybackTransport(
          player: transport,
          title: macHost ? detail.drama.title : null,
          playing: playing,
          fullscreen: fullscreen,
          busy: preparing || error != null,
          surface: surface,
          buffering: streamBuffering,
          episode: detail.episodes[position].index,
          canPrevious: position > 0,
          canNext: position + 1 < detail.episodes.length,
          episodes: episodes,
          previous: () => _step(-1),
          next: () => _step(1),
          fullscreenToggle: () => _setFullscreen(!fullscreen),
          floating: (macHost || settingsFor(widget.runtime).floatingPlayback)
              ? _floating
              : null,
          cast: castService == null || sourceVid == null ? null : _cast,
          floatingActive: floating,
          castActive: castActive,
          castDevice: castService?.target?.friendlyName,
          quality: quality,
          qualities: widget.cachedOnly
              ? const []
              : const ['best', '720p', '1080p'],
          onQuality: _changeSourceQuality,
          onProgressActivity: (value) =>
              compactControls.currentState?.holdOnProgress(value),
          onSeekBy: _nudge,
          onMenuChanged: (value) {
            if (mounted) _redraw(() => menuOpen = value);
          },
          theater: theater,
          theaterToggle: _toggleTheater,
          notice: playbackNotice ?? audioNotice,
        ),
      );
      // 剧院模式不挂侧栏选集，画面直接铺满；控制条仍保留以便点按退出。
      final picture = compact || theater
          ? chrome
          : EpisodeWorkspace(
              key: episodeWorkspace,
              video: chrome,
              episodes: _episodePanel(),
              onSettings: _settings,
              playing: playing,
              hideWhileHovering: macHost,
              onActivity: macHost
                  ? () => compactControls.currentState?.pointerActivity()
                  : null,
              hideAfter: Duration(seconds: macHost ? 3 : 5),
              busy: preparing || error != null,
              manageBack: false,
              onVisibilityChanged: (value) {
                if (mounted) _redraw(() {});
              },
            );
      bool playbackHotkeysBlocked() =>
          sheetOpen ||
          menuOpen ||
          recommendationOpen ||
          episodeVisible ||
          _editorHasFocus() ||
          _buttonLikeHasFocus();

      return CallbackShortcuts(
        bindings: {
          const SingleActivator(LogicalKeyboardKey.space): () {
            if (!playbackHotkeysBlocked()) {
              compactControls.currentState?.show();
              player.playOrPause();
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyK): () {
            if (!playbackHotkeysBlocked()) {
              compactControls.currentState?.show();
              player.playOrPause();
            }
          },
          const SingleActivator(LogicalKeyboardKey.arrowLeft): () {
            if (!playbackHotkeysBlocked()) {
              compactControls.currentState?.show();
              _seek(-5);
            }
          },
          const SingleActivator(LogicalKeyboardKey.arrowRight): () {
            if (!playbackHotkeysBlocked()) {
              compactControls.currentState?.show();
              _seek(5);
            }
          },
          const SingleActivator(LogicalKeyboardKey.keyJ): () {
            if (!playbackHotkeysBlocked()) _nudge(-10);
          },
          const SingleActivator(LogicalKeyboardKey.keyL): () {
            if (!playbackHotkeysBlocked()) _nudge(10);
          },
          const SingleActivator(LogicalKeyboardKey.keyM): () {
            if (!playbackHotkeysBlocked()) _toggleMute();
          },
          // 方向键上/下与 Page Up/Page Down 同语义：切上一集/下一集。短剧里
          // 切集远比调音量高频，因此裸方向键归切集，音量退到 Shift+↑/↓。
          // 带修饰键的条目必须排在裸键之前：ShortcutManager 取第一个命中项。
          const SingleActivator(LogicalKeyboardKey.arrowUp, shift: true): () {
            if (!playbackHotkeysBlocked()) _nudgeVolume(5);
          },
          const SingleActivator(LogicalKeyboardKey.arrowDown, shift: true): () {
            if (!playbackHotkeysBlocked()) _nudgeVolume(-5);
          },
          const SingleActivator(LogicalKeyboardKey.arrowUp): () {
            if (!playbackHotkeysBlocked()) _stepByPage(-1);
          },
          const SingleActivator(LogicalKeyboardKey.arrowDown): () {
            if (!playbackHotkeysBlocked()) _stepByPage(1);
          },
          const SingleActivator(LogicalKeyboardKey.pageDown): () {
            if (!playbackHotkeysBlocked()) _step(1);
          },
          const SingleActivator(LogicalKeyboardKey.pageUp): () {
            if (!playbackHotkeysBlocked()) _step(-1);
          },
          const SingleActivator(LogicalKeyboardKey.keyI): () {
            if (!playbackHotkeysBlocked()) episodes();
          },
          const SingleActivator(LogicalKeyboardKey.keyF): () {
            if (!playbackHotkeysBlocked()) _setFullscreen(!fullscreen);
          },
          const SingleActivator(LogicalKeyboardKey.keyT): () {
            if (!playbackHotkeysBlocked()) _toggleTheater();
          },
          const SingleActivator(LogicalKeyboardKey.digit0): () {
            if (!playbackHotkeysBlocked()) _seekPercent(0);
          },
          const SingleActivator(LogicalKeyboardKey.digit1): () {
            if (!playbackHotkeysBlocked()) _seekPercent(1);
          },
          const SingleActivator(LogicalKeyboardKey.digit2): () {
            if (!playbackHotkeysBlocked()) _seekPercent(2);
          },
          const SingleActivator(LogicalKeyboardKey.digit3): () {
            if (!playbackHotkeysBlocked()) _seekPercent(3);
          },
          const SingleActivator(LogicalKeyboardKey.digit4): () {
            if (!playbackHotkeysBlocked()) _seekPercent(4);
          },
          const SingleActivator(LogicalKeyboardKey.digit5): () {
            if (!playbackHotkeysBlocked()) _seekPercent(5);
          },
          const SingleActivator(LogicalKeyboardKey.digit6): () {
            if (!playbackHotkeysBlocked()) _seekPercent(6);
          },
          const SingleActivator(LogicalKeyboardKey.digit7): () {
            if (!playbackHotkeysBlocked()) _seekPercent(7);
          },
          const SingleActivator(LogicalKeyboardKey.digit8): () {
            if (!playbackHotkeysBlocked()) _seekPercent(8);
          },
          const SingleActivator(LogicalKeyboardKey.digit9): () {
            if (!playbackHotkeysBlocked()) _seekPercent(9);
          },
          // Back belongs to the topmost layer, even while its editor or button
          // owns focus. The macOS native transition handler remains unchanged.
          if (!macHost) const SingleActivator(LogicalKeyboardKey.escape): _back,
          // Backspace is the keyboard equivalent of the mouse back button.
          const SingleActivator(LogicalKeyboardKey.backspace): _back,
        },
        child: Focus(
          focusNode: playbackFocus,
          autofocus: true,
          child: PopScope(
            canPop:
                !fullscreen &&
                !theater &&
                !episodeVisible &&
                !recommendationOpen,
            onPopInvokedWithResult: (didPop, _) {
              if (!didPop) _back();
            },
            // 鼠标侧键（后退键）与 Esc/Backspace 同语义：交给同一套分层
            // 返回裁决，先关面板/剧院，最后才退页面。
            child: Listener(
              onPointerDown: (event) {
                if (isBackMouseButton(event.buttons)) _back();
              },
              child: AnnotatedRegion<SystemUiOverlayStyle>(
                value: SystemUiOverlayStyle.light,
                child: Theme(
                  data: playbackTheme,
                  child: Scaffold(backgroundColor: Colors.black, body: picture),
                ),
              ),
            ),
          ),
        ),
      );
    },
  );
}
