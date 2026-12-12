import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/features/library_page.dart';
import 'package:hongguo_app/personal/personal_library.dart';
import 'package:hongguo_app/platform/runtime_contract.dart';

import 'continue_watching_band_test.dart' show record;
import 'fakes.dart';

/// 把带历史记录的个人库注入 fake runtime：LibraryPage 通过
/// personalLibraryFor(runtime) 拿到它，与「我的」页共用同一份数据。
class _LibraryRuntime extends FakeRuntime implements PersonalLibraryRuntime {
  _LibraryRuntime(this.personalLibrary);
  @override
  final PersonalLibrary personalLibrary;
}

Widget _app(_LibraryRuntime runtime, List<NavigatorObserver> observers) =>
    MaterialApp(
      navigatorObservers: observers,
      home: LibraryPage(runtime: runtime),
    );

void main() {
  testWidgets('发现页空历史：横带不渲染、不占首屏', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));

    final runtime = _LibraryRuntime(PersonalLibrary());
    addTearDown(runtime.dispose);
    await t.pumpWidget(_app(runtime, const []));
    await t.pumpAndSettle();
    expect(
      find.byKey(const ValueKey('continue-watching-band')),
      findsNothing,
      reason: '空历史时横带不应渲染，避免占据首屏',
    );
  });

  testWidgets('发现页有历史：横带接入首屏且过滤已完成', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));

    final library = PersonalLibrary();
    await library.record(record(id: 'a', day: 28));
    await library.record(record(id: 'b', day: 27, finished: true));
    await library.record(record(id: 'c', day: 26));
    final runtime = _LibraryRuntime(library);
    addTearDown(runtime.dispose);
    await t.pumpWidget(_app(runtime, const []));
    await t.pumpAndSettle();

    expect(
      find.byKey(const ValueKey('continue-watching-band')),
      findsOneWidget,
      reason: '有未看完记录时横带必须接入发现页首屏',
    );
    expect(
      find.byKey(const ValueKey('continue-watching-title')),
      findsOneWidget,
    );
    // 3 条记录里 1 条 finished，横带应只渲染 2 张（过滤已完成）。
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
      reason: '已完成的记录不应出现在续播横带',
    );
  });

  testWidgets('点横带卡片触发进详情页导航（不实例化原生播放器）', (t) async {
    await t.binding.setSurfaceSize(const Size(1280, 900));
    addTearDown(() => t.binding.setSurfaceSize(null));

    final library = PersonalLibrary();
    await library.record(record(id: 'a', day: 28));
    final runtime = _LibraryRuntime(library);
    addTearDown(runtime.dispose);

    final observer = _CaptureRoute();
    await t.pumpWidget(_app(runtime, [observer]));
    await t.pumpAndSettle();

    await t.tap(find.byKey(const ValueKey('continue-watching-card-0')));
    await t.pumpAndSettle();

    expect(
      observer.names,
      isNotEmpty,
      reason: '点卡片必须触发导航；_resumeFromBand 进详情页',
    );
    expect(
      observer.names.any((n) => n != null && n.contains('detail')),
      isTrue,
      reason: '导航目标必须是详情页（复用三态续播），而非播放器',
    );
  });
}

class _CaptureRoute extends NavigatorObserver {
  final List<String?> names = [];
  @override
  void didPush(Route route, Route? previousRoute) {
    names.add(route.settings.name);
    super.didPush(route, previousRoute);
  }
}
