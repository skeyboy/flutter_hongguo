import 'dart:convert';
import 'dart:typed_data';

import 'package:dio/dio.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:test/test.dart';

/// CatalogRequestsTest.java（references/hongguo-android，7b01176）的 Dart 移植：
/// 详情端点 `/novel/player/multi_video_detail/v1` 的请求形状、空 data 业务
/// 重试（共 3 次、间隔 400ms、挂 RequestBudget）与同剧校验 fail-closed。
///
/// 注：本仓库没有批量详情路径（参考实现的 `getEpisodesBatch` 无对应物，
/// `CatalogRequestsTest.batchUsesTheSameEndpointAndPopulatesSingleSeriesCache`
/// 的断言无从移植）；批量详情如未来引入，应复用同一端点并填充单剧缓存。
class ScriptedDetailAdapter implements HttpClientAdapter {
  /// 每次详情请求按序取一个应答；耗尽后重复最后一个。
  final List<ResponseBody Function()> detailReplies;
  final requests = <RequestOptions>[];
  final bodies = <Map<String, dynamic>>[];
  int _detailCalls = 0;
  ScriptedDetailAdapter(this.detailReplies);

  int get detailRequests =>
      requests.where((r) => r.uri.path.contains('multi_video_detail')).length;
  int get webRequests => requests
      .where(
        (r) =>
            r.uri.host == 'hongguoduanju.com' ||
            r.uri.path.contains('hongguoduanju.com'),
      )
      .length;

  @override
  Future<ResponseBody> fetch(
    RequestOptions options,
    Stream<Uint8List>? data,
    Future<void>? cancelFuture,
  ) async {
    requests.add(options);
    if (data != null) {
      bodies.add(
        Map<String, dynamic>.from(
          jsonDecode(utf8.decode(await data.expand((b) => b).toList())),
        ),
      );
    }
    if (options.uri.path.contains('multi_video_detail')) {
      final index = _detailCalls++;
      return index < detailReplies.length
          ? detailReplies[index]()
          : detailReplies.last();
    }
    return ResponseBody.fromString(jsonEncode({'code': 0, 'data': {}}), 200);
  }

  @override
  void close({bool force = false}) {}
}

const sid = '7661622467441478681';

ResponseBody detailEnvelope(Map<String, dynamic> data) =>
    ResponseBody.fromString(jsonEncode({'code': 0, 'data': data}), 200);

Map<String, dynamic> seriesEnvelope(
  String seriesId,
  List<Map<String, dynamic>> videoList,
) => {
  seriesId: {
    'video_data': {
      'series_id': seriesId,
      'series_title': '测试剧名',
      'video_list': videoList,
    },
  },
};

CatalogClient client(ScriptedDetailAdapter adapter) => CatalogClient(
  dio: Dio()..httpClientAdapter = adapter,
  deviceId: '1234567890123456',
  // 空 data 重试的 400ms 间隔经由 NetworkRetry.wait 注入为瞬时，测试不等钟。
  retry: NetworkRetry(delays: const [], wait: (_) async {}),
);

void main() {
  test(
    '详情请求形状：POST multi_video_detail/v1，键序 biz_param→dr_scene→series_id',
    () async {
      final adapter = ScriptedDetailAdapter([
        () => detailEnvelope(
          seriesEnvelope(sid, [
            {'vid': '7661622467441478682', 'vid_index': 1},
          ]),
        ),
      ]);
      final detail = await client(adapter).detail(sid);
      expect(detail.episodes.single.vid, '7661622467441478682');
      final request = adapter.requests.single;
      expect(request.method, 'POST');
      expect(request.uri.path, '/novel/player/multi_video_detail/v1');
      expect(request.uri.path.contains('preload'), isFalse);
      final body = adapter.bodies.single;
      // 顶层键序与参考实现 episodesBody()（client.js:418-435）一致。
      expect(body.keys.toList(), ['biz_param', 'dr_scene', 'series_id']);
      expect(body['series_id'], sid);
      expect(body['dr_scene'], 'preload');
      expect((body['biz_param'] as Map)['screen_width_px'], '900');
    },
  );

  test('空 data 第二次恢复成功；20 位大 vid 按字符串保留；成功后走缓存不再请求', () async {
    const bigVid = '18446744073709551615';
    final adapter = ScriptedDetailAdapter([
      () => detailEnvelope({}),
      () => detailEnvelope(
        seriesEnvelope(sid, [
          {'vid': bigVid, 'vid_index': 1},
        ]),
      ),
    ]);
    final catalog = client(adapter);
    final detail = await catalog.detail(sid);
    expect(adapter.detailRequests, 2);
    // 超过 int64 的 vid 必须原样保留，不能被数值化再四舍五入。
    expect(detail.episodes.single.vid, bigVid);
    expect(detail.episodes.single.index, 1);
    // 第二次 detail 命中缓存，不发新请求。
    expect(identical(await catalog.detail(sid), detail), isTrue);
    expect(adapter.detailRequests, 2);
  });

  test('恒定空 data 恰好请求 3 次后抛可分类错误，且不请求官网', () async {
    final adapter = ScriptedDetailAdapter([() => detailEnvelope({})]);
    await expectLater(
      client(adapter).detail(sid),
      throwsA(isA<IncompleteCatalogResponse>()),
    );
    expect(adapter.detailRequests, 3);
    expect(adapter.webRequests, 0);
  });

  test('data 没有请求的剧集条目时同样重试后抛错', () async {
    final adapter = ScriptedDetailAdapter([
      () => detailEnvelope({
        '999999999999999999': {'video_data': {}},
      }),
    ]);
    await expectLater(
      client(adapter).detail(sid),
      throwsA(isA<IncompleteCatalogResponse>()),
    );
    expect(adapter.detailRequests, 3);
  });

  test('分集 series_id 与请求不一致时 fail-closed，立即抛错不重试', () async {
    final adapter = ScriptedDetailAdapter([
      () => detailEnvelope(
        seriesEnvelope(sid, [
          {'vid': '101', 'vid_index': 1, 'series_id': '999'},
        ]),
      ),
    ]);
    await expectLater(
      client(adapter).detail(sid),
      throwsA(isA<IncompleteCatalogResponse>()),
    );
    expect(adapter.detailRequests, 1);
    expect(adapter.webRequests, 0);
  });

  test('剧集级 series_id 与请求不一致时 fail-closed', () async {
    final adapter = ScriptedDetailAdapter([
      () => detailEnvelope({
        sid: {
          'video_data': {
            'series_id': '999',
            'video_list': [
              {'vid': '101', 'vid_index': 1},
            ],
          },
        },
      }),
    ]);
    await expectLater(
      client(adapter).detail(sid),
      throwsA(isA<IncompleteCatalogResponse>()),
    );
    expect(adapter.detailRequests, 1);
  });

  test('业务拒绝（code≠0）不重试，直接抛 CatalogError', () async {
    final adapter = ScriptedDetailAdapter([
      () => ResponseBody.fromString(jsonEncode({'code': 110001}), 200),
    ]);
    await expectLater(
      client(adapter).detail(sid),
      throwsA(isA<CatalogError>()),
    );
    expect(adapter.detailRequests, 1);
  });
}
