// End-to-end route tests for the single-episode hop
// (`/novel/player/video_model/v1/`, aligned with hongguo-android
// MobilePlayerV5.requestSingle post-88d24d5). The route leads the extended
// ladder right after the single-tab v5 GET; the explicit current set must
// not include it.
import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';
import 'package:test/test.dart';

const vid = '123';

Map<String, dynamic> singleModel() => {
  'video_list': {
    'video_1': {
      'codec_type': 'h264',
      'definition': '480p',
      'vwidth': 480,
      'vheight': 854,
      'main_url': 'https://a.fqnovelvod.com/single.mp4',
      'size': 3456,
    },
  },
};

/// The single hop's `data` shapes:
/// - default: `data.video_model` carries the model (object / JSON string /
///   base64 string);
/// - flattened: the model fields sit directly on `data` (web modelOfSingle's
///   flattened shape);
/// - fallbackOnly: no model and no inline list — just a `fallback_api` URL
///   for the second hop.
ResponseBody singleSuccess({required String encoding, required String shape}) {
  final model = singleModel();
  final Map<String, dynamic> data;
  switch (shape) {
    case 'model':
      final dynamic payload = switch (encoding) {
        'object' => model,
        'json-string' => jsonEncode(model),
        'base64' => base64Encode(utf8.encode(jsonEncode(model))),
        _ => throw ArgumentError(encoding),
      };
      data = {'video_model': payload};
    case 'flattened':
      data = {'video_list': model['video_list'], 'fallback_api': ''};
    case 'fallbackOnly':
      data = {'fallback_api': 'https://test.fqnovel.com/info'};
    default:
      throw ArgumentError(shape);
  }
  return ResponseBody.fromString(
    jsonEncode({'code': 0, 'data': data}),
    200,
  );
}

class SingleAdapter implements HttpClientAdapter {
  SingleAdapter({this.encoding = 'json-string', this.enabled = true});
  final String encoding;
  final bool enabled;
  String shape = 'model';
  final List<RequestOptions> requests = [];
  Uint8List? sentBody;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final p = options.uri.path;
    if (p.contains('player/video_model/v1/')) {
      if (stream != null) {
        sentBody = Uint8List.fromList([
          ...await stream.expand((b) => b).toList(),
        ]);
      }
      if (!enabled) return ResponseBody.fromString('', 200);
      // Header names are compared case-insensitively: the request carries
      // both signature families and the gzip marker, and the upstream
      // answers the exact header set it signed.
      final headers = options.headers.map(
        (k, v) => MapEntry(k.toLowerCase(), v),
      );
      for (final header in const [
        'x-khronos',
        'x-ss-req-ticket',
        'x-ss-stub',
        'x-gorgon',
        'x-argus',
        'x-ladon',
        'x-helios',
        'x-medusa',
        'content-encoding',
        'content-type',
      ]) {
        expect(headers[header], isNotNull, reason: header);
      }
      expect(headers['content-encoding'], 'gzip');
      expect(headers['content-type'], contains('application/json'));
      // The single hop moved onto the a-domain host with the player family
      // (MobilePlayerV5.kt:18).
      expect(options.uri.host, 'api5-normal-sinfonlinea.fqnovel.com');
      // The query keeps the official device-template order with `_rticket`
      // appended by the branch-0 search (MobilePlayerV5.deviceQuery), and the
      // req-ticket header must name the exact ticket that was signed.
      expect(options.uri.query, contains('&_rticket='));
      expect(
        options.uri.queryParameters['_rticket'],
        headers['x-ss-req-ticket'],
      );
      // `cdid` sits right before `channel`, mirroring the Kotlin insertion.
      final rawQuery = options.uri.query;
      expect(
        rawQuery.indexOf('cdid='),
        lessThan(rawQuery.indexOf('channel=')),
      );
      final query = options.uri.queryParameters;
      expect(query['ac'], 'wifi');
      expect(query['version_code'], '74332');
      expect(query['version_name'], '7.4.3.32');
      expect(query['pv_player'], '74332');
      // The full official device profile (AndroidPlaybackProfile.query()).
      expect(query['resolution'], '1920*1080');
      expect(query['dpi'], '280');
      expect(query['device_type'], 'PGT-AN10');
      expect(query['device_brand'], 'HONOR');
      expect(query['os_api'], '31');
      expect(query['os_version'], '12');
      expect(query['rom_version'], 'V417IR+release-keys');
      expect(query['host_abi'], 'arm64-v8a');
      expect(query['dragon_device_type'], 'phone');
      expect(query['compliance_status'], '0');
      expect(query['player_so_load'], '1');
      expect(query['is_android_pad_screen'], '0');
      expect(query['device_id'], '7661622467441478681');
      expect(query['iid'], '3912088544850522');
      expect(query['cdid'], 'fixed-cdid');
      if (egdi.isEmpty) {
        expect(query.containsKey('klink_egdi'), isFalse);
      } else {
        expect(query['klink_egdi'], egdi);
      }
      // gzip body: biz_param with seven fields + video_id, NO content_type.
      final body = utf8.decode(gzip.decode(sentBody!));
      final payload = jsonDecode(body) as Map<String, dynamic>;
      expect(payload['video_id'], vid);
      expect(payload.containsKey('content_type'), isFalse);
      final biz = payload['biz_param'] as Map<String, dynamic>;
      expect(biz['detail_page_version'], 0);
      expect(biz['device_level'], 1);
      expect(biz['need_all_video_definition'], isTrue);
      expect(biz['need_mp4_align'], isFalse);
      expect(biz['use_os_player'], isFalse);
      expect(biz['use_server_dns'], isFalse);
      expect(biz['video_platform'], 3);
      expect(biz.containsKey('caller_scene'), isFalse);
      return singleSuccess(encoding: encoding, shape: shape);
    }
    if (shape == 'fallbackOnly' && options.method == 'GET') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'video_info': {'Code': 0, 'data': singleModel()},
        }),
        200,
      );
    }
    // Other ladder hops answer empty; they fall through without a DioException.
    return ResponseBody.fromString('', 200);
  }

  String egdi = '';

  @override
  void close({bool force = false}) {}
}

class FixedDevices extends PlaybackDeviceRegistry {
  FixedDevices({this.egdi = ''}) : super(dio: Dio());
  final String egdi;
  @override
  Future<PlaybackDevice> get({CancelToken? cancelToken}) async =>
      PlaybackDevice(
        deviceId: '7661622467441478681',
        iid: '3912088544850522',
        cdid: 'fixed-cdid',
        egdi: egdi,
      );
}

VideoModelClient client(Dio dio, {required bool extended}) => VideoModelClient(
  dio: dio,
  devices: FixedDevices(),
  retry: NetworkRetry(delays: const [], maxRecoveries: 0),
  requestDeadline: const Duration(seconds: 8),
  builder: VideoRequestBuilder(
    protocol: AppSettings(
      playbackRouteSet: extended
          ? PlaybackRouteSet.extended
          : PlaybackRouteSet.current,
    ),
    deviceFactory: () => const {'ac': 'wifi'},
  ),
);

void main() {
  for (final encoding in const ['json-string', 'object', 'base64']) {
    test('扩展路由集：命中单集接口（video_model=$encoding）并产出播放轨', () async {
      final adapter = SingleAdapter(encoding: encoding);
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final track = await client(dio, extended: true).fetchTrack(vid);
      expect(track.url.toString(), 'https://a.fqnovelvod.com/single.mp4');
      expect(
        adapter.requests.any(
          (r) => r.uri.path.contains('player/video_model/v1/'),
        ),
        isTrue,
      );
    });
  }

  test('扩展路由集：单集接口的摊平形态（片源直接在 data 下）也可播', () async {
    final adapter = SingleAdapter()..shape = 'flattened';
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final track = await client(dio, extended: true).fetchTrack(vid);
    expect(track.url.toString(), 'https://a.fqnovelvod.com/single.mp4');
  });

  test('扩展路由集：单集接口 fallback_api 二跳取回片源', () async {
    final adapter = SingleAdapter()..shape = 'fallbackOnly';
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final track = await client(dio, extended: true).fetchTrack(vid);
    expect(track.url.toString(), 'https://a.fqnovelvod.com/single.mp4');
    final gets = adapter.requests
        .where((r) => r.method == 'GET')
        .where((r) => r.uri.host == 'test.fqnovel.com')
        .toList();
    expect(gets, hasLength(1), reason: 'fallback_api 二跳恰好一发');
  });

  test('注册下发 klink_egdi 时单集 query 必须带上，且值为注册值', () async {
    final adapter = SingleAdapter()..egdi = 'single-egdi-value';
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final track = await VideoModelClient(
      dio: dio,
      devices: FixedDevices(egdi: 'single-egdi-value'),
      retry: NetworkRetry(delays: const [], maxRecoveries: 0),
      requestDeadline: const Duration(seconds: 8),
      builder: VideoRequestBuilder(
        protocol: const AppSettings(
          playbackRouteSet: PlaybackRouteSet.extended,
        ),
        deviceFactory: () => const {'ac': 'wifi'},
      ),
    ).fetchTrack(vid);
    expect(track.url.toString(), 'https://a.fqnovelvod.com/single.mp4');
    expect(
      adapter.requests
          .firstWhere((r) => r.uri.path.contains('player/video_model/v1/'))
          .uri
          .queryParameters['klink_egdi'],
      'single-egdi-value',
    );
  });

  test('current 路由集：不发起单集请求', () async {
    final adapter = SingleAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    await expectLater(
      client(dio, extended: false).fetchTrack(vid),
      throwsA(anything),
    );
    expect(
      adapter.requests.any(
        (r) => r.uri.path.contains('player/video_model/v1/'),
      ),
      isFalse,
    );
  });
}
