import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/features/player_page.dart';

void main() {
  test('影院模式与紧凑屏的选集按钮走底部面板', () {
    expect(useEpisodeSheet(compact: false, theater: false), isFalse);
    expect(useEpisodeSheet(compact: false, theater: true), isTrue);
    expect(useEpisodeSheet(compact: true, theater: false), isTrue);
  });

  test('鼠标后退键只看 buttons 位掩码', () {
    expect(isBackMouseButton(kBackMouseButton), isTrue);
    expect(isBackMouseButton(kBackMouseButton | kPrimaryMouseButton), isTrue);
    expect(isBackMouseButton(kPrimaryMouseButton), isFalse);
    expect(isBackMouseButton(0), isFalse);
  });
}
