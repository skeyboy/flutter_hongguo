import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hongguo_app/features/catalog_grid.dart';

SliverGridDelegateWithFixedCrossAxisCount delegateAt({
  required double width,
  required bool compact,
  bool desktopHost = true,
  CoverAxis coverAxis = CoverAxis.portrait,
}) {
  final delegate = catalogGridDelegateFor(
    viewportWidth: width,
    compact: compact,
    desktopHost: desktopHost,
    coverAxis: coverAxis,
  );
  expect(delegate, isA<SliverGridDelegateWithFixedCrossAxisCount>());
  return delegate as SliverGridDelegateWithFixedCrossAxisCount;
}

void main() {
  group('catalogGridDelegateFor / portrait', () {
    test('390 宽手机固定 2 列（核心回归点）', () {
      final delegate = delegateAt(
        width: 390,
        compact: true,
        desktopHost: false,
      );
      // 基线 maxCrossAxisExtent=210 在 390 宽只出 1 列，这里必须稳定出 2 列。
      expect(delegate.crossAxisCount, 2);
      expect(delegate.childAspectRatio, inInclusiveRange(0.60, 0.64));
      expect(delegate.mainAxisSpacing, 10);
      expect(delegate.crossAxisSpacing, 8);
    });

    for (final width in [390.0, 700.0, 719.0]) {
      test('compact 宽度 ${width.toInt()} 固定 2 列且不受宿主影响', () {
        for (final host in [true, false]) {
          final delegate = delegateAt(
            width: width,
            compact: true,
            desktopHost: host,
          );
          expect(delegate.crossAxisCount, 2);
          expect(delegate.childAspectRatio, inInclusiveRange(0.60, 0.64));
          expect(delegate.mainAxisSpacing, 10);
          expect(delegate.crossAxisSpacing, 8);
        }
      });
    }

    // 桌面 / 平板保持基线 delegate：maxCrossAxisExtent=210，视觉与 hover 预览
    // 锚点一字不改。本轮双列只发生在 compact 分支，PC 不在改动范围。
    for (final width in [720.0, 800.0, 834.0, 1100.0, 1440.0]) {
      test('非紧凑宽度 ${width.toInt()} 保持基线 maxCrossAxisExtent 网格', () {
        final delegate = catalogGridDelegateFor(
          viewportWidth: width,
          compact: false,
          desktopHost: true,
        );
        expect(delegate, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
        final extent = delegate as SliverGridDelegateWithMaxCrossAxisExtent;
        expect(extent.maxCrossAxisExtent, 210);
        expect(extent.childAspectRatio, inInclusiveRange(0.53, 0.57));
        expect(extent.mainAxisSpacing, 20);
        expect(extent.crossAxisSpacing, 14);
      });
    }

    test('平板/网页非紧凑宽度同样保持基线网格', () {
      final delegate = catalogGridDelegateFor(
        viewportWidth: 834,
        compact: false,
        desktopHost: false,
      );
      expect(delegate, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
      expect(
        (delegate as SliverGridDelegateWithMaxCrossAxisExtent)
            .maxCrossAxisExtent,
        210,
      );
    });

    test('compact 走双列，非 compact 走基线 extent 网格', () {
      final compact = delegateAt(width: 834, compact: true);
      expect(compact.crossAxisCount, 2);
      final roomy = catalogGridDelegateFor(
        viewportWidth: 834,
        compact: false,
        desktopHost: true,
      );
      expect(roomy, isA<SliverGridDelegateWithMaxCrossAxisExtent>());
    });
  });

  group('catalogGridDelegateFor / landscape 预留', () {
    // 当前 API 无横封字段，landscape 为预留能力，不伪造数据。
    test('landscape 为预留能力：当前 API 无横封字段，不伪造数据', () {
      expect(landscapeReservationNote, contains('无横封字段'));
      expect(landscapeReservationNote, contains('预留能力'));
      expect(landscapeReservationNote, contains('不伪造数据'));

      final delegate = delegateAt(
        width: 1100,
        compact: false,
        coverAxis: CoverAxis.landscape,
      );
      expect(delegate.crossAxisCount, 4);
      expect(delegate.childAspectRatio, inInclusiveRange(1.55, 1.65));
      // 横封是预留形状，不代表 API 已有横封字段；不得据此生成剧名/集数/热度。
    });

    test('默认 coverAxis 是 portrait，不会误走 landscape 预留', () {
      final delegate = catalogGridDelegateFor(
        viewportWidth: 390,
        compact: true,
        desktopHost: false,
      );
      expect(delegate, isA<SliverGridDelegateWithFixedCrossAxisCount>());
      expect(
        (delegate as SliverGridDelegateWithFixedCrossAxisCount).crossAxisCount,
        2,
      );
    });
  });
}
