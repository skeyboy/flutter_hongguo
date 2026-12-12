import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/platform/runtime.dart';
import 'package:hongguo_app/features/player_page.dart';

/// 回看已就绪的集时不能再次 prepare：预取租约已经把文件下载并校验完，二次
/// 准备会与窗口移出时的释放抢同一个缓存文件，最终落成「这一集没能准备好」。
void main() {
  test('a ready prefetch lease is adopted without another prepare', () async {
    final runtime = _CountingRuntime();
    final jobs = ReusablePlaybackJobs(runtime);
    final lease = jobs.prepare('v1', quality: 'best', background: true);
    await lease.source;
    await Future<void>.delayed(Duration.zero);

    final callsBeforeSwitch = runtime.prepareCalls;
    final reused = jobs.take('v1', 'best');

    expect(reused, isNotNull);
    expect(await reused!.source, await lease.source);
    expect(runtime.prepareCalls, callsBeforeSwitch, reason: '回看不得二次取源');
    expect(runtime.jobs.single.releases, 0);
  });

  test('a retired lease is never handed to the player', () async {
    final runtime = _CountingRuntime();
    final jobs = ReusablePlaybackJobs(runtime);
    final lease = jobs.prepare('v1', background: true);
    await lease.source;
    await Future<void>.delayed(Duration.zero);

    // PrefetchWindow retires an entry when its vid leaves the sliding window.
    lease.cancel();
    lease.release();

    expect(jobs.take('v1', 'best'), isNull);
    expect(runtime.jobs.single.cancels, 1);
  });

  test(
    'adopted lease survives prefetch retirement until playback releases it',
    () async {
      final runtime = _CountingRuntime();
      final jobs = ReusablePlaybackJobs(runtime);
      final lease = jobs.prepare('v1', background: true);
      await lease.source;
      await Future<void>.delayed(Duration.zero);

      final adopted = jobs.take('v1', 'best')!;
      // The prefetch entry leaves the window after the player took ownership.
      lease.cancel();
      lease.release();
      expect(runtime.jobs.single.releases, 0);

      adopted.release();
      expect(runtime.jobs.single.releases, 1);
    },
  );
}

class _CountingRuntime implements AppRuntime {
  final jobs = <_FakeJob>[];
  int get prepareCalls => jobs.length;

  @override
  CatalogRepository get catalog => throw UnimplementedError();

  @override
  PlaybackJob prepare(
    String vid, {
    String quality = 'best',
    void Function(PreparationProgress)? onProgress,
    bool background = false,
  }) {
    final job = _FakeJob(vid);
    jobs.add(job);
    return job;
  }

  @override
  Future<void> evict(String vid, {String quality = 'best'}) => Future.value();

  @override
  Future<int> cacheBytes() => Future.value(0);

  @override
  Future<void> clearCache() => Future.value();

  @override
  Future<void> dispose() => Future.value();
}

class _FakeJob implements PlaybackJob {
  _FakeJob(this.vid);

  final String vid;
  int cancels = 0, releases = 0;

  @override
  Future<String> get source => Future.value('file:///$vid.mp4');

  @override
  void cancel() => cancels++;

  @override
  void release() => releases++;
}
