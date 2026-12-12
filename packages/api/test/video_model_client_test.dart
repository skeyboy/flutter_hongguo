import 'dart:convert';
import 'dart:async';
import 'dart:io' show zlib;
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';
import 'package:test/test.dart';

/// The registration is its own hop against its own endpoint, covered by
/// playback_device_test.dart. The player tests below pin it so their request
/// counts stay about the two player hops.
class FixedDevices extends PlaybackDeviceRegistry {
  static const device = PlaybackDevice(
    deviceId: '7661622467441478681',
    iid: '3912088544850522',
    cdid: 'fixed-cdid',
  );
  FixedDevices() : super(dio: Dio());
  @override
  Future<PlaybackDevice> get({CancelToken? cancelToken}) async => device;
}

/// A registration that hands out a different pair on every ask, so a test can
/// see which identity each attempt carried.
class RotatingDevices extends PlaybackDeviceRegistry {
  RotatingDevices() : super(dio: Dio());
  int issued = 0;
  @override
  Future<PlaybackDevice> get({CancelToken? cancelToken}) async =>
      _pair(issued++);

  static PlaybackDevice _pair(int serial) => PlaybackDevice(
    deviceId: '76616224674414${serial.toString().padLeft(4, '0')}',
    iid: '39120885448${serial.toString().padLeft(4, '0')}',
    cdid: 'rotating-cdid',
  );
}

class FakeAdapter implements HttpClientAdapter {
  /// The value of `video_model.fallback_api`, unless [model] replaces the whole
  /// inlined model.
  FakeAdapter(this.fallback, {this.model});
  final dynamic fallback;
  final Map<String, dynamic>? model;
  final List<RequestOptions> requests = [];
  Uint8List? sentBody;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.method != 'POST') {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'video_info': {
            'Code': 0,
            'data': {
              'video_list': {
                'video_1': {
                  'codec_type': 'h264',
                  'definition': '720p',
                  'vwidth': 720,
                  'vheight': 1280,
                  'main_url': 'https://a.qznovelvod.com/test.mp4',
                  'size': 1234,
                },
              },
            },
          },
        }),
        200,
      );
    }
    sentBody = Uint8List.fromList([
      if (requestStream != null)
        ...await requestStream.expand((b) => b).toList(),
    ]);
    return ResponseBody.fromString(
      jsonEncode({
        'code': 0,
        'data': {
          '123': {
            'video_model': jsonEncode(model ?? {'fallback_api': fallback}),
          },
        },
      }),
      200,
    );
  }

  RequestOptions get playerRequest =>
      requests.firstWhere((options) => options.method == 'POST');

  @override
  void close({bool force = false}) {}
}

class VideoDeadlineAdapter implements HttpClientAdapter {
  final inner = FakeAdapter('https://test.fqnovel.com/info');
  final cancelled = Completer<void>();
  int calls = 0;
  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancel,
  ) async {
    if (++calls == 1) {
      await Future<void>.delayed(const Duration(milliseconds: 30));
      return inner.fetch(options, stream, cancel);
    }
    cancel?.then((_) {
      if (!cancelled.isCompleted) cancelled.complete();
    });
    return Completer<ResponseBody>().future;
  }

  @override
  void close({bool force = false}) {}
}

/// Upstream's real flake on both metadata hops: HTTP 200 with no bytes, or a
/// body cut off mid-write. The hops are told apart by method because a recovery
/// repeats one of them.
class ThinBodyAdapter implements HttpClientAdapter {
  ThinBodyAdapter({this.emptyPosts = 0, this.emptyGets = 0, this.cutGets = 0});
  final int emptyPosts;
  final int emptyGets;
  final int cutGets;
  final List<RequestOptions> requests = [];
  int _posts = 0;
  int _gets = 0;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (options.method == 'POST') {
      if (++_posts <= emptyPosts) return ResponseBody.fromString('', 200);
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'data': {
            '123': {
              'video_model': jsonEncode({
                'fallback_api': 'https://test.fqnovel.com/info',
              }),
            },
          },
        }),
        200,
      );
    }
    if (++_gets <= emptyGets) return ResponseBody.fromString('', 200);
    final body = jsonEncode({
      'code': 0,
      'video_info': {
        'Code': 0,
        'data': {
          'video_list': {
            'video_1': {
              'codec_type': 'h264',
              'definition': '720p',
              'vwidth': 720,
              'vheight': 1280,
              'main_url': 'https://a.qznovelvod.com/test.mp4',
              'size': 1234,
            },
          },
        },
      },
    });
    if (_gets <= cutGets) {
      return ResponseBody.fromString(body.substring(0, 24), 200);
    }
    return ResponseBody.fromString(body, 200);
  }

  @override
  void close({bool force = false}) {}
}

/// One player answer, for the shapes that are a real refusal rather than a
/// missing answer.
class PlayerAnswerAdapter implements HttpClientAdapter {
  PlayerAnswerAdapter(this.answer);
  final Map<String, Object?> answer;
  final List<RequestOptions> requests = [];

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    return ResponseBody.fromString(jsonEncode(answer), 200);
  }

  @override
  void close({bool force = false}) {}
}

/// 按 v5 路由的路径分别应答，并留下每个 [RequestOptions] 以便断言签出的
/// URL query。player / video_tab 是否给出答案分别由开关控制，让测试能把某
/// 一条路由单独推到线上（另一条先返回 null，交给下一条救场）。不用 method
/// 区分是因为 appMultiV1 与 v5 player 同为 POST，只有路径不同。
class V5EgdiAdapter implements HttpClientAdapter {
  V5EgdiAdapter({this.player = false, this.videoTab = false});
  final bool player;
  final bool videoTab;
  final List<RequestOptions> requests = [];

  static String _model() => jsonEncode({
    'video_list': [row(720)],
  });

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? requestStream,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    final path = options.uri.path;
    if (path.contains('/player/v1')) {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'data': player
              ? {
                  '1004': {
                    '123': {'video_model': _model()},
                  },
                }
              : <String, Object?>{},
        }),
        200,
      );
    }
    if (path.contains('/video_tab/')) {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'data': videoTab
              ? {
                  'video_model_data': {
                    '123': {'video_model': _model()},
                  },
                }
              : <String, Object?>{},
        }),
        200,
      );
    }
    // 其余路由不给答案，保证先命中正在测的那条 v5 路由。
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'data': <String, Object?>{}}),
      200,
    );
  }

  RequestOptions get v5Player =>
      requests.firstWhere((options) => options.uri.path.contains('/player/v1'));
  RequestOptions get v5Tab => requests.firstWhere(
    (options) => options.uri.path.contains('/video_tab/'),
  );

  @override
  void close({bool force = false}) {}
}

class _FixedIdentity extends PlaybackDeviceRegistry {
  _FixedIdentity(this.identity) : super(dio: Dio());
  final PlaybackDevice identity;
  @override
  Future<PlaybackDevice> get({CancelToken? cancelToken}) async => identity;
}

/// v5 player/v1 空响应、legacy multi_video_model/v1/ 给出答案：证明
/// appPlayerV5 在同一身份下按 88d24d5 的 LEGACY_MULTI 语义补发 legacy 变体。
class LegacyRetryAdapter implements HttpClientAdapter {
  final List<RequestOptions> requests = [];
  final Map<int, Uint8List> bodies = {};

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? stream,
    Future<void>? cancelFuture,
  ) async {
    final index = requests.length;
    requests.add(options);
    if (stream != null && options.uri.path.contains('multi_video_model')) {
      bodies[index] = Uint8List.fromList([
        ...await stream.expand((b) => b).toList(),
      ]);
    }
    if (options.uri.path.contains('multi_video_model/v1/')) {
      return ResponseBody.fromString(
        jsonEncode({
          'code': 0,
          'data': {
            '1004': {
              '123': {
                'video_model': jsonEncode({
                  'video_list': [row(720)],
                }),
              },
            },
          },
        }),
        200,
      );
    }
    // player/v1 与其余路由都不给答案。
    return ResponseBody.fromString(
      jsonEncode({'code': 0, 'data': <String, Object?>{}}),
      200,
    );
  }

  @override
  void close({bool force = false}) {}
}

Map<String, dynamic> row(int px) => {
  'codec_type': 'h264',
  'definition': '${px}p',
  'vwidth': px,
  'vheight': px * 2,
  'main_url': 'https://a.qznovelvod.com/$px.mp4',
  'size': 1234,
};

void main() {
  VideoRequestBuilder builder() => VideoRequestBuilder(
    protocol: const AppSettings(playbackRouteSet: PlaybackRouteSet.current),
    clockMillis: () => 1700000000123,
    deviceFactory: () => {
      'ac': 'wifi',
      'version_name': '7.1.3.32',
      'resolution': '1280*2772',
    },
  );
  VideoModelClient model(
    Dio dio, {
    NetworkRetry? retry,
    Duration? requestDeadline,
  }) => VideoModelClient(
    dio: dio,
    builder: builder(),
    devices: FixedDevices(),
    retry: retry,
    requestDeadline: requestDeadline ?? const Duration(seconds: 12),
    // 本文件的测试只覆盖 App 取址层的既有请求形态；官网与旧接口层的
    // 行为由 video_source_layers_test.dart 单独覆盖。
    useWebSource: false,
    useLegacySource: false,
  );
  test('simultaneous qualities and track share both metadata hops', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final client = model(dio);
    await Future.wait<Object>([
      client.fetchTrack('123'),
      client.fetchQualities('123'),
    ]);
    expect(adapter.requests, hasLength(2));
  });
  test(
    'video metadata fallback uses the same deadline and is cancelled',
    () async {
      final adapter = VideoDeadlineAdapter();
      final dio = Dio()..httpClientAdapter = adapter;
      addTearDown(dio.close);
      final client = VideoModelClient(
        dio: dio,
        useWebSource: false,
        useLegacySource: false,
        builder: builder(),
        devices: FixedDevices(),
        requestDeadline: const Duration(milliseconds: 120),
      );
      await expectLater(
        client.fetchTrack('123'),
        throwsA(isA<MetadataDeadlineExceeded>()),
      );
      expect(adapter.calls, 2);
      await adapter.cancelled.future.timeout(const Duration(seconds: 1));
    },
  );
  test('an empty 200 on either metadata hop is recovered before the viewer sees it', () async {
    final adapter = ThinBodyAdapter(emptyPosts: 1, emptyGets: 1);
    final dio = Dio()..httpClientAdapter = adapter;
    final track = await model(
      dio,
      retry: NetworkRetry(wait: (_) async {}),
    ).fetchTrack('123');
    expect(track.url.toString(), 'https://a.qznovelvod.com/test.mp4');
    // One empty answer and one filled answer per hop.
    expect(adapter.requests, hasLength(4));
    dio.close();
  });
  test(
    'a body cut off mid-write is the same missing answer, and is retried',
    () async {
      final adapter = ThinBodyAdapter(cutGets: 1);
      final dio = Dio()..httpClientAdapter = adapter;
      final track = await model(
        dio,
        retry: NetworkRetry(wait: (_) async {}),
      ).fetchTrack('123');
      expect(track.url.toString(), 'https://a.qznovelvod.com/test.mp4');
      expect(adapter.requests, hasLength(3));
      dio.close();
    },
  );
  test('an upstream that never fills answers in the viewer language', () async {
    final adapter = ThinBodyAdapter(emptyPosts: 99);
    final dio = Dio()..httpClientAdapter = adapter;
    final client = model(dio, retry: NetworkRetry(wait: (_) async {}));
    // What used to reach the player overlay was
    // `FormatException: Unexpected end of input (at character 1)`.
    Object? failure;
    try {
      await client.fetchTrack('123');
    } catch (error) {
      failure = error;
    }
    expect(failure, isNot(isA<FormatException>()));
    expect(
      failure,
      isA<IncompleteCatalogResponse>().having(
        (IncompleteCatalogResponse e) => '$e',
        'message',
        '播放信息未返回数据，请稍后重试',
      ),
    );
    // The first answer plus the two bounded recoveries, and no second hop.
    expect(adapter.requests, hasLength(3));
    dio.close();
  });
  test(
    'a recovery that got nothing asks again with a registration never spent',
    () async {
      final adapter = ThinBodyAdapter(emptyPosts: 1);
      final dio = Dio()..httpClientAdapter = adapter;
      final devices = RotatingDevices();
      final track = await VideoModelClient(
        dio: dio,
        useWebSource: false,
        useLegacySource: false,
        builder: builder(),
        devices: devices,
        retry: NetworkRetry(wait: (_) async {}),
      ).fetchTrack('123');
      expect(track.url.toString(), 'https://a.qznovelvod.com/test.mp4');
      // The empty answer is keyed to the pair it refused, so the next try asks
      // with a registration this process did not have before.
      expect(devices.issued, 2);
      final posts = adapter.requests
          .where((request) => request.method == 'POST')
          .toList();
      expect(posts, hasLength(2));
      expect(
        posts[1].uri.queryParameters['device_id'],
        isNot(posts[0].uri.queryParameters['device_id']),
      );
      dio.close();
    },
  );
  test('an answer on the first try costs no second registration', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    final devices = RotatingDevices();
    await VideoModelClient(
      dio: dio,
      useWebSource: false,
      useLegacySource: false,
      builder: builder(),
      devices: devices,
    ).fetchTrack('123');
    expect(devices.issued, 1);
    dio.close();
  });
  test('a kept answer is reused without registering or asking again', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    final devices = RotatingDevices();
    final client = VideoModelClient(
      dio: dio,
      useWebSource: false,
      useLegacySource: false,
      builder: builder(),
      devices: devices,
    );
    final first = await client.fetchTrack('123');
    final again = await client.fetchTrack('123');
    final qualities = await client.fetchQualities('123');
    expect(again.url, first.url);
    expect(qualities, isNotEmpty);
    // One registration and one player POST for the whole session: this is
    // what a batch queue and the next online play now share instead of each
    // asking the upstream per episode.
    expect(devices.issued, 1);
    expect(
      adapter.requests.where((request) => request.method == 'POST'),
      hasLength(1),
    );
    dio.close();
  });
  test(
    'an answer dropped from the shared table is asked from upstream again',
    () async {
      final adapter = FakeAdapter('https://test.fqnovel.com/info');
      final dio = Dio()..httpClientAdapter = adapter;
      final devices = RotatingDevices();
      // The runtime holds this one table and empties a vid from it when
      // MediaCache.evict deletes the file that was resolved from it.
      final kept = <String, PlaybackInfoEntry>{};
      final client = VideoModelClient(
        dio: dio,
        useWebSource: false,
        useLegacySource: false,
        builder: builder(),
        devices: devices,
        info: kept,
      );
      await client.fetchTrack('123');
      await client.fetchTrack('123');
      expect(devices.issued, 1);
      kept.remove('123');
      await client.fetchTrack('123');
      expect(devices.issued, 2);
      dio.close();
    },
  );
  test('a kept answer expires on its own', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    final devices = RotatingDevices();
    var clock = DateTime(2026, 11, 6, 12);
    final client = VideoModelClient(
      dio: dio,
      useWebSource: false,
      useLegacySource: false,
      builder: builder(),
      devices: devices,
      now: () => clock,
      trackTtl: const Duration(minutes: 3),
    );
    await client.fetchTrack('123');
    await client.fetchTrack('123');
    expect(devices.issued, 1, reason: 'the second ask rode the kept answer');
    clock = clock.add(const Duration(minutes: 4));
    await client.fetchTrack('123');
    expect(
      devices.issued,
      2,
      reason: 'past the TTL the upstream is asked again',
    );
    dio.close();
  });
  test('the shared table stops at its ceiling', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    final devices = RotatingDevices();
    final clock = DateTime(2026, 11, 6, 12);
    // Full before anything ages out, which is what a long batch does: every
    // episode is answered inside the TTL of the first one.
    final kept = <String, PlaybackInfoEntry>{
      for (var n = 0; n < 256; n++)
        'fill$n': (
          expires: clock.add(Duration(seconds: 600 + n)),
          value: const <String, dynamic>{'kept': 0},
        ),
    };
    final client = VideoModelClient(
      dio: dio,
      useWebSource: false,
      useLegacySource: false,
      builder: builder(),
      devices: devices,
      now: () => clock,
      info: kept,
    );
    await client.fetchTrack('123');
    expect(
      kept.length,
      256,
      reason: 'the table does not grow past its ceiling',
    );
    expect(
      kept.containsKey('fill0'),
      isFalse,
      reason: 'the answer closest to its own end went first',
    );
    expect(kept['123']!.value, isNotEmpty);
    dio.close();
  });
  test('the player hop recovers over a wider window than a catalog hop', () {
    final catalog = NetworkRetry();
    final playback = VideoModelClient.playbackRetry();
    expect(catalog.maxRecoveries, 2);
    expect(playback.maxRecoveries, 3);
    expect(playback.delays, hasLength(3));
    final spread = playback.delays.fold<Duration>(
      Duration.zero,
      (a, b) => a + b,
    );
    // The block this hop is recovered from lasts seconds, not the ~1s a catalog
    // recovery spreads out, so the last try must not be reached inside that.
    expect(spread.inMilliseconds, greaterThanOrEqualTo(5000));
  });
  test(
    'an envelope with no data is the same soft block, and is retried',
    () async {
      final adapter = PlayerAnswerAdapter({'code': 0, 'data': <Object?>[]});
      final dio = Dio()..httpClientAdapter = adapter;
      await expectLater(
        model(dio, retry: NetworkRetry(wait: (_) async {})).fetchTrack('123'),
        throwsA(
          isA<IncompleteCatalogResponse>().having(
            (IncompleteCatalogResponse e) => '$e',
            'message',
            '播放信息未返回数据，请稍后重试',
          ),
        ),
      );
      expect(adapter.requests, hasLength(3));
      dio.close();
    },
  );
  test(
    'an episode the player declined stops without repeating the request',
    () async {
      final adapter = PlayerAnswerAdapter({
        'code': 0,
        'data': {'123': {}},
      });
      final dio = Dio()..httpClientAdapter = adapter;
      await expectLater(
        model(dio).fetchTrack('123'),
        throwsA(
          isA<PlaybackUnavailable>().having(
            (PlaybackUnavailable e) => '$e',
            'message',
            '这一集暂时没有可播的片源，请稍后重试或换一集',
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
      dio.close();
    },
  );
  test(
    'a business code inside the envelope is refused in the viewer language',
    () async {
      final adapter = PlayerAnswerAdapter({
        'code': 0,
        'Code': 7,
        'data': {
          '123': {
            'video_model': jsonEncode({
              'video_list': [row(720)],
            }),
          },
        },
      });
      final dio = Dio()..httpClientAdapter = adapter;
      await expectLater(
        model(dio).fetchTrack('123'),
        throwsA(
          isA<PlaybackUnavailable>().having(
            (PlaybackUnavailable e) => '$e',
            'message',
            '这一集暂时不能播放，请稍后重试或换一集',
          ),
        ),
      );
      expect(adapter.requests, hasLength(1));
      dio.close();
    },
  );
  test('tracks inlined in video_model are used without a second hop', () async {
    final adapter = FakeAdapter(
      null,
      model: {
        'video_list': [row(720), row(360)],
        'key_seed': '',
      },
    );
    final dio = Dio()..httpClientAdapter = adapter;
    final client = model(dio);
    final track = await client.fetchTrack('123');
    expect(track.url.toString(), 'https://a.qznovelvod.com/720.mp4');
    expect(adapter.requests.map((options) => options.method).toList(), [
      'POST',
    ], reason: 'the inlined list must not ask the fallback_api');
    expect((await client.fetchQualities('123')).map((q) => q.value), [
      'best',
      '720p',
      '360p',
    ]);
    expect(adapter.requests.map((options) => options.method).toSet(), {
      'POST',
    }, reason: 'the inlined list must not ask the fallback_api');
    dio.close();
  });
  test('quality options are real compatible resolutions, deduplicated and free of media secrets', () {
    Map<String, dynamic> sized(int size, String codec, String url) => {
      'codec_type': codec,
      'definition': '${size}p',
      'vwidth': size,
      'vheight': size * 2,
      'main_url': url,
    };
    final options = VideoModelClient.availableQualities({
      'video_list': {
        '360': sized(360, 'h264', 'https://a.qznovelvod.com/360.mp4'),
        '720': sized(720, 'h264', 'https://a.qznovelvod.com/720.mp4'),
        '720hevc': sized(720, 'hevc', 'https://a.qznovelvod.com/hevc.mp4'),
        '1080av1': sized(1080, 'av1', 'https://a.qznovelvod.com/av1.mp4'),
        '1440bad': sized(1440, 'h264', 'https://untrusted.example/test.mp4'),
      },
    });
    expect(options.map((q) => q.value), ['best', '720p', '360p']);
    expect(options[1].width, 720);
    expect(options[1].height, 1440);
  });
  test('quality metadata without dimensions offers automatic rather than guessed resolutions', () {
    final options = VideoModelClient.availableQualities({
      'video_list': {
        'unknown': {
          'codec_type': 'h264',
          'main_url': 'https://a.qznovelvod.com/test.mp4',
        },
      },
    });
    expect(options.map((q) => q.value), ['best']);
  });
  test('one row with an empty nested envelope keeps the other resolutions on offer', () {
    final options = VideoModelClient.availableQualities({
      'video_list': {
        '720': {
          'codec_type': 'h264',
          'definition': '720p',
          'vwidth': 720,
          'vheight': 1280,
          'encrypt_info': '',
          'main_url': 'https://a.qznovelvod.com/720.mp4',
        },
        '360': {
          'codec_type': 'h264',
          'definition': '360p',
          'vwidth': 360,
          'vheight': 640,
          'video_meta': '{"codec_type":"h2',
          'main_url': 'https://a.qznovelvod.com/360.mp4',
        },
      },
    });
    expect(options.map((q) => q.value), ['best', '720p', '360p']);
  });
  test('quality discovery reuses the anonymous video info request', () async {
    final adapter = FakeAdapter('https://test.fqnovel.com/info');
    final dio = Dio()..httpClientAdapter = adapter;
    final options = await model(dio).fetchQualities('123');
    expect(options.map((q) => q.value), ['best', '720p']);
    expect(adapter.requests.length, 2);
    dio.close();
  });
  test('query encoding matches urllib quote safe set', () {
    expect(
      encodeQueryPart("玄幻 !'()*~"),
      '%E7%8E%84%E5%B9%BB%20%21%27%28%29%2A~',
    );
    // The player's own encoder leaves `*` in the query bytes, and this hop
    // signs over the bytes it received, so `%2A` there is a different request.
    expect(
      encodeQueryPart("玄幻 !'()*~", keepLiteralStar: true),
      '%E7%8E%84%E5%B9%BB%20%21%27%28%29*~',
    );
  });
  test(
    'the player request carries the registered identity and its signature',
    () {
      final request = builder().build('123', device: FixedDevices.device);
      expect(request.url, contains('resolution=1280*2772'));
      // The fixed template first, then the identity the platform handed out.
      expect(
        request.url.indexOf('device_id='),
        greaterThan(request.url.indexOf('resolution=')),
      );
      expect(request.url, contains('device_id=7661622467441478681'));
      expect(request.url, contains('iid=3912088544850522'));
      expect(request.url, contains('cdid='));
      expect(request.url, contains('ts=1700000000'));
      final ticket = int.parse(
        RegExp('_rticket=(\\d+)').firstMatch(request.url)!.group(1)!,
      );
      // `_rticket` is the field the signature search rolls, so it stays inside
      // the run the builder is allowed to take.
      expect(ticket, inInclusiveRange(1700000000123, 1700000000123 + 127));
      expect(request.headers['x-ss-req-ticket'], '$ticket');
      expect(request.headers['x-khronos'], '1700000000');
      for (final name in [
        'x-gorgon',
        'x-khronos',
        'x-ladon',
        'x-argus',
        'x-helios',
        'x-medusa',
      ]) {
        expect(request.headers[name], isNotEmpty, reason: name);
      }
      expect(request.headers['x-tt-store-region'], 'cn');
      expect(request.headers['x-tt-store-region-src'], 'did');
      // The branch is a function of the query bytes, so a request that left the
      // search is a request upstream would have refused.
      expect(
        PureSign(clockMillis: () => 1700000000123)
            .branchOf(request.url, request.body, 1700000000),
        0,
      );
      expect(request.headers['User-Agent'], isNotNull);
      expect(
        jsonDecode(utf8.decode(request.body))['mixed_video_id_map']['1004'],
        ['123'],
      );
      expect(() => request.body[0] = 0, throwsUnsupportedError);
      expect(
        () => request.headers['x-argus'] = 'changed',
        throwsUnsupportedError,
      );
      expect(
        () => builder().build('12/3', device: FixedDevices.device),
        throwsArgumentError,
      );
    },
  );
  for (final fallback in [
    'https://a.fqnovel.com/fallback',
    ['https://a.fqnovel.com/fallback'],
    {'fallback_api': 'https://a.fqnovel.com/fallback'},
    jsonEncode({'fallback_api': 'https://a.fqnovel.com/fallback'}),
  ]) {
    test(
      'Dio exact bytes and fallback envelope ${fallback.runtimeType}',
      () async {
        final adapter = FakeAdapter(fallback);
        final dio = Dio()..httpClientAdapter = adapter;
        final track = await model(dio).fetchTrack('123');
        expect(track.url.toString(), 'https://a.qznovelvod.com/test.mp4');
        expect(track.encrypted, isFalse);
        expect(adapter.sentBody, isNotEmpty);
        expect(
          utf8.decode(adapter.sentBody!),
          contains('"mixed_video_id_map"'),
        );
        expect(adapter.playerRequest.followRedirects, isFalse);
        expect(adapter.requests[1].headers.containsKey('x-medusa'), isFalse);
        dio.close();
      },
    );
  }
  test('untrusted fallback never gets a second request', () async {
    final adapter = FakeAdapter('https://attacker.invalid/fallback');
    final dio = Dio()..httpClientAdapter = adapter;
    await expectLater(model(dio).fetchTrack('123'), throwsFormatException);
    expect(adapter.requests, hasLength(1));
    dio.close();
  });
  test('quality selection prefers AVC and enforces requested short side', () {
    Map<String, dynamic> rowOf(String codec, int px) => {
      'codec_type': codec,
      'definition': '${px}p',
      'vwidth': px,
      'vheight': px * 2,
      'main_url': 'https://a.qznovelvod.com/$codec-$px.mp4',
    };
    final info = {
      'video_list': {'hevc': rowOf('hevc', 1080), 'h264': rowOf('h264', 720)},
    };
    expect(VideoModelClient.selectTrack(info).definition, '720p');
    expect(
      VideoModelClient.selectTrack(info, quality: '1080p').definition,
      '1080p',
    );
    expect(
      () => VideoModelClient.selectTrack(info, quality: '2160p'),
      throwsStateError,
    );
  });
  test('protocol overrides apply to the signed player hop, which carries no '
      'session', () async {
    final adapter = FakeAdapter('https://a.fqnovel.com/fallback');
    final dio = Dio()..httpClientAdapter = adapter;
    final protocol =
        const AppSettings(playbackRouteSet: PlaybackRouteSet.current).copyWith(
          videoHost: 'api3.fqnovel.com',
          videoVersion: '7.2.2.32',
          videoVersionCode: '72232',
          videoUserAgent: 'updated-agent',
        );
    await VideoModelClient(
      dio: dio,
      useWebSource: false,
      useLegacySource: false,
      devices: FixedDevices(),
      builder: VideoRequestBuilder(protocol: protocol),
    ).fetchTrack('123');
    final request = adapter.playerRequest;
    expect(request.uri.host, 'api3.fqnovel.com');
    expect(request.uri.queryParameters['version_name'], '7.2.2.32');
    expect(request.uri.queryParameters['version_code'], '72232');
    expect(
      request.headers['User-Agent'],
      VideoRequestBuilder.playbackUserAgent,
    );
    // The player hop is signed again (2026-11-02), but it is the registered
    // anonymous identity that signs: no account material travels on it.
    expect(request.headers['x-gorgon'], isNotEmpty);
    expect(request.headers['x-medusa'], isNotEmpty);
    for (final header in ['x-ss-stub', 'x-hls5', 'cookie', 'x-tt-token']) {
      expect(request.headers.containsKey(header), isFalse, reason: header);
    }
    // Only the player's own UA: the fallback keeps the configured one.
    expect(adapter.requests[1].headers['User-Agent'], 'updated-agent');
    dio.close();
  });
  VideoModelClient v5Model(
    Dio dio, {
    required PlaybackDevice device,
    V5PlaybackRequestBuilder? v5Builder,
  }) => VideoModelClient(
    dio: dio,
    useWebSource: false,
    useLegacySource: false,
    builder: VideoRequestBuilder(
      protocol: const AppSettings(playbackRouteSet: PlaybackRouteSet.extended),
    ),
    devices: _FixedIdentity(device),
    v5Builder: v5Builder,
    retry: NetworkRetry(wait: (_) async {}),
  );
  test('v5 player 把注册身份的 egdi 签进 player/v1 query', () async {
    final adapter = V5EgdiAdapter(player: true);
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final client = v5Model(
      dio,
      device: const PlaybackDevice(
        deviceId: '7661622467441478681',
        iid: '3912088544850522',
        cdid: 'fixed-cdid',
        egdi: 'test-egdi-value',
      ),
    );
    final track = await client.fetchTrack('123');
    expect(track.url.toString(), 'https://a.qznovelvod.com/720.mp4');
    final request = adapter.v5Player;
    expect(request.uri.queryParameters['klink_egdi'], 'test-egdi-value');
    expect(request.uri.toString(), contains('klink_egdi=test-egdi-value'));
  });
  test('v5 player 在 egdi 为空时不写 klink_egdi，签名字节与旧调用一致', () async {
    final v5 = V5PlaybackRequestBuilder(clockMillis: () => 1700000000123);
    final adapter = V5EgdiAdapter(player: true);
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final client = v5Model(
      dio,
      device: const PlaybackDevice(
        deviceId: '7661622467441478681',
        iid: '3912088544850522',
        cdid: 'fixed-cdid',
        egdi: '',
      ),
      v5Builder: v5,
    );
    final track = await client.fetchTrack('123');
    expect(track.url.toString(), 'https://a.qznovelvod.com/720.mp4');
    final url = adapter.v5Player.uri.toString();
    expect(url.contains('klink_egdi'), isFalse);
    expect(
      adapter.v5Player.uri.queryParameters.containsKey('klink_egdi'),
      isFalse,
    );
    // 与改前"不传 egdi"的调用逐字节比对，证明空值没有污染签名串。
    final baseline = V5PlaybackRequestBuilder(clockMillis: () => 1700000000123)
        .player(
          '123',
          deviceId: '7661622467441478681',
          iid: '3912088544850522',
          cdid: 'fixed-cdid',
        )
        .url;
    expect(url, Uri.parse(baseline).toString());
  });
  test('v5 video_tab 同样把 egdi 签进 GET query，空值不写', () async {
    Future<String> tabUrl(String egdi) async {
      final adapter = V5EgdiAdapter(videoTab: true);
      final dio = Dio()..httpClientAdapter = adapter;
      final client = v5Model(
        dio,
        device: PlaybackDevice(
          deviceId: '7661622467441478681',
          iid: '3912088544850522',
          cdid: 'fixed-cdid',
          egdi: egdi,
        ),
      );
      final track = await client.fetchTrack('123');
      expect(track.url.toString(), 'https://a.qznovelvod.com/720.mp4');
      final url = adapter.v5Tab.uri.toString();
      dio.close();
      return url;
    }

    final withEgdi = await tabUrl('tab-egdi-value');
    expect(withEgdi, contains('klink_egdi=tab-egdi-value'));
    expect(Uri.parse(withEgdi).queryParameters['klink_egdi'], 'tab-egdi-value');
    final empty = await tabUrl('');
    expect(empty.contains('klink_egdi'), isFalse);
  });
  test('v5 player 正文是 gzip，mixed map 键为 "1" 且 biz_param 带 caller_scene', () {
    final request = V5PlaybackRequestBuilder(clockMillis: () => 1700000000123)
        .player(
          '123',
          deviceId: '7661622467441478681',
          iid: '3912088544850522',
          cdid: 'fixed-cdid',
        );
    final payload = jsonDecode(
      utf8.decode(zlib.decode(request.body!)),
    ) as Map<String, dynamic>;
    expect(payload['mixed_video_id_map'], {
      '1': ['123'],
    }, reason: '88d24d5: the mixed map key moved from 1004 to 1');
    expect(payload['dr_scene'], 'player');
    final biz = payload['biz_param'] as Map<String, dynamic>;
    expect(biz['caller_scene'], 'player');
    expect(biz['video_platform'], 1024);
    expect(request.headers['User-Agent'], contains('/74332 '));
    expect(request.headers['Content-Encoding'], 'gzip');
  });
  test('v5 player 空响应时用同一身份补发 legacy 变体（video_id+content_type）', () async {
    final adapter = LegacyRetryAdapter();
    final dio = Dio()..httpClientAdapter = adapter;
    addTearDown(dio.close);
    final client = v5Model(
      dio,
      device: const PlaybackDevice(
        deviceId: '7661622467441478681',
        iid: '3912088544850522',
        cdid: 'fixed-cdid',
      ),
    );
    final track = await client.fetchTrack('123');
    expect(track.url.toString(), 'https://a.qznovelvod.com/720.mp4');
    final playerPosts = <int>[];
    for (var i = 0; i < adapter.requests.length; i++) {
      final r = adapter.requests[i];
      if (r.method == 'POST' && r.uri.path.contains('multi_video_model')) {
        playerPosts.add(i);
      }
    }
    expect(playerPosts, hasLength(2));
    expect(
      adapter.requests[playerPosts[0]].uri.path,
      contains('multi_video_model/player/v1'),
    );
    expect(
      adapter.requests[playerPosts[1]].uri.path,
      contains('multi_video_model/v1/'),
      reason: 'legacy 变体打旧端点',
    );
    final legacyPayload = jsonDecode(
      utf8.decode(zlib.decode(adapter.bodies[playerPosts[1]]!)),
    ) as Map<String, dynamic>;
    expect(legacyPayload.containsKey('dr_scene'), isFalse);
    expect(legacyPayload['biz_param'], isNot(contains('caller_scene')));
    expect(legacyPayload['video_id'], '123');
    expect(legacyPayload['content_type'], 1);
  });
  test('单集全 BVC2 时抛稳定错误码 BVC2_ONLY', () {
    const info = {
      'video_list': [
        {
          'codec_type': 'bytevc2',
          'definition': '720p',
          'vwidth': 720,
          'vheight': 1280,
          'main_url': 'https://a.qznovelvod.com/vvc.mp4',
        },
      ],
    };
    Object? failure;
    try {
      VideoModelClient.selectTrack(info);
    } catch (error) {
      failure = error;
    }
    expect(failure, isA<PlaybackUnavailable>());
    expect((failure as PlaybackUnavailable).code, 'BVC2_ONLY');
  });
  test('BVC2 与可用编码混排时仍按优先级选可播轨', () {
    const info = {
      'video_list': [
        {
          'codec_type': 'bytevc2',
          'definition': '1080p',
          'vwidth': 1080,
          'vheight': 1920,
          'main_url': 'https://a.qznovelvod.com/vvc.mp4',
        },
        {
          'codec_type': 'h264',
          'definition': '720p',
          'vwidth': 720,
          'vheight': 1280,
          'main_url': 'https://a.qznovelvod.com/avc.mp4',
        },
      ],
    };
    expect(
      VideoModelClient.selectTrack(info).url.toString(),
      'https://a.qznovelvod.com/avc.mp4',
    );
  });
  test('key_seed 在手而片源声明加密却缺 spade_a：跳过，绝不按明文播', () {
    // 与 MediaUrlDecoder.decrypt 相反的加密方向：用 aesCbcEncryptNoPadding
    // 造一个合法密文 URL，key/iv 双 sha512 派生（media_url.dart 契约）。
    final seed = Uint8List.fromList(List.generate(16, (i) => i + 1));
    final digest = sha512([
      ...sha512(seed),
      ...unhex(
        '4dd4c2e6b83162090e52b3c7a6733ba41cb2462b829ab58a196b39db57177524'
        'f49baf7f08e8d68d26a72e37c1a95a2f1f05a51892aef2949732b62a38aadd58',
      ),
    ]);
    const plain = 'https://a.qznovelvod.com/enc.mp4';
    final plainBytes = utf8.encode(plain);
    final block = Uint8List(32)..setAll(0, plainBytes);
    final cipher = aesCbcEncryptNoPadding(
      Uint8List.sublistView(digest, 0, 16),
      Uint8List.sublistView(digest, 16, 32),
      block,
    );
    final encoded = base64Encode(
      Uint8List.fromList([0xa8, 0, 1, 0, ...cipher]),
    );
    Map<String, dynamic> row(
      String codec,
      String url,
      int px, {
      Map<String, dynamic>? encryptInfo,
      String? spade,
    }) {
      final entry = <String, dynamic>{
        'codec_type': codec,
        'definition': '${px}p',
        'vwidth': px,
        'vheight': px * 2,
        'main_url': url,
      };
      if (encryptInfo != null) entry['encrypt_info'] = encryptInfo;
      if (spade != null) entry['spade_a'] = spade;
      return entry;
    }

    // 声明加密（encrypt: true）却缺 spade_a 的档位必须被跳过——即使清晰度
    // 更高、即使它的 URL 能用 key_seed 解出；另一个「声明明文」的档位才可播。
    final info = {
      'key_seed': base64Encode(seed),
      'video_list': [
        row('h264', encoded, 1080, encryptInfo: {'encrypt': true}),
        row('h264', encoded, 720, encryptInfo: {'encrypt': false}),
      ],
    };
    final track = VideoModelClient.selectTrack(info);
    expect(track.url.toString(), 'https://a.qznovelvod.com/enc.mp4');
    expect(track.definition, '720p');
    // 只有「声明加密却缺 spade_a」的档位时不返回任何轨。
    final encryptedOnly = {
      'key_seed': base64Encode(seed),
      'video_list': [
        row('h264', encoded, 720, encryptInfo: {'encrypt': true}),
      ],
    };
    expect(() => VideoModelClient.selectTrack(encryptedOnly), throwsStateError);
  });
}
