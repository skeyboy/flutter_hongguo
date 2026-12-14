import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/playback/video_fit.dart';

/// Reads the fit policy under an explicit viewport and video size.
Future<BoxFit> fitFor(
  WidgetTester tester,
  Size size, {
  int? width,
  int? height,
}) async {
  late BoxFit fit;
  await tester.pumpWidget(
    MediaQuery(
      data: MediaQueryData(size: size),
      child: Builder(
        builder: (context) {
          fit = adaptiveVideoFit(
            context,
            videoWidth: width,
            videoHeight: height,
          );
          return const SizedBox.shrink();
        },
      ),
    ),
  );
  return fit;
}

void main() {
  testWidgets('tall phone with a 9:16 drama keeps the whole frame', (
    tester,
  ) async {
    // 390x844 ≈ 9:19.5. Cover would lose ~18% of the 9:16 frame's width.
    expect(
      await fitFor(tester, const Size(390, 844), width: 1080, height: 1920),
      BoxFit.contain,
    );
  });

  testWidgets('tall phone with a slightly taller drama still keeps the frame', (
    tester,
  ) async {
    // Even a 9:21 source would lose ~11% of its width on this viewport.
    expect(
      await fitFor(tester, const Size(360, 800), width: 1080, height: 2520),
      BoxFit.contain,
    );
  });

  testWidgets('landscape viewport keeps a portrait frame whole', (tester) async {
    expect(
      await fitFor(tester, const Size(844, 390), width: 1080, height: 1920),
      BoxFit.contain,
    );
  });

  testWidgets('wide screen with a 16:9 video keeps the frame whole', (
    tester,
  ) async {
    expect(
      await fitFor(tester, const Size(844, 390), width: 1920, height: 1080),
      BoxFit.contain,
    );
  });

  testWidgets('near-matching aspect may fill with an imperceptible crop', (
    tester,
  ) async {
    // 405x720 = 9:16 exactly: no crop at all.
    expect(
      await fitFor(tester, const Size(405, 720), width: 1080, height: 1920),
      BoxFit.cover,
    );
    // 400x720 crops ~1.2%: still within the safe tolerance.
    expect(
      await fitFor(tester, const Size(400, 720), width: 1080, height: 1920),
      BoxFit.cover,
    );
  });

  testWidgets('unknown video size falls back to contain', (tester) async {
    expect(await fitFor(tester, const Size(390, 844)), BoxFit.contain);
    expect(
      await fitFor(tester, const Size(390, 844), width: 0, height: 1920),
      BoxFit.contain,
    );
  });

  testWidgets('zero-sized viewport falls back to contain', (tester) async {
    expect(
      await fitFor(tester, Size.zero, width: 1080, height: 1920),
      BoxFit.contain,
    );
  });
}
