import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/widgets/scroll_edge_shortcuts.dart';

void main() {
  testWidgets('Home/End jump the focused scrollable to either edge', (
    tester,
  ) async {
    final controller = ScrollController();
    await tester.pumpWidget(
      MaterialApp(
        home: ScrollEdgeShortcuts(
          controller: controller,
          duration: const Duration(milliseconds: 1),
          child: SingleChildScrollView(
            controller: controller,
            child: Column(
              children: [for (var i = 0; i < 40; i++) SizedBox(height: 80)],
            ),
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();

    expect(controller.position.maxScrollExtent, greaterThan(0));
    await tester.sendKeyEvent(LogicalKeyboardKey.end);
    await tester.pumpAndSettle();
    expect(controller.offset, controller.position.maxScrollExtent);

    await tester.sendKeyEvent(LogicalKeyboardKey.home);
    await tester.pumpAndSettle();
    expect(controller.offset, 0.0);

    controller.dispose();
  });
}
