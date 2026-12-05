/// Ordered playback route descriptors.
///
/// Route IDs are the only thing allowed into diagnostics: they never carry a
/// URL, hostname with credentials, cookie, signature header or body.
library;

import 'package:hongguo_core/hongguo_core.dart';

enum PlaybackRouteId {
  webPublic('web-public'),
  appVideoTabV5('app-v5-video-tab'),
  appPlayerV5('app-v5-player'),
  appSingleV1('app-single-v1'),
  appMultiV1('app-multi-v1'),
  appMultiV1Hl('app-multi-v1-hl'),
  legacyPreload('legacy-preload'),
  webAnonymous('web-anonymous');

  const PlaybackRouteId(this.label);
  final String label;
}

class PlaybackRoute {
  const PlaybackRoute(
    this.id, {
    this.host,
    this.extendedOnly = false,
    this.needsSeriesId = false,
  });

  final PlaybackRouteId id;

  /// Overrides the signed request host. Changing a host always forces a
  /// re-sign; a frozen [VideoRequest] is never reused across hosts.
  final String? host;
  final bool extendedOnly;
  final bool needsSeriesId;

  @override
  String toString() => id.label;
}

/// The three routes Flutter has always used, in the same order as before.
const currentPlaybackRoutes = <PlaybackRoute>[
  PlaybackRoute(PlaybackRouteId.webPublic),
  PlaybackRoute(PlaybackRouteId.appMultiV1),
  PlaybackRoute(PlaybackRouteId.legacyPreload),
];

/// Android's single-first ladder (AppSource.java:388-392: SINGLE_TAB →
/// SINGLE_V5 → MOBILE_V5 → LEGACY_MULTI → TAB_V5), mapped onto the route IDs:
/// the single-tab v5 GET leads, then the single-episode hop, the v5 player
/// POST, the unsigned legacy hop, the signed multi hops, and only then the
/// unsigned web fallbacks (the series-bound guest route stays last).
const extendedPlaybackRoutes = <PlaybackRoute>[
  PlaybackRoute(PlaybackRouteId.appVideoTabV5, extendedOnly: true),
  PlaybackRoute(PlaybackRouteId.appSingleV1, extendedOnly: true),
  PlaybackRoute(PlaybackRouteId.appPlayerV5, extendedOnly: true),
  PlaybackRoute(PlaybackRouteId.legacyPreload, extendedOnly: true),
  PlaybackRoute(PlaybackRouteId.appMultiV1, extendedOnly: true),
  PlaybackRoute(
    PlaybackRouteId.appMultiV1Hl,
    host: 'api5-normal-hl.fqnovel.com',
    extendedOnly: true,
  ),
  PlaybackRoute(PlaybackRouteId.webPublic, extendedOnly: true),
  PlaybackRoute(
    PlaybackRouteId.webAnonymous,
    extendedOnly: true,
    needsSeriesId: true,
  ),
];

/// [webFirst] keeps the historical "web answer first" ordering for `best` and
/// `auto`. App-first callers (progressive playback, explicit quality) put the
/// web route after the App ladder, with the web guest route still last.
List<PlaybackRoute> playbackRoutes({
  required bool webFirst,
  required PlaybackRouteSet set,
}) {
  final routes = set == PlaybackRouteSet.extended
      ? List<PlaybackRoute>.from(extendedPlaybackRoutes)
      : List<PlaybackRoute>.from(currentPlaybackRoutes);
  final web = routes
      .where((route) => route.id == PlaybackRouteId.webPublic)
      .toList();
  final app = routes
      .where((route) => route.id != PlaybackRouteId.webPublic)
      .toList();
  if (webFirst) return [...web, ...app];
  final guest = app
      .where((route) => route.id == PlaybackRouteId.webAnonymous)
      .toList();
  return [
    ...app.where((route) => route.id != PlaybackRouteId.webAnonymous),
    ...web,
    ...guest,
  ];
}
