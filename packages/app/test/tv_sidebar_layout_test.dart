import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/features/tv/tv_library_page.dart';
import 'package:hongguo_app/platform/runtime.dart';

import 'tv_catalog_test.dart' as catalog;

Widget _tvApp(
  AppRuntime runtime, {
  double textScale = 1.0,
}) => MaterialApp(
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(
          textScaler: TextScaler.linear(textScale),
        ),
        child: child!,
      ),
      home: TvLibraryPage(runtime: runtime),
    );

void main() {
  // Android TV 的 10-foot UI 常把系统字号放大到 1.3~1.5x；真机截图里
  // 侧栏底部提示被裁，正是这一放大系数下的溢出。逐档覆盖。
  for (final scale in [1.0, 1.3, 1.5]) {
    testWidgets('TV 侧栏底部提示 textScale=$scale 完整可见', (t) async {
      await t.binding.setSurfaceSize(const Size(1920, 1080));
      addTearDown(() => t.binding.setSurfaceSize(null));
      await t.pumpWidget(_tvApp(catalog.TvRuntime(), textScale: scale));
      await t.pumpAndSettle();

      final toggle = find.byKey(const ValueKey('tv-theme-toggle'));
      expect(toggle, findsOneWidget, reason: '主题入口必须存在');
      final toggleBox = t.getRect(toggle);
      // 侧栏按字体缩放同比放宽后，入口文字应完整而非省略成「切换主…」。
      expect(
        find.text('切换主题'),
        findsOneWidget,
        reason: 'textScale=$scale 下主题入口文字不应被省略',
      );

      final hint = find.text('上下切换栏目\n向右进入 · 向左返回');
      expect(hint, findsOneWidget, reason: 'D-pad 提示必须存在');
      final hintBox = t.getRect(hint);
      debugPrint('scale=$scale toggleBottom=${toggleBox.bottom} hintBottom=${hintBox.bottom}');

      expect(
        toggleBox.bottom,
        lessThanOrEqualTo(1080),
        reason: '主题入口 textScale=$scale 被视口裁切',
      );
      expect(
        hintBox.bottom,
        lessThanOrEqualTo(1080),
        reason: '侧栏底部提示 textScale=$scale 被视口裁切',
      );
    });
  }
}
