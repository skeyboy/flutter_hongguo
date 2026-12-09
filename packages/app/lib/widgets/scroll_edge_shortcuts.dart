import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// 全局 Home/End 一键到顶/到底：作用于指定滚动容器。用硬件键盘监听而不是
/// autofocus 的 Shortcuts，避免抢走主题栏/筛选栏等可聚焦控件的焦点。
class ScrollEdgeShortcuts extends StatefulWidget {
  const ScrollEdgeShortcuts({
    super.key,
    required this.controller,
    required this.child,
    this.duration = const Duration(milliseconds: 260),
  });

  final ScrollController controller;
  final Widget child;
  final Duration duration;

  @override
  State<ScrollEdgeShortcuts> createState() => _ScrollEdgeShortcutsState();
}

class _ScrollEdgeShortcutsState extends State<ScrollEdgeShortcuts> {
  bool _handle(KeyEvent event) {
    if (event is! KeyDownEvent && event is! KeyRepeatEvent) return false;
    if (event.logicalKey != LogicalKeyboardKey.home &&
        event.logicalKey != LogicalKeyboardKey.end) {
      return false;
    }
    // 输入框里的 Home/End 属于光标操作，交给输入框自己。
    if (FocusManager.instance.primaryFocus?.context?.widget is EditableText) {
      return false;
    }
    unawaited(_jump(top: event.logicalKey == LogicalKeyboardKey.home));
    return true;
  }

  Future<void> _jump({required bool top}) async {
    final controller = widget.controller;
    if (!controller.hasClients) return;
    final position = controller.position;
    final target = (top ? 0.0 : position.maxScrollExtent).clamp(
      position.minScrollExtent,
      position.maxScrollExtent,
    );
    await controller.animateTo(
      target,
      duration: widget.duration,
      curve: Curves.easeOut,
    );
  }

  @override
  void initState() {
    super.initState();
    HardwareKeyboard.instance.addHandler(_handle);
  }

  @override
  void dispose() {
    HardwareKeyboard.instance.removeHandler(_handle);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
