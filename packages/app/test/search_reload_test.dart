import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_app/bootstrap.dart';
import 'package:hongguo_app/catalog/library_cache.dart';
import 'package:hongguo_app/features/library_page.dart';
import 'package:hongguo_app/main.dart';
import 'package:hongguo_app/platform/runtime.dart';

import 'fakes.dart';

/// Records every search so a cached answer cannot masquerade as a fresh one.
class SearchCatalog extends FakeCatalog {
  final calls = <String>[];
  final answers = <String, CatalogPage>{};

  @override
  Future<CatalogPage> search(String query, {String? cursor}) {
    calls.add(query);
    return Future.value(answers[query] ?? const CatalogPage([]));
  }
}

class SearchCacheRuntime extends FakeRuntime implements LibraryCacheRuntime {
  SearchCacheRuntime(super.catalog, this.libraryCache);
  @override
  final LibraryCache libraryCache;
}

void main() {
  testWidgets('a repeated search re-asks even when the cached page was empty', (
    tester,
  ) async {
    final catalog = SearchCatalog()
      ..answers['第二季'] = const CatalogPage([]);
    final runtime = SearchCacheRuntime(
      catalog,
      LibraryCache(now: () => DateTime.utc(2026, 12, 14)),
    );
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    await tester.pumpWidget(
      ProviderScope(
        overrides: [runtimeProvider.overrideWith((ref) async => runtime)],
        child: const HongguoApp(),
      ),
    );
    await tester.pumpAndSettle();

    Future<void> ask() async {
      await tester.enterText(
        find.byKey(const ValueKey('search-field-discover')),
        '第二季',
      );
      await tester.testTextInput.receiveAction(TextInputAction.search);
      await tester.pumpAndSettle();
    }

    await ask();
    expect(catalog.calls, ['第二季']);
    // The empty answer must not be persisted as a seven-day "no such drama".
    final key = (tester.state(find.byType(LibraryPage)) as dynamic).feedKey as String;
    expect(await runtime.libraryCache.readFeed(key), isNull);

    // Upstream recovers: the very next identical search must show the rows.
    catalog.answers['第二季'] = const CatalogPage([
      Drama(id: 's2', title: '续集', episodeCount: 3),
    ]);
    await ask();
    expect(catalog.calls, ['第二季', '第二季']);
    expect(find.text('续集'), findsWidgets);
    expect(tester.takeException(), isNull);
  });
}
