import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:hongguo_core/hongguo_core.dart';

/// 竖向跟手翻页：手指按住时页面随位移移动，松手按距离或速度落定到上一页 /
/// 下一页，拖动过程中相邻页面真实滑入——「能看到页面之间上下切换」的那层。
///
/// 为什么不用 `PageScrollPhysics`：它只在滑过半屏或速度足够时才落定，手机上一屏
/// 近 800 逻辑像素，用户要拖 400px 才换集，比原来的 80px 阈值难用得多。这里由
/// 组件自己搬运 `PageController` 的像素，落定阈值与速度阈值都可控。
class EpisodeFollowPager extends StatefulWidget {
  const EpisodeFollowPager({
    super.key,
    required this.controller,
    required this.itemCount,
    required this.itemBuilder,
    required this.onSettled,
    this.onBlocked,
    this.enabled = true,
    this.transition = EpisodePageTransition.continuous,
    this.pageViewKey,
    this.stepDistance = 80,
    this.stepVelocity = 350,
    this.settleDuration = const Duration(milliseconds: 180),
  });

  final PageController controller;
  final int itemCount;
  final IndexedWidgetBuilder itemBuilder;

  /// 落在内部 PageView 上的 key，便于测试直接读到翻页控制器与物理参数。
  final Key? pageViewKey;

  /// 翻页落定（动画结束）后回调目标页；拖动中途不会回调。
  final ValueChanged<int> onSettled;

  /// 往首/末页之外拉过头时回调方向：+1 想往后，-1 想往前。
  final ValueChanged<int>? onBlocked;

  /// 关掉时既不跟手也不拦截手势，供阻塞态与桌面端使用。
  final bool enabled;

  /// 竖向切集的视觉动效。只影响页面如何画，不影响落定阈值与 PageController。
  final EpisodePageTransition transition;
  final double stepDistance;
  final double stepVelocity;
  final Duration settleDuration;

  /// PageView transformer 的纯函数形式：position 是相对当前页的偏移，上一页
  /// 约 -1、下一页约 +1。测试与内部懒构建共用同一份视觉映射。
  static Widget applyTransition(
    EpisodePageTransition transition,
    double position,
    Widget child,
  ) {
    final double distance = position.abs().clamp(0.0, 1.0).toDouble();
    switch (transition) {
      case EpisodePageTransition.continuous:
        return child;
      case EpisodePageTransition.fade:
        return Opacity(opacity: 1 - distance, child: child);
      case EpisodePageTransition.scale:
        return Opacity(
          opacity: 1 - 0.3 * distance,
          child: Transform.scale(scale: 1 - 0.18 * distance, child: child),
        );
      case EpisodePageTransition.cube:
        final double angle = (position * math.pi / 2)
            .clamp(-math.pi / 2, math.pi / 2)
            .toDouble();
        return Transform(
          transform: Matrix4.identity()
            ..setEntry(3, 2, 0.001)
            ..rotateX(angle),
          alignment: Alignment.center,
          child: child,
        );
      case EpisodePageTransition.carousel:
        return Opacity(
          opacity: 1 - 0.35 * distance,
          child: Transform.translate(
            offset: Offset(0, 56 * position),
            child: Transform.scale(scale: 1 - 0.12 * distance, child: child),
          ),
        );
    }
  }

  @override
  State<EpisodeFollowPager> createState() => _EpisodeFollowPagerState();
}

class _EpisodeFollowPagerState extends State<EpisodeFollowPager> {
  double? _start;
  double _distance = 0;
  int _originPage = 0;
  bool _settling = false;

  int get _lastPage => widget.itemCount == 0 ? 0 : widget.itemCount - 1;

  @override
  void dispose() {
    _start = null;
    super.dispose();
  }

  void _onStart(DragStartDetails details) {
    if (!widget.enabled || !widget.controller.hasClients) return;
    _originPage = (widget.controller.page ?? 0).round().clamp(0, _lastPage);
    _start = widget.controller.position.pixels;
    _distance = 0;
  }

  void _onUpdate(DragUpdateDetails details) {
    final start = _start;
    if (start == null) return;
    _distance += details.delta.dy;
    final metrics = widget.controller.position;
    // 滚动像素与手指位移反向：手指向上（dy < 0）时页面向上走，像素增大。
    final pixels = (start - _distance).clamp(
      metrics.minScrollExtent,
      metrics.maxScrollExtent,
    );
    // 拖动期间只要像素跟着手指走，索引变更留给落定后的 onSettled。
    widget.controller.jumpTo(pixels);
  }

  Future<void> _onEnd(DragEndDetails details) async {
    final start = _start;
    _start = null;
    if (start == null || !mounted) return;

    final velocity = details.velocity.pixelsPerSecond.dy;
    final int direction;
    if (velocity.abs() >= widget.stepVelocity) {
      direction = velocity < 0 ? 1 : -1;
    } else if (_distance.abs() >= widget.stepDistance) {
      direction = _distance < 0 ? 1 : -1;
    } else {
      direction = 0;
    }

    final target = _originPage + direction;
    if (direction != 0 && target >= 0 && target < widget.itemCount) {
      await _animateTo(target);
      return;
    }
    if (direction != 0) widget.onBlocked?.call(direction);
    // 没到阈值或已经在边界：回到原页，不留「两集之间」的半页。
    await _animateTo(_originPage);
  }

  void _onCancel() {
    final hadDrag = _start != null;
    _start = null;
    if (!hadDrag || !widget.controller.hasClients) return;
    if ((widget.controller.page ?? _originPage.toDouble()) != _originPage) {
      widget.controller.jumpToPage(_originPage);
    }
  }

  Future<void> _animateTo(int page) async {
    if (!widget.controller.hasClients || _settling) return;
    _settling = true;
    try {
      await widget.controller.animateToPage(
        page,
        duration: widget.settleDuration,
        curve: Curves.easeOutCubic,
      );
    } catch (_) {
      // 控制器已销毁或动画被新手势打断，位置由下一次 build 校正。
      return;
    } finally {
      _settling = false;
    }
    if (mounted) widget.onSettled(page);
  }

  // 当前 FVM Flutter 3.47 已移除 PageView.transformer；这里在每个懒构建的
  // page 上挂同一个 PageController 的 AnimatedBuilder，拿到与 transformer
  // 一样的相对 position 再做视觉变换。continuous 仍直接用原 itemBuilder，
  // 不增加任何 render object，保证与现状逐像素一致。
  Widget _transformedItemBuilder(BuildContext context, int index) {
    return AnimatedBuilder(
      animation: widget.controller,
      child: widget.itemBuilder(context, index),
      builder: (context, child) {
        final page = widget.controller.hasClients
            ? (widget.controller.page ?? index.toDouble())
            : index.toDouble();
        return EpisodeFollowPager.applyTransition(
          widget.transition,
          index - page,
          child!,
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final itemBuilder = widget.transition == EpisodePageTransition.continuous
        ? widget.itemBuilder
        : _transformedItemBuilder;
    final pages = PageView.builder(
      key: widget.pageViewKey,
      controller: widget.controller,
      scrollDirection: Axis.vertical,
      // 滚动完全由本组件搬运，禁止 PageView 自己吸附。
      physics: const NeverScrollableScrollPhysics(),
      itemCount: widget.itemCount,
      itemBuilder: itemBuilder,
    );
    // 手势层恒定存在，只在 enabled 时登记识别器。切换 enabled（准备完成 /
    // 面板打开）若改变树的形状，内层 PageView 会被重建并回到 initialPage，
    // 刚落定的翻页会被打回第 0 集——所以这里绝不能按 enabled 改子树结构。
    // 只有手指（含触控笔）能切集：桌面鼠标拖动在画面上的语义是别的东西，
    // 交给调用方自己的手势判定，这里不抢。
    return RawGestureDetector(
      behavior: HitTestBehavior.opaque,
      gestures: widget.enabled
          ? <Type, GestureRecognizerFactory>{
              VerticalDragGestureRecognizer:
                  GestureRecognizerFactoryWithHandlers<
                    VerticalDragGestureRecognizer
                  >(
                    () => VerticalDragGestureRecognizer(
                      supportedDevices: _fingers,
                    ),
                    (recognizer) => recognizer
                      ..onStart = _onStart
                      ..onUpdate = _onUpdate
                      ..onEnd = _onEnd
                      ..onCancel = _onCancel,
                  ),
            }
          : const <Type, GestureRecognizerFactory>{},
      child: pages,
    );
  }

  static const Set<PointerDeviceKind> _fingers = {
    PointerDeviceKind.touch,
    PointerDeviceKind.stylus,
    PointerDeviceKind.invertedStylus,
  };
}
