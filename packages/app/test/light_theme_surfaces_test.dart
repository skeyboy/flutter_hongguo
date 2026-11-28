import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_tv/hongguo_tv.dart';

/// 把播放器需要的回调收敛到一处，测试只关心主题/文字可读性。
TvPlayerSurface _surface({
  Key? key,
  required Widget video,
  bool busy = false,
}) {
  return TvPlayerSurface(
    key: key,
    video: video,
    title: '浅色主题播放器',
    playing: false,
    busy: busy,
    position: Duration.zero,
    duration: const Duration(minutes: 10),
    toggle: () {},
    previous: () {},
    next: () {},
    exit: () {},
    retry: () {},
    seek: (_) {},
    episodeLabels: const ['第 1 集'],
    episode: 0,
    selectEpisode: (_) {},
    quality: 'best',
    selectQuality: (_) {},
  );
}

/// 在给定亮度下渲染真正的 [TvPlayerSurface]，从其 video 子树探测它实际继承
/// 到的亮度、文字色与底色。video 位于控制层 Theme 之内，因此这里读到的就是
/// 播放器自己建立的 Theme，而不是外部测试 Theme。
Future<void> _probeSurface(
  WidgetTester tester,
  Brightness brightness, {
  required void Function(Brightness brightness, Color text, Color surface)
  inspect,
}) async {
  await tester.pumpWidget(
    MaterialApp(
      home: Theme(
        data: ThemeData(useMaterial3: true, brightness: brightness),
        child: Scaffold(
          body: _surface(
            video: Builder(
              builder: (context) {
                final theme = Theme.of(context);
                inspect(
                  theme.brightness,
                  DefaultTextStyle.of(context).style.color!,
                  theme.colorScheme.surface,
                );
                return const SizedBox.expand();
              },
            ),
          ),
        ),
      ),
    ),
  );
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('浅色主题下 TV 播放器控制层跟随父主题且文字/底色可读', (tester) async {
    Brightness? observedBrightness;
    Color? observedText;
    Color? observedSurface;
    await _probeSurface(
      tester,
      Brightness.light,
      inspect: (brightness, text, surface) {
        observedBrightness = brightness;
        observedText = text;
        observedSurface = surface;
      },
    );

    expect(
      observedBrightness,
      Brightness.light,
      reason: '播放器不能再强制深色，必须跟随父主题亮度',
    );
    expect(observedText, isNotNull);
    expect(observedSurface, isNotNull);
    // 浅色下必须是深字亮底；白底白字 / 深底黑字都会让其中一个断言失败。
    expect(
      observedText!.computeLuminance(),
      lessThan(0.30),
      reason: '浅色主题的控制条文字应为深色',
    );
    expect(
      observedSurface!.computeLuminance(),
      greaterThan(0.60),
      reason: '浅色主题的控制条底色应为亮色',
    );
  });

  testWidgets('深色主题下 TV 播放器控制层仍是原来的亮字深底', (tester) async {
    Brightness? observedBrightness;
    Color? observedText;
    await _probeSurface(
      tester,
      Brightness.dark,
      inspect: (brightness, text, surface) {
        observedBrightness = brightness;
        observedText = text;
      },
    );

    expect(observedBrightness, Brightness.dark);
    expect(observedText, Colors.white, reason: '深色模式保持原来的白字');
  });

  test('三处强制深色覆盖已移除，改为跟随 Theme.of(context).brightness', () {
    final surface = File('../tv/lib/src/player_surface.dart').readAsStringSync();
    final detail = File(
      'lib/features/tv/tv_detail_page.dart',
    ).readAsStringSync();
    final player = File('lib/features/player_page.dart').readAsStringSync();

    final sources = {
      'player_surface.dart': surface,
      'tv_detail_page.dart': detail,
      'player_page.dart': player,
    };
    sources.forEach((name, source) {
      expect(
        source.contains('ThemeData.dark('),
        isFalse,
        reason: '$name 不应再强制深色覆盖',
      );
      expect(
        source,
        contains('Theme.of(context)'),
        reason: '$name 应跟随父主题',
      );
    });

    // 播放器控制条底色/文字按亮度取值，视频画面仍由传入的 video 保持深色。
    expect(surface, contains('brightness'));
    expect(surface, contains('overlayText'));
    expect(surface, contains('overlayScrim'));

    // 详情页背景不再是无条件硬编码的深色。
    expect(
      detail,
      contains(
        'backgroundColor: Theme.of(context).brightness == Brightness.dark',
      ),
    );
    expect(detail, contains('dark ? const Color(0x6E000000)'));

    // 播放页 playbackTheme 不再对 macOS 特殊强制深色。
    expect(
      player,
      contains('ThemeData get playbackTheme => Theme.of(context);'),
    );
  });
}
