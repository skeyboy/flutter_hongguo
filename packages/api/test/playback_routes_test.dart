import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';
import 'package:test/test.dart';

void main() {
  test('current 路由集保留旧三层顺序', () {
    final routes = playbackRoutes(
      webFirst: true,
      set: PlaybackRouteSet.current,
    );
    expect(routes.map((r) => r.id).toList(), [
      PlaybackRouteId.webPublic,
      PlaybackRouteId.appMultiV1,
      PlaybackRouteId.legacyPreload,
    ]);
  });

  test('app-first 只把官网层移到末尾，不改动 App 层相对顺序', () {
    final routes = playbackRoutes(
      webFirst: false,
      set: PlaybackRouteSet.current,
    );
    expect(routes.map((r) => r.id).toList(), [
      PlaybackRouteId.appMultiV1,
      PlaybackRouteId.legacyPreload,
      PlaybackRouteId.webPublic,
    ]);
  });

  test('扩展路由集为单集优先顺序，webFirst 与 app-first 只移动官网层', () {
    final webFirst = playbackRoutes(
      webFirst: true,
      set: PlaybackRouteSet.extended,
    );
    expect(webFirst.map((r) => r.id).toList(), [
      PlaybackRouteId.webPublic,
      PlaybackRouteId.appVideoTabV5,
      PlaybackRouteId.appSingleV1,
      PlaybackRouteId.appPlayerV5,
      PlaybackRouteId.legacyPreload,
      PlaybackRouteId.appMultiV1,
      PlaybackRouteId.appMultiV1Hl,
      PlaybackRouteId.webAnonymous,
    ]);
    final appFirst = playbackRoutes(
      webFirst: false,
      set: PlaybackRouteSet.extended,
    );
    expect(appFirst.map((r) => r.id).toList(), [
      PlaybackRouteId.appVideoTabV5,
      PlaybackRouteId.appSingleV1,
      PlaybackRouteId.appPlayerV5,
      PlaybackRouteId.legacyPreload,
      PlaybackRouteId.appMultiV1,
      PlaybackRouteId.appMultiV1Hl,
      PlaybackRouteId.webPublic,
      PlaybackRouteId.webAnonymous,
    ]);
    final alt = webFirst.singleWhere(
      (r) => r.id == PlaybackRouteId.appMultiV1Hl,
    );
    expect(alt.host, 'api5-normal-hl.fqnovel.com');
    expect(webFirst.every((r) => r.toString() == r.id.label), isTrue);
  });

  test('扩展路由集只暴露路由 ID 与换主机标记', () {
    final routes = playbackRoutes(
      webFirst: true,
      set: PlaybackRouteSet.extended,
    );
    expect(routes, hasLength(8));
    expect(
      routes.map((r) => r.id).toSet(),
      containsAll(<PlaybackRouteId>[
        PlaybackRouteId.appVideoTabV5,
        PlaybackRouteId.appPlayerV5,
        PlaybackRouteId.appSingleV1,
        PlaybackRouteId.appMultiV1Hl,
        PlaybackRouteId.webAnonymous,
      ]),
    );
  });

  test('换主机会重新签名，绝不复用旧签名头', () {
    final builder = VideoRequestBuilder(
      clockMillis: () => 1700000000123,
      deviceFactory: () => const {'ac': 'wifi'},
    );
    const device = PlaybackDevice(
      deviceId: '7661622467441478681',
      iid: '1234567890',
      cdid: 'cdid',
    );
    final primary = builder.build('7661622467441478682', device: device);
    final alternate = builder.build(
      '7661622467441478682',
      device: device,
      host: 'api5-normal-hl.fqnovel.com',
    );
    expect(primary.url, isNot(alternate.url));
    expect(alternate.url, contains('api5-normal-hl.fqnovel.com'));
    expect(primary.headers['x-gorgon'], isNot(alternate.headers['x-gorgon']));
    expect(primary.body, equals(alternate.body));
    expect(
      () => builder.build(
        '7661622467441478682',
        device: device,
        host: 'evil.example.com',
      ),
      throwsArgumentError,
    );
  });

  test('新配置与老配置默认使用扩展路由，显式 current 仍可保留', () {
    final settings = AppSettings.fromJson({'apiHost': 'api5-test.fqnovel.com'});
    expect(settings.detailSourceOrder, DetailSourceOrder.webFirst);
    expect(settings.identityPolicy, PlaybackIdentityPolicy.freshPerAsk);
    expect(settings.playbackRouteSet, PlaybackRouteSet.extended);
    expect(const AppSettings().playbackRouteSet, PlaybackRouteSet.extended);
    expect(
      AppSettings.fromJson({'playbackRouteSet': 'invalid'}).playbackRouteSet,
      PlaybackRouteSet.extended,
    );
    final current = AppSettings.fromJson({
      ...settings.toJson(),
      'playbackRouteSet': 'current',
    });
    expect(current.playbackRouteSet, PlaybackRouteSet.current);
    expect(
      AppSettings.fromJson(current.toJson()).playbackRouteSet,
      PlaybackRouteSet.current,
    );
    final roundTrip = AppSettings.fromJson(settings.toJson());
    expect(roundTrip.detailSourceOrder, DetailSourceOrder.webFirst);
    expect(
      AppSettings.fromJson({
        ...settings.toJson(),
        'detailSourceOrder': 'appFirst',
        'identityPolicy': 'reuseOnSuccess',
      }).playbackRouteSet,
      PlaybackRouteSet.extended,
    );
  });
}
