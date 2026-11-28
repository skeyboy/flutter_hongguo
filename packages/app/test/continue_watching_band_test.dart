import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/personal/personal_library.dart';
import 'package:hongguo_app/widgets/continue_watching_band.dart';
import 'package:hongguo_app/widgets/drama_cover.dart';
import 'package:hongguo_app/widgets/horizontal_wheel.dart';

import 'fakes.dart';

WatchRecord record({
  required String id,
  required int day,
  int episode = 1,
  int positionMs = 42000,
  int durationMs = 120000,
  bool finished = false,
  bool local = false,
}) => WatchRecord(
  drama: Drama(id: id, title: '剧集-$id', episodeCount: 12),
  vid: 'v-$id',
  episode: episode,
  positionMs: positionMs,
  durationMs: durationMs,
  updated: DateTime(2026, 11, day),
  finished: finished,
  local: local,
);

Future<PersonalLibrary> libraryWith(List<WatchRecord> records) async {
  final library = PersonalLibrary();
  for (final value in records) {
    await library.record(value);
  }
  return library;
}

Widget bandFor(
  PersonalLibrary library, {
  void Function(WatchRecord)? onContinue,
  int maxItems = 8,
}) => MaterialApp(
  home: Scaffold(
    body: ContinueWatchingBand(
      runtime: FakeRuntime(),
      library: library,
      onContinue: onContinue ?? (_) {},
      maxItems: maxItems,
    ),
  ),
);

void main() {
  testWidgets('空历史不渲染横带与标题', (tester) async {
    await tester.pumpWidget(bandFor(await libraryWith(<WatchRecord>[])));

    expect(find.byKey(const ValueKey('continue-watching-band')), findsNothing);
    expect(find.byKey(const ValueKey('continue-watching-title')), findsNothing);
    expect(find.text('继续观看'), findsNothing);
    expect(find.byType(HorizontalWheel), findsNothing);
    expect(find.byType(DramaCover), findsNothing);
  });

  testWidgets('渲染未完成记录、过滤已看完，文案取自 WatchRecord', (tester) async {
    final newest = record(id: 'a', day: 3, episode: 3, positionMs: 42000);
    final done = record(id: 'b', day: 2, finished: true);
    final oldest = record(
      id: 'c',
      day: 1,
      episode: 5,
      positionMs: 125000,
      durationMs: 180000,
    );
    await tester.pumpWidget(
      bandFor(await libraryWith([newest, done, oldest])),
    );

    expect(find.byKey(const ValueKey('continue-watching-band')), findsOneWidget);
    expect(find.byKey(const ValueKey('continue-watching-title')), findsOneWidget);
    expect(find.text('继续观看'), findsOneWidget);
    expect(find.byType(HorizontalWheel), findsOneWidget);
    expect(find.byType(DramaCover), findsNWidgets(2));
    expect(
      find.byKey(const ValueKey('continue-watching-card-0')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('continue-watching-card-1')),
      findsOneWidget,
    );
    expect(
      find.byKey(const ValueKey('continue-watching-card-2')),
      findsNothing,
    );
    // 真值：剧名与进度都来自记录，已看完的记录不出现。
    // 封面占位图与卡片文案各渲染一次剧名，故各 2 处。
    expect(find.text('剧集-a'), findsNWidgets(2));
    expect(find.text('剧集-c'), findsNWidgets(2));
    expect(find.text('剧集-b'), findsNothing);
    expect(find.text('第 3 集 · 观看至 0:42'), findsOneWidget);
    expect(find.text('第 5 集 · 观看至 2:05'), findsOneWidget);
  });

  testWidgets('点击卡片把命中的记录原样交给 onContinue', (tester) async {
    final first = record(id: 'a', day: 2);
    final second = record(id: 'c', day: 1);
    WatchRecord? tapped;
    await tester.pumpWidget(
      bandFor(
        await libraryWith([first, second]),
        onContinue: (value) => tapped = value,
      ),
    );

    await tester.tap(find.byKey(const ValueKey('continue-watching-card-1')));
    await tester.pump();
    expect(tapped, same(second));

    await tester.tap(find.byKey(const ValueKey('continue-watching-card-0')));
    await tester.pump();
    expect(tapped, same(first));
  });

  testWidgets('maxItems 截断历史并重新编号卡片', (tester) async {
    final records = [
      for (var i = 1; i <= 10; i++) record(id: 'd$i', day: i),
    ];
    await tester.pumpWidget(
      bandFor(await libraryWith(records), maxItems: 3),
    );

    expect(find.byType(DramaCover), findsNWidgets(3));
    for (var i = 0; i < 3; i++) {
      expect(
        find.byKey(ValueKey('continue-watching-card-$i')),
        findsOneWidget,
      );
    }
    expect(
      find.byKey(const ValueKey('continue-watching-card-3')),
      findsNothing,
    );
    expect(find.text('剧集-d4'), findsNothing);
  });

  testWidgets('多卡片横滑不溢出且可滚动', (tester) async {
    final records = [
      for (var i = 1; i <= 10; i++) record(id: 'w$i', day: i),
    ];
    final library = await libraryWith(records);
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: SizedBox(
            width: 400,
            height: 600,
            child: ContinueWatchingBand(
              runtime: FakeRuntime(),
              library: library,
              onContinue: (_) {},
            ),
          ),
        ),
      ),
    );

    expect(tester.takeException(), isNull);
    final scroll = tester.widget<SingleChildScrollView>(
      find.byType(SingleChildScrollView),
    );
    expect(find.byType(HorizontalWheel), findsOneWidget);
    expect(scroll.controller, isNotNull);
    final controller = scroll.controller!;
    expect(controller.hasClients, isTrue);
    expect(controller.position.maxScrollExtent, greaterThan(0));
  });
}
