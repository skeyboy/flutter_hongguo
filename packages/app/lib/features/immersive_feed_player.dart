import 'dart:async';

import 'package:flutter/foundation.dart' show ValueListenable;
import 'package:flutter/material.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:media_kit/media_kit.dart';
import 'package:media_kit_video/media_kit_video.dart';

import '../platform/runtime.dart';
import '../playback/video_fit.dart';

const bool _softwareVideo = bool.fromEnvironment('HONGGUO_SOFTWARE_VIDEO');

/// One feed page's playback handle.
///
/// The feed holds at most one live [FeedPlayer] at a time — the current
/// PageView page's — and frees it before handing playback to the next page.
/// Everything media_kit specific lives behind this interface: a real `Player`
/// binds libmpv on construction, so widget tests inject a fake factory instead.
abstract interface class FeedPlayer {
  /// The video surface. Only ever mounted while this player belongs to the
  /// feed's current page.
  Widget get view;

  /// Fatal problems that arrive mid-playback (media_kit error stream).
  /// Failures of preparing/opening itself surface through [open]'s future.
  Stream<Object> get failures;

  /// The underlying "completed" flag: true when the currently open media
  /// reached its natural end; a false value accompanies a new [open] and
  /// must be ignored by callers.
  Stream<bool> get completed;

  /// Position clock of the open media. The feed samples it to persist
  /// per-episode progress into the shared personal library, so inline feed
  /// playback and the full player resume at the same place.
  Stream<Duration> get position;

  /// Last known position/duration, readable even after teardown. Used for a
  /// force-save at detach time, when the stream may already be closing.
  Duration get positionValue;
  Duration get durationValue;

  /// Turns true once the decoder has produced the first frame of the current
  /// [open]. Until then the feed keeps the cover above the surface so a
  /// black/empty first frame never flashes.
  ValueListenable<bool> get ready;

  /// Resolve [vid] through `runtime.prepare` and start playing it. A new
  /// [open] supersedes the previous one on the same instance (in-place episode
  /// switch); a superseded call neither throws nor tears the player down.
  Future<void> open(String vid, {Duration offset, bool play});

  Future<void> pause();
  Future<void> dispose();
}

/// Picks the URL to open for a feed playback job.
///
/// When the runtime offers a progressive lane (encrypted CENC source, the
/// 「边下边播」setting on, non-manual transfer), [EarlyPlayableJob.earlySource]
/// resolves to a loopback origin serving already-decrypted bytes while the
/// rest of the file is still downloading. Opening that URL is what makes the
/// feed start on a growing stream instead of waiting for the whole file.
/// Every other case falls back to the complete, verified local file.
Future<({String source, bool early})> feedPlaybackSource(
  PlaybackJob job,
) async {
  if (job is EarlyPlayableJob) {
    final early = await (job as EarlyPlayableJob).earlySource;
    if (early != null) return (source: early, early: true);
  }
  return (source: await job.source, early: false);
}

typedef FeedPlayerFactory = FeedPlayer Function(AppRuntime runtime);

/// The feed's inline play request: page index (to reject stale requests after
/// a swipe), the real detail, the episode index to play and its resume offset.
typedef FeedPlayRequest = void Function(
  int pageIndex,
  DramaDetail detail,
  int episodeIndex,
  Duration offset,
);

/// Called before the feed hands the picture to another surface (the full
/// PlayerPage): frees the inline player so the two never play at once.
typedef FeedSuspend = Future<void> Function();

/// The production factory. Called by the feed only when a new page needs a
/// player and the previous one has been queued for release.
FeedPlayer createFeedPlayer(AppRuntime runtime) => MediaKitFeedPlayer(runtime);

/// The real [FeedPlayer]: one media_kit `Player` (one libmpv instance) whose
/// source URL is resolved through the runtime's prepare pipeline.
class MediaKitFeedPlayer implements FeedPlayer {
  MediaKitFeedPlayer(this._runtime) {
    _player = Player();
    _controller = VideoController(
      _player,
      configuration: const VideoControllerConfiguration(
        // Same trade as PlayerPage: GitHub-hosted macOS runners expose no
        // accelerated OpenGL pixel format and media_kit_video force-unwraps
        // CGLChoosePixelFormat's result, which aborts the process.
        enableHardwareAcceleration: !_softwareVideo,
        hwdec: _softwareVideo ? 'no' : null,
      ),
    );
    _errorSub = _player.stream.error.listen((value) {
      if (value.isNotEmpty) _failures.add(value);
    });
    // 首帧之后才知道真实宽高；用它按屏幕方向自适应取景，而不是猜 9:16。
    _widthSub = _player.stream.width.listen((value) {
      _dimensions.value = (value, _dimensions.value.$2);
      if ((value ?? 0) > 0 && (_dimensions.value.$2 ?? 0) > 0) {
        _ready.value = true;
      }
    });
    _heightSub = _player.stream.height.listen((value) {
      _dimensions.value = (_dimensions.value.$1, value);
      if ((_dimensions.value.$1 ?? 0) > 0 && (value ?? 0) > 0) {
        _ready.value = true;
      }
    });
    // Position stream is the source of truth for resumable progress. Cache the
    // latest values so a force-save at detach still has a valid clock.
    _positionSub = _player.stream.position.listen((value) {
      _lastPosition = value;
    });
    _durationSub = _player.stream.duration.listen((value) {
      _lastDuration = value;
    });
  }

  final AppRuntime _runtime;
  late final Player _player;
  late final VideoController _controller;
  StreamSubscription<String>? _errorSub;
  StreamSubscription<int?>? _widthSub, _heightSub;
  StreamSubscription<Duration>? _positionSub, _durationSub;
  final _dimensions = ValueNotifier<(int?, int?)>((null, null));
  final _ready = ValueNotifier<bool>(false);
  Duration _lastPosition = Duration.zero;
  Duration _lastDuration = Duration.zero;
  PlaybackJob? _job;
  int _openSeq = 0;
  bool _disposed = false;
  final _failures = StreamController<Object>.broadcast();

  @override
  Widget get view => ValueListenableBuilder(
    valueListenable: _dimensions,
    // 取景按真实视频宽高比与当前屏幕宽高自适应；首帧未到时先整帧显示。
    builder: (context, dimensions, _) => Video(
      controller: _controller,
      controls: NoVideoControls,
      fit: adaptiveVideoFit(
        context,
        videoWidth: dimensions.$1,
        videoHeight: dimensions.$2,
      ),
    ),
  );

  @override
  Stream<Object> get failures => _failures.stream;

  @override
  Stream<bool> get completed => _player.stream.completed;

  @override
  Stream<Duration> get position => _player.stream.position;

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
    final seq = ++_openSeq;
    // Every new episode is a new first frame: hold the cover until the decoder
    // reports dimensions again instead of flashing the previous episode's pane.
    _ready.value = false;
    // 续播从 offset 起播：在首个 position 事件到达前，缓存时钟就应是 offset，
    // 否则 feed 的「起播即落库」会把已保存的进度写成 0。
    _lastPosition = offset;
    _lastDuration = Duration.zero;
    final job = _runtime.prepare(
      vid,
      quality: settingsFor(_runtime).defaultQuality,
    );
    _job?.cancel();
    _job = job;
    try {
      final resolved = await feedPlaybackSource(job);
      if (_disposed || seq != _openSeq) {
        job.release();
        return;
      }
      await _player.open(
        Media(resolved.source, start: offset > Duration.zero ? offset : null),
        play: play,
      );
      if (resolved.early) {
        // The growing origin backs the frames already on screen; the completed
        // file is off the playback path. Still await it so a transfer that dies
        // before its last byte is reported through the failure stream, without
        // tearing down a picture the viewer is already watching.
        unawaited(
          job.source.then(
            (_) {},
            onError: (Object error) {
              if (!_disposed && seq == _openSeq && !_failures.isClosed) {
                _failures.add(error);
              }
            },
          ),
        );
      }
    } catch (error) {
      if (identical(_job, job)) _job = null;
      job.release();
      // Superseded by a newer open or torn down mid-prepare: the newer
      // request owns the outcome, this one is a cancelled no-op.
      if (_disposed || seq != _openSeq) return;
      rethrow;
    }
  }

  @override
  Future<void> pause() async {
    if (_disposed) return;
    try {
      await _player.pause();
    } catch (_) {
      // Pause is best effort; dispose below is the authoritative teardown.
    }
  }

  @override
  Future<void> dispose() async {
    if (_disposed) return;
    _disposed = true;
    await _errorSub?.cancel();
    _errorSub = null;
    await _widthSub?.cancel();
    await _heightSub?.cancel();
    await _positionSub?.cancel();
    await _durationSub?.cancel();
    _widthSub = _heightSub = null;
    _positionSub = _durationSub = null;
    _dimensions.dispose();
    _ready.dispose();
    final job = _job;
    _job = null;
    // Cancel preparation now, return the lease only after the player closed —
    // the same ordering PlayerPage uses.
    job?.cancel();
    try {
      await _player.dispose();
    } catch (_) {}
    job?.release();
    await _failures.close();
  }
}
