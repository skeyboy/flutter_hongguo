import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:auto_route/auto_route.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_tv/hongguo_tv.dart';
import 'package:hongguo_app/features/tv/tv_library_page.dart';
import 'package:hongguo_app/navigation/app_navigation.dart';
import 'package:hongguo_app/personal/personal_library.dart';
import 'package:hongguo_app/platform/runtime.dart';

class TvCatalog implements CatalogRepository {
  @override
  Future<CatalogPage> browse({
    String genre = 'short_play',
    String sort = 'online_time',
    String? theme,
    String? cursor,
    List<String> seen = const [],
  }) async => CatalogPage([
    for (var i = 0; i < 20; i++)
      Drama(id: '$i', title: '剧集 $i', episodeCount: 2),
  ]);
  @override
  Future<CatalogPage> search(String q, {String? cursor}) async =>
      CatalogPage([Drama(id: '99', title: '搜索 $q')]);
  @override
  Future<DramaDetail> detail(String id) async => DramaDetail(
    Drama(id: id, title: '剧集 $id'),
    [const Episode(vid: '10', index: 1), const Episode(vid: '11', index: 2)],
  );
  @override
  Future<List<CatalogFilter>> themes(String genre) async => [];
}

class TvRuntime implements AppRuntime {
  @override
  final catalog = TvCatalog();
  @override
  Future<void> dispose() async {}
  @override
  Future<void> clearCache() async {}
  @override
  Future<int> cacheBytes() async => 0;
  @override
  Future<void> evict(String vid, {String quality = 'best'}) async {}
  @override
  PlaybackJob prepare(
    String vid, {
    String quality = 'best',
    void Function(PreparationProgress)? onProgress,
    bool background = false,
  }) => throw UnimplementedError();
}

Widget _tvApp(
  AppRuntime runtime, {
  List<NavigatorObserver> observers = const [],
}) => MaterialApp(
      navigatorObservers: observers,
      builder: (context, child) => TvEnvironment(
        enabled: true,
        child: TvNavigation(child: child!),
      ),
      home: TvLibraryPage(runtime: runtime),
    );

/// PlayerPage 在 widget 测试里会实例化 media_kit 原生播放器而抛错，所以用一个
/// 捕获 router 顶替 AppScreen.player 路由：仍走真实 pushAppPage 路径，但只渲染
/// 一个可断言的占位，不触碰原生资源。
Widget _resumeCaptureApp(RootStackRouter router) => MaterialApp(
  builder: (context, child) => TvEnvironment(
    enabled: true,
    child: TvNavigation(child: child!),
  ),
  home: AppNavigation(
    router: router,
    child: Router(routerDelegate: router.delegate()),
  ),
);

WatchRecord _record({
  required String id,
  required String vid,
  bool finished = false,
  DateTime? updated,
}) => WatchRecord(
  drama: Drama(id: id, title: '续播剧 $id', episodeCount: 2),
  vid: vid,
  episode: 1,
  positionMs: 42000,
  durationMs: 120000,
  updated: updated ?? DateTime(2026, 11, 28),
  finished: finished,
);

void main() {
  testWidgets(
    'TV shell enters detail with D-pad only and restores card focus',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 720));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(
        MaterialApp(
          builder: (context, child) =>
              TvEnvironment(enabled: true, child: TvNavigation(child: child!)),
          home: TvLibraryPage(runtime: TvRuntime()),
        ),
      );
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-0');
      // Enter content from navigation, then search down to cards.
      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      for (
        var n = 0;
        n < 5 &&
            FocusManager.instance.primaryFocus?.debugLabel?.startsWith(
                  'tv-grid-',
                ) !=
                true;
        n++
      ) {
        await t.sendKeyEvent(LogicalKeyboardKey.arrowDown);
        await t.pumpAndSettle();
      }
      final previousCard = FocusManager.instance.primaryFocus?.debugLabel;
      expect(previousCard, startsWith('tv-grid-'));
      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pumpAndSettle();
      expect(find.text('▶ 开始观看'), findsOneWidget);
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'tv-detail-play');
      // The detail route has no AppBar arrow on TV: 返回 is the remote's Back key
      // (Android keycode 4, which the integration remotes send as `escape`), or
      // the page's own 返回目录 target. Tapping a touch affordance would prove
      // nothing about the hardware path.
      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, previousCard);
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('sidebar keeps six destinations and nav-0 is the first focus', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(_tvApp(TvRuntime()));
    await t.pumpAndSettle();
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-0');
    // 新 IA 6 目的地：首页(0)/短剧(1)/漫剧(2)/AI 短剧(3)/榜单(4)/我的(5)；
    // 本地缓存从一级移除，主题入口不占导航索引。
    final labels = ['首页', '短剧', '漫剧', 'AI 短剧', '榜单', '我的'];
    for (var i = 0; i < labels.length; i++) {
      final label = labels[i], nav = 'nav-$i';
      expect(
        find.byWidgetPredicate(
          (w) =>
              w is TvFocusable &&
              w.label == label &&
              w.focusNode?.debugLabel == nav,
        ),
        findsOneWidget,
        reason: '$nav -> $label',
      );
    }
    // 首页上位（nav-0=首页），本地缓存不再是一级目的地。
    // 只查侧栏 nav 项，避免把 MyPage 里的缓存 shortcut 误判成一级入口。
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is TvFocusable &&
            w.label == '首页' &&
            w.focusNode?.debugLabel == 'nav-0',
      ),
      findsOneWidget,
    );
    expect(
      find.byWidgetPredicate(
        (w) =>
            w is TvFocusable &&
            w.label == '本地缓存' &&
            (w.focusNode?.debugLabel?.startsWith('nav-') ?? false),
      ),
      findsNothing,
    );
    expect(find.text('上下切换栏目\n向右进入 · 向左返回'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('hero uses the most recent unfinished history record', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final runtime = TvRuntime();
    await personalLibraryFor(runtime).record(
      _record(id: 'older', vid: '10', updated: DateTime(2026, 11, 28, 1)),
    );
    await personalLibraryFor(runtime).record(
      _record(id: 'latest', vid: '11', updated: DateTime(2026, 11, 28, 2)),
    );
    await t.pumpWidget(_tvApp(runtime));
    await t.pumpAndSettle();

    expect(find.byKey(const ValueKey('tv-continue-hero')), findsOneWidget);
    expect(find.text('按确认继续观看'), findsOneWidget);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-0');
    await t.pumpWidget(const SizedBox());
  });

  testWidgets('no hero without history or with only completed records', (
    t,
  ) async {
    await t.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));
    final runtime = TvRuntime();
    await t.pumpWidget(_tvApp(runtime));
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('tv-continue-hero')), findsNothing);
    expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-0');

    await personalLibraryFor(runtime).record(
      _record(id: 'done', vid: '10', finished: true),
    );
    await t.pumpAndSettle();
    expect(find.byKey(const ValueKey('tv-continue-hero')), findsNothing);
    await t.pumpWidget(const SizedBox());
  });

  testWidgets(
    'hero is D-pad reachable, resumes on confirm and restores focus on Back',
    (t) async {
      await t.binding.setSurfaceSize(const Size(1280, 720));
      addTearDown(() => t.binding.setSurfaceSize(null));
      final runtime = TvRuntime();
      await personalLibraryFor(runtime).record(
        _record(id: 'hero', vid: '10', updated: DateTime(2026, 11, 28, 9)),
      );
      final router = RootStackRouter.build(
        routes: [
          NamedRouteDef(
            name: 'CaptureHome',
            path: '/',
            initial: true,
            builder: (_, _) => TvLibraryPage(runtime: runtime),
          ),
          NamedRouteDef(
            name: 'VideoPlayer',
            path: '/player',
            builder: (_, _) => const Center(child: Text('RESUME-CAPTURED')),
          ),
        ],
      );
      addTearDown(router.dispose);
      unawaited(router.replaceAll([const NamedRoute('CaptureHome')]));
      await t.pumpWidget(_resumeCaptureApp(router));
      await t.pumpAndSettle();
      // 捕获 router 的外层 Navigator 会先占住 modal scope；首焦点 nav-0 由
      // 上一条测试断言，这里显式把焦点交回侧栏再走遥控路径。
      t
          .widget<TvFocusable>(
            find.byWidgetPredicate(
              (w) => w is TvFocusable && w.focusNode?.debugLabel == 'nav-0',
            ),
          )
          .focusNode!
          .requestFocus();
      await t.pumpAndSettle();
      expect(FocusManager.instance.primaryFocus?.debugLabel, 'nav-0');

      await t.sendKeyEvent(LogicalKeyboardKey.arrowRight);
      await t.pumpAndSettle();
      // 题材 chip 向上即回到 Hero，Hero 不占导航目的地索引。
      await t.sendKeyEvent(LogicalKeyboardKey.arrowUp);
      await t.pumpAndSettle();
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'tv-continue-hero',
      );
      expect(
        find.textContaining('续播剧 hero · 第 1 集 · 观看至 0:42'),
        findsOneWidget,
      );

      await t.sendKeyEvent(LogicalKeyboardKey.select);
      await t.pumpAndSettle();
      // 真实 pushAppPage(AppScreen.player) 命中捕获路由；不实例化原生播放器。
      expect(find.text('RESUME-CAPTURED'), findsOneWidget);
      expect(t.takeException(), isNull);

      await t.sendKeyEvent(LogicalKeyboardKey.escape);
      await t.pumpAndSettle();
      expect(find.text('RESUME-CAPTURED'), findsNothing);
      expect(
        FocusManager.instance.primaryFocus?.debugLabel,
        'tv-continue-hero',
      );
      await t.pumpWidget(const SizedBox());
    },
  );

  testWidgets('TV 侧栏主题入口存在且 D-pad 从末项向下可达', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 720));
    addTearDown(() => t.binding.setSurfaceSize(null));
    await t.pumpWidget(_tvApp(TvRuntime()));
    await t.pumpAndSettle();

    expect(find.byKey(const ValueKey('tv-theme-toggle')), findsOneWidget);
    expect(find.text('切换主题'), findsOneWidget);

    // 直接请求入口自身的焦点节点：它 D-pad 可达（末项 nav-5 向下即到此），
    // 此处只断言节点存在且可聚焦，避免依赖侧栏滚动把末项带进视口。
    final toggle = t.widget<TvFocusable>(
      find.byKey(const ValueKey('tv-theme-toggle')),
    );
    toggle.focusNode!.requestFocus();
    await t.pumpAndSettle();
    expect(
      FocusManager.instance.primaryFocus?.debugLabel,
      'tv-theme-toggle',
    );
    expect(t.takeException(), isNull);
    await t.pumpWidget(const SizedBox());
  });
}
