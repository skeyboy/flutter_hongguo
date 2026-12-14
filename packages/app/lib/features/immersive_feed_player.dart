import 'dart:async';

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

  /// Resolve [vid] through `runtime.prepare` and start playing it. A new
  /// [open] supersedes the previous one on the same instance (in-place episode
  /// switch); a superseded call neither throws nor tears the player down.
  Future<void> open(String vid, {Duration offset, bool play});

  Future<void> pause();
  Future<void> dispose();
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
  }

  final AppRuntime _runtime;
  late final Player _player;
  late final VideoController _controller;
  StreamSubscription<String>? _errorSub;
  PlaybackJob? _job;
  int _openSeq = 0;
  bool _disposed = false;
  final _failures = StreamController<Object>.broadcast();

  @override
  Widget get view => Builder(
    // 取景策略随视口方向走：竖屏铺满（cover），横屏才等比（contain）。
    // 交给 Builder 是为了拿到本页 MediaQuery，而不是在构造时定死。
    builder: (context) => Video(
      controller: _controller,
      controls: NoVideoControls,
      fit: immersiveVideoFit(context),
    ),
  );

  @override
  Stream<Object> get failures => _failures.stream;

  @override
  Stream<bool> get completed => _player.stream.completed;

  @override
  Future<void> open(
    String vid, {
    Duration offset = Duration.zero,
    bool play = true,
  }) async {
    final seq = ++_openSeq;
    final job = _runtime.prepare(
      vid,
      quality: settingsFor(_runtime).defaultQuality,
    );
    _job?.cancel();
    _job = job;
    try {
      final source = await job.source;
      if (_disposed || seq != _openSeq) {
        job.release();
        return;
      }
      await _player.open(
        Media(source, start: offset > Duration.zero ? offset : null),
        play: play,
      );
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
