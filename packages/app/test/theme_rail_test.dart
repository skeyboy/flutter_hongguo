import 'dart:async';

import 'package:flutter/gestures.dart' show PointerDeviceKind;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/bootstrap.dart';
import 'package:hongguo_app/features/library_page.dart';
import 'package:hongguo_app/main.dart';
import 'package:hongguo_app/widgets/hover_glow.dart';
import 'package:hongguo_core/hongguo_core.dart';

import 'fakes.dart';

/// Every browse call is held open by the test, so a theme switch can be
/// observed before and after its response arrives.
class RailCatalog extends FakeCatalog {
  final pending = <Completer<CatalogPage>>[];
  @override
  Future<List<CatalogFilter>> themes(String genre) async => const [
    CatalogFilter('玄幻', 'cate_7'),
    CatalogFilter('都市', 'cate_8'),
  ];

  @override
  Future<CatalogPage> browse({
    String genre = 'short_play',
    String sort = 'online_time',
    String? theme,
    String? cursor,
    List<String> seen = const [],
  }) {
    lastGenre = genre;
    lastTheme = theme;
    final result = Completer<CatalogPage>();
    pending.add(result);
    return result.future;
  }
}

/// The 排行 board answers immediately; only the browse feeds are held open.
class RailRankCatalog extends RailCatalog implements RankCatalogRepository {
  @override
  Future<RankPage> rankBoard({
    String track = rankSeedTrack,
    String? board,
    String? cursor,
  }) async => rankRows('榜');
}

RankPage rankRows(String tag) => RankPage(
  entries: [
    for (final (index, drama) in rows(tag).items.indexed)
      RankEntry(drama: drama, position: index + 1),
  ],
  nextCursor: '$tag-next',
);

CatalogPage rows(String tag) => CatalogPage(
  List.generate(90, (i) => Drama(id: '$tag-$i', title: '$tag故事$i')),
  nextCursor: '$tag-next',
);

Future<void> mount(WidgetTester tester, FakeRuntime runtime, Size size) async {
  await tester.binding.setSurfaceSize(size);
  addTearDown(() => tester.binding.setSurfaceSize(null));
  runtime.settings = const AppSettings(autoLoadMore: false);
  await tester.pumpWidget(
    ProviderScope(
      overrides: [runtimeProvider.overrideWith((ref) async => runtime)],
      child: const HongguoApp(),
    ),
  );
  await tester.pump();
  await tester.pump();
  await tester.pump(const Duration(milliseconds: 200));
}

/// P2：原「分类」tab 已并入「剧场」，pane 1 由 pane 0 横滑到达。这里走横滑
/// 最终调用的同一个 router 入口，保住原 tab 直达时共享的题材/类型状态。
Future<void> openCategories(WidgetTester tester) async {
  final dynamic state = tester.state(find.byType(LibraryPage));
  state.tabs!.setActiveIndex(1);
  await tester.pump();
}

/// Enters 分类, where the rail has 全部 / 玄幻 / 都市, and answers the request.
Future<void> openCategory(WidgetTester tester, RailCatalog catalog) async {
  // Nothing settles while a held request is open, so answer 发现 first.
  for (final page in catalog.pending) {
    if (!page.isCompleted) page.complete(rows('发现'));
  }
  await tester.pump();
  await openCategories(tester);
  // A page that has never been opened waits out the switch pause before it
  // asks for its first page, so the request is not there yet right after the
  // tap.
  await tester.pump(const Duration(milliseconds: 300));
  catalog.pending.last.complete(rows('全部'));
  await tester.pumpAndSettle();
}

/// Answers every request a move between the two pages woke up. Entering a page
/// refreshes the one it left, and a held request keeps that refresh spinner
/// turning, so nothing here may be left to [WidgetTester.pumpAndSettle] alone.
Future<void> answer(
  WidgetTester tester,
  RailCatalog catalog,
  String tag,
) async {
  await tester.pump(const Duration(milliseconds: 300));
  for (final page in catalog.pending) {
    if (!page.isCompleted) page.complete(rows(tag));
  }
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('the rail is on screen without opening a sheet', (tester) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(390, 844));
    await openCategory(tester, catalog);
    expect(find.byKey(const ValueKey('theme-rail')), findsOneWidget);
    expect(find.text('玄幻'), findsOneWidget);
    expect(find.text('都市'), findsOneWidget);
    // The panel trigger the theme used to hide behind is gone.
    expect(find.byKey(const ValueKey('sticky-theme')), findsNothing);
    expect(find.byKey(const ValueKey('horizontal-filter-panel')), findsNothing);
  });

  testWidgets('a kept theme returns with its rows, cursor and offset', (
    tester,
  ) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_7')));
    await tester.pump(const Duration(milliseconds: 300));
    catalog.pending.last.complete(rows('玄幻'));
    await tester.pumpAndSettle();
    expect(find.text('玄幻故事0'), findsWidgets);
    await tester.drag(
      find.byKey(
        const ValueKey('catalog-results-categories-short_play-cate_7'),
      ),
      const Offset(0, -2000),
    );
    await tester.pumpAndSettle();
    final dynamic state = tester.state(find.byType(LibraryPage));
    // 收展契约（榜单同款，方向驱动）：深滚后筛选带已让位；原地向上滑一小段，
    // 带就回到手指边——不用滚回顶部。此刻的偏移就是切换题材时带走的那个。
    await tester.drag(
      find.byKey(
        const ValueKey('catalog-results-categories-short_play-cate_7'),
      ),
      const Offset(0, 120),
    );
    await tester.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('theme-rail')).hitTestable(),
      findsOneWidget,
    );
    final offset = state.scroll.offset as double;
    expect(offset, greaterThan(100));

    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_8')));
    await tester.pump(const Duration(milliseconds: 300));
    catalog.pending.last.complete(rows('都市'));
    await tester.pumpAndSettle();
    expect(find.text('都市故事0'), findsWidgets);
    expect(find.text('玄幻故事0'), findsNothing);
    expect(state.feed.cursor, '都市-next');

    // Back to 玄幻: the rows and the scroll position are already there, even
    // though its refresh is still in flight. The restored offset means the
    // first row is off screen again, so any 玄幻 row proves the list is back.
    final before = catalog.pending.length;
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_7')));
    // The tap writes the level in this frame and the pager starts moving in the
    // one after it, so the page the viewer came back to is laid out only from
    // the second frame -- which is also the frame the restore jump repeats in.
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(find.textContaining('玄幻故事'), findsWidgets);
    expect(state.scroll.offset, offset);
    expect(state.feed.cursor, '玄幻-next');
    expect(catalog.pending.length, before + 1);
    catalog.pending.last.complete(rows('玄幻'));
    await tester.pumpAndSettle();
    expect(find.textContaining('玄幻故事'), findsWidgets);
    expect(tester.takeException(), isNull);
  });

  testWidgets('rapid taps wait for the pause and send one request', (
    tester,
  ) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    final before = catalog.pending.length;
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_7')));
    await tester.pump(const Duration(milliseconds: 100));
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_8')));
    await tester.pump(const Duration(milliseconds: 100));
    expect(catalog.pending.length, before);
    await tester.pump(const Duration(milliseconds: 150));
    expect(catalog.pending.length, before + 1);
    expect(catalog.lastTheme, 'cate_8');
    catalog.pending.last.complete(rows('都市'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);
  });

  testWidgets('a late response cannot overwrite the theme on screen', (
    tester,
  ) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_7')));
    await tester.pump(const Duration(milliseconds: 300));
    final stale = catalog.pending.last;
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_8')));
    await tester.pump(const Duration(milliseconds: 300));
    final current = catalog.pending.last;
    current.complete(rows('都市'));
    await tester.pumpAndSettle();
    stale.complete(rows('玄幻'));
    await tester.pumpAndSettle();
    expect(find.text('都市故事0'), findsWidgets);
    expect(find.text('玄幻故事0'), findsNothing);
    expect(tester.takeException(), isNull);
  });

  testWidgets('loading a theme never moves the grid or the rail', (
    tester,
  ) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    // The 二级 pages are the pager's own rectangle: a theme that is loading,
    // and one that failed, have to fill exactly the area the rows will.
    final pager = find.byKey(const ValueKey('level2-categories-short_play'));
    final results = find.byKey(
      const ValueKey('catalog-results-categories-short_play-cate_7'),
    );
    final rail = find.byKey(const ValueKey('theme-rail'));
    final pagerRect = tester.getRect(pager);
    final railRect = tester.getRect(rail);
    await tester.tap(find.byKey(const ValueKey('theme-rail-cate_7')));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 300));
    expect(tester.getRect(pager), pagerRect);
    expect(tester.getRect(results), pagerRect);
    expect(tester.getRect(rail), railRect);
    catalog.pending.last.completeError(const CatalogError('上游暂时不可用'));
    await tester.pumpAndSettle();
    expect(tester.getRect(pager), pagerRect);
    expect(tester.getRect(results), pagerRect);
    expect(tester.getRect(rail), railRect);
    expect(tester.takeException(), isNull);
  });

  testWidgets('search keeps the rail out; 榜单 is a page of its own', (
    tester,
  ) async {
    final catalog = RailRankCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    await tester.enterText(
      find.byKey(const ValueKey('search-field-categories')),
      '故事',
    );
    await tester.testTextInput.receiveAction(TextInputAction.search);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('theme-rail')), findsNothing);
    await tester.tap(find.text('清除搜索'));
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 350));
    expect(find.byKey(const ValueKey('theme-rail')), findsOneWidget);

    // Clear keeps focus in the field; tapping away closes the restored search
    // layer before opening another destination.
    await tester.tapAt(const Offset(640, 450));
    await tester.pumpAndSettle();

    // 榜单 no longer borrows this strip. `rankBoard` takes neither 类型 nor 题材,
    // so the mode had to empty the rail and fill it with boards; the destination
    // asks its own question and leaves 发现's rail holding the children of the
    // type it was on -- both rows still there, exactly as they were left.
    await tester.tap(find.text('剧场').first);
    await answer(tester, catalog, '发现');
    expect(find.byKey(const ValueKey('theme-rail')), findsOneWidget);
    expect(find.byKey(const ValueKey('filter-view-rank')), findsNothing);
    await tester.tap(find.text('榜单').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rank-page')), findsOneWidget);
    expect(find.text('榜故事0'), findsWidgets);
    expect(find.byKey(const ValueKey('theme-rail')), findsNothing);
    await tester.tap(find.text('剧场').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('rank-page')), findsNothing);
    expect(find.byKey(const ValueKey('theme-rail')), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-rail-cate_7')), findsOneWidget);
  });

  /// Hover 高亮只落在一枚 chip 上，且指针观察者和放大后的命中区是同一块：
  /// 早先 MouseRegion 包在 AnimatedScale 外，chip 放大 4% 之后边沿会出现
  /// 「自己的 ink 还亮着、rim 已经灭了」的两层脱节。
  int litGlows() => find.byType(HoverGlow).evaluate().where((element) {
    final state = (element as StatefulElement).state as dynamic;
    return state.lit as bool;
  }).length;

  testWidgets('hover lights one chip and no row paints a scrollbar', (
    tester,
  ) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    final chip = find.byKey(const ValueKey('theme-rail-cate_7'));
    final rail = find.byKey(const ValueKey('theme-rail'));
    final choices = find.byKey(const ValueKey('filter-choices-categories'));
    // 横滑照旧，但 track/thumb 不再出现在任何一条筛选行上。
    expect(
      find.ancestor(of: rail, matching: find.byType(Scrollbar)),
      findsNothing,
    );
    expect(
      find.ancestor(of: choices, matching: find.byType(Scrollbar)),
      findsNothing,
    );
    expect(litGlows(), 0);

    final pointer = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await pointer.addPointer(location: Offset.zero);
    await pointer.moveTo(tester.getCenter(chip));
    await tester.pump(const Duration(milliseconds: 200));
    expect(litGlows(), 1);
    final glow = find.ancestor(of: chip, matching: find.byType(HoverGlow));
    // 亮边跟随 chip 自己的 M3 圆角（8），不再是一圈落在内侧的错位边框。
    expect(tester.widget<HoverGlow>(glow).radius, 8);
    final scale = find.ancestor(of: chip, matching: find.byType(AnimatedScale));
    expect(tester.widget<AnimatedScale>(scale).scale, 1.04);
    // 指针观察者在缩放层里面：命中区和画出来的 rim 随同一帧变化。
    // chip 自己还带一枚 InkWell 的 MouseRegion；这里要确认的是 HoverGlow 的
    // 那枚（带 enter/exit 回调）也在缩放层里面。
    final regions = find.descendant(
      of: scale,
      matching: find.byWidgetPredicate(
        (widget) =>
            widget is MouseRegion &&
            widget.onEnter != null &&
            widget.onExit != null &&
            widget.cursor == MouseCursor.defer,
      ),
    );
    expect(regions, findsOneWidget);

    await pointer.moveTo(Offset.zero);
    await tester.pump(const Duration(milliseconds: 200));
    expect(litGlows(), 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the keyboard selects the focused theme chip', (tester) async {
    final catalog = RailCatalog();
    await mount(tester, FakeRuntime(catalog), const Size(1280, 900));
    await openCategory(tester, catalog);
    await tabUntilFocused(
      tester,
      find.byKey(const ValueKey('theme-rail-cate_8')),
    );
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump(const Duration(milliseconds: 300));
    expect(catalog.lastTheme, 'cate_8');
    catalog.pending.last.complete(rows('都市'));
    await tester.pumpAndSettle();
    expect(find.text('都市故事0'), findsWidgets);
  });
}

/// Tabs until the focus lands inside [target], which is how a viewer on a
/// keyboard reaches a chip. Short pumps are deliberate: the traversal passes
/// through an indeterminate spinner that never lets pumpAndSettle finish.
Future<void> tabUntilFocused(WidgetTester tester, Finder target) async {
  final wanted = target.evaluate().single;
  // Both pages are alive, so the traversal passes the whole 发现 page -- and
  // the suggestions panel its search box opens -- before it reaches the rail.
  for (var i = 0; i < 40; i++) {
    await tester.sendKeyEvent(LogicalKeyboardKey.tab);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 400));
    final context = FocusManager.instance.primaryFocus?.context;
    if (context is! Element) continue;
    var inside = identical(context, wanted);
    context.visitAncestorElements((ancestor) {
      if (identical(ancestor, wanted)) inside = true;
      return true;
    });
    if (inside) return;
  }
  throw StateError('the theme chip never received focus');
}
