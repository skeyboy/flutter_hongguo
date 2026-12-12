import 'dart:convert';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_core/hongguo_core.dart';

/// Best-effort posters, isolated from authenticated API/media clients.
class ArtworkCache {
  final Directory directory;
  final Dio dio;

  /// Ceiling for the whole folder; the newest posters win.
  final int budgetBytes;

  /// Anything larger than this is refused before it is written.
  final int maxArtworkBytes;

  /// Pruning scans the folder, so it runs after a batch rather than after every
  /// poster: the budget can be overshot by at most this many downloads.
  final int pruneAfterDownloads;
  final Duration pruneInterval;
  final DateTime Function() now;
  final _pending = <String, Future<void>>{};

  /// Paths already known to hold a complete poster. [lookup] is called from the
  /// local-library build path once per row, so the second call for the same
  /// artwork must not cost two syscalls.
  final _published = <String>{};
  int _downloadsSincePrune = 0;
  DateTime? _lastPrune;
  bool closed = false;
  ArtworkCache(
    this.directory, {
    Dio? dio,
    this.budgetBytes = 32 * 1024 * 1024,
    this.maxArtworkBytes = 2 * 1024 * 1024,
    this.pruneAfterDownloads = 4,
    this.pruneInterval = const Duration(seconds: 30),
    DateTime Function()? now,
  }) : now = now ?? DateTime.now,
       dio =
           dio ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 5),
               receiveTimeout: const Duration(seconds: 5),
             ),
           );
  String _path(Drama drama) =>
      '${directory.path}/${hex(md5(utf8.encode('${drama.id}:${drama.cover}')))}.image';
  String? lookup(Drama drama) {
    final path = _path(drama);
    if (_published.contains(path)) return path;
    try {
      final file = File(path);
      if (!file.existsSync()) return null;
      if (file.lengthSync() <= 0) return null;
      _published.add(path);
      return path;
    } on FileSystemException {
      return null;
    }
  }

  Future<void> ensure(Drama drama) {
    if (closed || drama.cover.isEmpty || lookup(drama) != null) {
      return Future.value();
    }
    final path = _path(drama);
    return _pending.putIfAbsent(
      path,
      () => _download(drama, path).whenComplete(() {
        _pending.remove(path);
      }),
    );
  }

  Future<void> _download(Drama drama, String path) async {
    final uri = Uri.tryParse(
      drama.cover.startsWith('//') ? 'https:${drama.cover}' : drama.cover,
    );
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.host.isEmpty ||
        uri.userInfo.isNotEmpty) {
      return;
    }
    final max = maxArtworkBytes;
    final token = CancelToken();
    final working = File('$path.part');
    try {
      final response = await dio.get<List<int>>(
        uri.toString(),
        cancelToken: token,
        options: Options(
          responseType: ResponseType.bytes,
          followRedirects: false,
        ),
        onReceiveProgress: (received, total) {
          if (received > max || total > max) token.cancel('Poster too large');
        },
      );
      final bytes = response.data;
      if (closed || bytes == null || bytes.length < 12 || bytes.length > max) {
        return;
      }
      final image =
          (bytes[0] == 0xff && bytes[1] == 0xd8) ||
          (bytes[0] == 0x89 &&
              bytes[1] == 0x50 &&
              bytes[2] == 0x4e &&
              bytes[3] == 0x47) ||
          ascii.decode(bytes.take(4).toList(), allowInvalid: true) == 'RIFF' ||
          ascii.decode(bytes.take(3).toList(), allowInvalid: true) == 'GIF';
      if (!image) return;
      await directory.create(recursive: true);
      await working.writeAsBytes(bytes, flush: true);
      if (closed) return;
      await working.rename(path);
      _published.add(path);
      await _pruneIfDue();
    } catch (_) {
      /* Offline playback never depends on artwork. */
    } finally {
      if (await working.exists()) await working.delete();
    }
  }

  /// Pruning lists the whole folder, so it is deferred until enough new posters
  /// have landed to make the scan worth its I/O. A burst that keeps landing
  /// posters is bounded by [pruneAfterDownloads] rather than by the clock.
  Future<void> _pruneIfDue() async {
    _downloadsSincePrune++;
    final at = now();
    final last = _lastPrune;
    if (_downloadsSincePrune < pruneAfterDownloads &&
        (last == null || at.difference(last) < pruneInterval)) {
      return;
    }
    _downloadsSincePrune = 0;
    _lastPrune = at;
    await _prune();
  }

  Future<void> _prune() async {
    final files = <({File file, DateTime modified, int size})>[];
    try {
      await for (final entity in directory.list(followLinks: false)) {
        if (entity is! File || !entity.path.endsWith('.image')) continue;
        final stat = await entity.stat();
        files.add((file: entity, modified: stat.modified, size: stat.size));
      }
    } on FileSystemException {
      return;
    }
    files.sort((a, b) => b.modified.compareTo(a.modified));
    var bytes = 0;
    for (final entry in files) {
      bytes += entry.size;
      if (bytes <= budgetBytes) continue;
      try {
        await entry.file.delete();
        _published.remove(entry.file.path);
      } on FileSystemException {
        // A poster another isolate is reading stays until the next pass.
      }
    }
  }

  void close() {
    closed = true;
    dio.close(force: true);
  }
}
