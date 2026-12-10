import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';

/// Vertical swipe to the next/previous episode, plus its one-time hint.
///
/// Two drivers share this widget:
/// - [drivesGesture] = true: this widget recognises the vertical drag itself and
///   reports a completed swipe through [onStep]. That is the desktop path, where
///   the page behind the picture must not scroll.
/// - [drivesGesture] = false: the caller owns the gesture (a collapsible
///   `PageView` that follows the finger), and this widget only paints the hint.
///
/// Only fingers may switch episodes through the swipe path: a mouse drag over
/// the picture is a desktop mis-gesture, and the desktop path already has
/// buttons and Page Up/Down.
class EpisodeSwipeArea extends StatefulWidget {
  const EpisodeSwipeArea({
    super.key,
    required this.child,
    required this.blocked,
    required this.onStep,
    this.onBlocked,
    this.hintText,
    this.onHintSeen,
    this.hintDuration = const Duration(seconds: 3),
    this.allowMouse = false,
    this.drivesGesture = true,
  });

  final Widget child;

  /// 桌面端允许鼠标主键拖拽切集；默认关闭，移动端与既有触屏语义不变。
  /// 影院模式下画面拖动归窗口，调用方应传 false。
  final bool allowMouse;

  /// 由本组件识别竖向滑动并回调 [onStep]。移动端改由 PageView 跟手翻页时
  /// 传 false：手势交给可滚动的页面，本组件只负责提示气泡，不再参与竞技场。
  final bool drivesGesture;

  /// True while preparation, an overlay or a remote session owns the picture.
  final bool Function() blocked;
  final ValueChanged<int> onStep;

  /// Reported when a swipe was dropped, so the page can explain the one case
  /// where silence would look like a broken gesture.
  final ValueChanged<int>? onBlocked;
  final String? hintText;
  final VoidCallback? onHintSeen;
  final Duration hintDuration;

  static const double dragThreshold = 80;
  static const double flingThreshold = 800;

  static bool fromFinger(PointerDeviceKind? kind) =>
      kind == PointerDeviceKind.touch || kind == PointerDeviceKind.stylus;

  @override
  State<EpisodeSwipeArea> createState() => _EpisodeSwipeAreaState();
}

class _EpisodeSwipeAreaState extends State<EpisodeSwipeArea> {
  static const _fade = Duration(milliseconds: 220);

  double _drag = 0;
  bool _finger = false, _hintSeen = false;

  /// 鼠标拖拽走 Listener 原始指针事件，不进手势竞技场：外层播放器控制条
  /// 的 tap/double-tap 识别器会在竞技场里抢走鼠标 drag（触摸不会）。
  bool _mouseDragging = false;
  double _mouseDrag = 0;
  DateTime? _mouseStartTime;

  /// 0 absent, 1 on screen, 2 fading out. The overlay stays mounted while it
  /// fades so the opacity change can animate.
  int _hint = 0;
  Timer? _hideHint, _reportHint;

  Duration get _fadeTime =>
      MediaQuery.disableAnimationsOf(context) ? Duration.zero : _fade;

  @override
  void initState() {
    super.initState();
    if (widget.hintText != null) {
      _hint = 1;
      _countDownHint();
    }
  }

  @override
  void didUpdateWidget(covariant EpisodeSwipeArea oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.hintText == oldWidget.hintText) return;
    if (widget.hintText == null) {
      // Casting, floating or an error took the picture away mid-hint. Retire it
      // as spent: a hint that pops back after the next episode loads reads as a
      // bug, and it would otherwise render as an empty pill without its text.
      _retireHint();
      return;
    }
    // The page withholds the hint until playback is ready, so the text can
    // arrive after this widget's first build.
    if (_hint == 0 && !_hintSeen) {
      setState(() => _hint = 1);
      _countDownHint();
    }
  }

  void _countDownHint() {
    _hideHint?.cancel();
    _hideHint = Timer(widget.hintDuration, () {
      if (!mounted || _hint == 0) return;
      setState(() => _hint = 2);
      _reportHint?.cancel();
      _reportHint = Timer(_fadeTime, _retireHint);
    });
  }

  void _retireHint() {
    _hideHint?.cancel();
    _reportHint?.cancel();
    if (!mounted || _hintSeen) return;
    setState(() {
      _hint = 0;
      _hintSeen = true;
    });
    widget.onHintSeen?.call();
  }

  void _onStart(DragStartDetails details) {
    _drag = 0;
    _finger = EpisodeSwipeArea.fromFinger(details.kind);
  }

  void _onUpdate(DragUpdateDetails details) {
    if (_finger) _drag += details.delta.dy;
  }

  void _onMouseDown(PointerDownEvent event) {
    if (!widget.allowMouse ||
        event.kind != PointerDeviceKind.mouse ||
        event.buttons & kPrimaryMouseButton == 0) {
      return;
    }
    _mouseDragging = true;
    _mouseDrag = 0;
    _mouseStartTime = DateTime.now();
  }

  void _onMouseMove(PointerMoveEvent event) {
    if (_mouseDragging) _mouseDrag += event.delta.dy;
  }

  void _onMouseUp(PointerUpEvent event) {
    if (!_mouseDragging) return;
    final drag = _mouseDrag;
    final elapsed = _mouseStartTime == null
        ? Duration.zero
        : DateTime.now().difference(_mouseStartTime!);
    _mouseDragging = false;
    _mouseDrag = 0;
    _mouseStartTime = null;
    final speed = elapsed.inMilliseconds == 0
        ? 0.0
        : drag.abs() / (elapsed.inMilliseconds / 1000);
    if (drag.abs() <= EpisodeSwipeArea.dragThreshold &&
        speed <= EpisodeSwipeArea.flingThreshold) {
      return;
    }
    final offset = drag < 0 ? 1 : -1;
    if (widget.blocked()) {
      widget.onBlocked?.call(offset);
      return;
    }
    if (_hint != 0) _retireHint();
    widget.onStep(offset);
  }

  void _onEnd(DragEndDetails details) {
    if (!_finger) return;
    _finger = false;
    final velocity = details.primaryVelocity ?? 0;
    if (_drag.abs() <= EpisodeSwipeArea.dragThreshold &&
        velocity.abs() <= EpisodeSwipeArea.flingThreshold) {
      return;
    }
    // A flick can report no distance, so its velocity alone carries direction.
    final offset = (_drag == 0 ? velocity : _drag) < 0 ? 1 : -1;
    if (widget.blocked()) {
      widget.onBlocked?.call(offset);
      return;
    }
    if (_hint != 0) _retireHint();
    widget.onStep(offset);
  }

  @override
  void dispose() {
    _hideHint?.cancel();
    _reportHint?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Stack(
    fit: StackFit.expand,
    children: [
      Positioned.fill(
        child: Listener(
          onPointerDown: _onMouseDown,
          onPointerMove: _onMouseMove,
          onPointerUp: _onMouseUp,
          onPointerCancel: (_) {
            _mouseDragging = false;
            _mouseDrag = 0;
            _mouseStartTime = null;
          },
          child: GestureDetector(
            onVerticalDragStart: widget.drivesGesture ? _onStart : null,
            onVerticalDragUpdate: widget.drivesGesture ? _onUpdate : null,
            onVerticalDragEnd: widget.drivesGesture ? _onEnd : null,
            child: widget.child,
          ),
        ),
      ),
      if (_hint != 0)
        Positioned.fill(
          child: IgnorePointer(
            child: AnimatedOpacity(
              duration: _fadeTime,
              opacity: _hint == 1 ? 1 : 0,
              child: Align(
                alignment: const Alignment(0, -0.42),
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    color: Colors.black.withValues(alpha: 0.55),
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 14,
                      vertical: 8,
                    ),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const Icon(
                          Icons.swap_vert,
                          color: Colors.white70,
                          size: 18,
                        ),
                        const SizedBox(width: 6),
                        Text(
                          widget.hintText ?? '',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 14,
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ),
    ],
  );
}
