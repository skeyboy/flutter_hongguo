import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/platform/background/host_policy.dart';
import 'package:hongguo_app/platform/desktop_window.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  tearDown(() => debugDefaultTargetPlatformOverride = null);

  for (final host in [
    TargetPlatform.windows,
    TargetPlatform.linux,
    TargetPlatform.macOS,
  ]) {
    test('$host 桌面窗口控制可用且缺 plugin 时不抛', () async {
      debugDefaultTargetPlatformOverride = host;
      expect(desktopHost, isTrue);
      expect(DesktopWindow.supported, isTrue);
      await DesktopWindow.minimize();
      await DesktopWindow.toggleMaximize();
      await DesktopWindow.hide();
      await DesktopWindow.show();
      await DesktopWindow.setTitleBarHidden(true);
      await DesktopWindow.setTitleBarHidden(false);
      await DesktopWindow.startDrag();
      await DesktopWindow.fitVideoAspect(16 / 9);
      await DesktopWindow.resetVideoAspect();
    });
  }

  test('影院窗口按视频比例调高度，比例异常时保持原样', () {
    final bounds = Rect.fromLTWH(10, 20, 1280, 900);
    expect(videoFitBounds(bounds, 16 / 9)!.height, closeTo(720, 0.01));
    expect(videoFitBounds(bounds, 4 / 3)!.height, closeTo(960, 0.01));
    expect(videoFitBounds(bounds, 0), isNull);
    expect(videoFitBounds(bounds, double.nan), isNull);
    expect(videoFitBounds(bounds, 0.01), isNull);
  });

  test('移动端视为 no-op', () async {
    debugDefaultTargetPlatformOverride = TargetPlatform.android;
    expect(desktopHost, isFalse);
    expect(DesktopWindow.supported, isFalse);
    await DesktopWindow.minimize();
    await DesktopWindow.toggleMaximize();
  });
}
