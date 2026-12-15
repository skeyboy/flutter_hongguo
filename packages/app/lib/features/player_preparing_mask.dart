import 'package:flutter/material.dart';
import 'package:hongguo_api/hongguo_api.dart';

import '../platform/runtime_contract.dart' show PreparationProgress;
import '../playback/player_progress_bar.dart' show formatTransportTime;
import '../widgets/drama_cover.dart';

/// 播放页准备期遮罩。
///
/// 已有未完成续播进度时显示封面 + 「从 XX:XX 继续播放」轻量提示，替代
/// 「正在准备」转圈——源多半已在缓存/预取里，转圈只是闪一下；封面同时把
/// 首帧前的黑底盖住。真正没有进度时才显示下载进度条。
///
/// 抽成独立 widget 是为了能脱离持有原生 media_kit surface 的 PlayerPage 做
/// widget 测试；PlayerPage 自身在测试 VM 里无法实例化。
class PlayerPreparingMask extends StatelessWidget {
  const PlayerPreparingMask({
    super.key,
    required this.drama,
    this.progress,
    this.hasResume = false,
    this.resumeOffset = Duration.zero,
  });

  final Drama drama;
  final PreparationProgress? progress;

  /// 本集是否读到过未完成的续播位。
  final bool hasResume;
  final Duration resumeOffset;

  bool get _useResume => hasResume && resumeOffset > Duration.zero;

  @override
  Widget build(BuildContext context) {
    if (!_useResume) return _progressBackdrop();
    // 有续播位：封面占底，一行轻量提示替代转圈。Video 仍在底层正常解码。
    return Stack(
      key: const ValueKey('player-resume-mask'),
      fit: StackFit.expand,
      children: [
        Positioned.fill(child: DramaCover(drama: drama)),
        const DecoratedBox(decoration: BoxDecoration(color: Color(0x99000000))),
        Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.play_circle_outline,
                color: Colors.white70,
                size: 44,
              ),
              const SizedBox(height: 12),
              Text(
                '从 ${formatTransportTime(resumeOffset)} 继续播放',
                key: const ValueKey('player-resume-hint'),
                style: const TextStyle(color: Colors.white, fontSize: 15),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _progressBackdrop() {
    return ColoredBox(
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
    );
  }
}
