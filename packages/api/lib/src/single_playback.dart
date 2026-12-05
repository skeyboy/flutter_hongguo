// Single-episode request construction, mirroring hongguo-android
// api/playback/MobilePlayerV5.requestSingle as of 88d24d5 (GPL-3.0-only):
// a-domain endpoint, gzip-compressed body, the full official device profile
// query plus cdid/klink_egdi, version 74332/7.4.3.32, and the dual signature
// header set — the legacy PlayerSign family (x-gorgon/x-argus/x-ladon) plus
// the v5 signer family (x-khronos/x-helios/x-medusa) — both computed over the
// FINAL query string and the FINAL gzip bytes, exactly like the Kotlin
// `compressedRequest` → `PlayerSign.headers(finalQuery, gzipBody)` chain.
// This file never invents a signature.
library;

import 'dart:convert';
import 'dart:io' show gzip;
import 'dart:typed_data';

import 'package:hongguo_core/hongguo_core.dart';

import 'playback_device.dart';
import 'video_model_client.dart' show VideoRequest;
import 'v5_playback.dart' show V5PlaybackEndpoints, v5DeviceQuery;

class SinglePlaybackEndpoints {
  /// `MobilePlayerV5.SINGLE_ENDPOINT` (MobilePlayerV5.kt:18): the single hop
  /// rides the a-domain host of the v5 player family, not the b-domain one.
  static const url = V5PlaybackEndpoints.single;

  /// `AndroidPlaybackProfile.VERSION_CODE` / `VERSION_NAME`: the player
  /// identity is no longer one version behind the main client.
  static const versionCode = '74332';
  static const versionName = '7.4.3.32';

  /// `AndroidPlaybackProfile.USER_AGENT` — the same profile UA the v5 player
  /// and tab hops carry (MobilePlayerV5.kt:24-25).
  static const userAgent = V5PlaybackEndpoints.playerUserAgent;
}

/// Request body for the single-episode hop: one vid, gzip-compressed, with a
/// seven-field `biz_param` and `video_id` and NO `content_type`
/// (MobilePlayerV5.kt:112-125). The exact gzip bytes are what the signature
/// and the `x-ss-stub` header cover, so they must be sent verbatim.
Uint8List singlePlaybackBody(String vid) => Uint8List.fromList(
  gzip.encode(
    utf8.encode(
      jsonEncode({
        'biz_param': {
          'detail_page_version': 0,
          'device_level': 1,
          'need_all_video_definition': true,
          'need_mp4_align': false,
          'use_os_player': false,
          'use_server_dns': false,
          'video_platform': 3,
        },
        'video_id': vid,
      }),
    ),
  ),
);

/// Builds the fully signed single-episode request.
///
/// The v5 signer rolls `_rticket` until the query/body pair lands on hash
/// branch 0 and signs the FINAL query string over the FINAL gzip bytes; the
/// legacy PlayerSign headers are then computed over the very same bytes, and
/// `x-ss-req-ticket` is re-read from the signed query — replicating
/// `MobilePlayerV5.requestSingle` (MobilePlayerV5.kt:126-132).
VideoRequest singlePlaybackRequest(
  String vid, {
  required PlaybackDevice identity,
  required int nowMillis,
  PlaybackSigner? signer,
}) {
  for (final value in [vid, identity.deviceId, identity.iid]) {
    if (!RegExp(r'^\d{1,30}$').hasMatch(value)) {
      throw ArgumentError.value(value, 'id', 'must be 1-30 digits');
    }
  }
  final body = singlePlaybackBody(vid);
  final signed = (signer ?? PlaybackSigner(mobileV5: true)).signPlayback(
    SinglePlaybackEndpoints.url,
    // Full official profile query; `klink_egdi` only when the registration
    // issued one, so an empty tag cannot pollute the signature string.
    v5DeviceQuery(
      deviceId: identity.deviceId,
      iid: identity.iid,
      cdid: identity.cdid,
      egdi: identity.egdi,
    ),
    body: body,
    nowMillis: nowMillis,
  );
  final query = signed.url.substring(signed.url.indexOf('?') + 1);
  final ticket =
      RegExp('_rticket=([0-9]+)').firstMatch(query)!.group(1)!;
  final legacy = LegacyPlayerSign.headers(
    query: query,
    body: body,
    nowMillis: nowMillis,
    deviceId: identity.deviceId,
  )..['x-ss-req-ticket'] = ticket;
  return VideoRequest(signed.url, body, {
    ...legacy,
    // The v5 signer's headers win on collision (x-khronos / x-ss-stub carry
    // the same values either way); Kotlin merges `headers + request.headers`.
    ...signed.headers,
    'User-Agent': SinglePlaybackEndpoints.userAgent,
    'Accept': 'application/json',
    'Content-Encoding': 'gzip',
  });
}
