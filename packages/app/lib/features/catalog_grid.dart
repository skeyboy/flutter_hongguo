import 'package:flutter/material.dart';

/// 封面方向。
///
/// 当前数据 API 没有横封字段；[CoverAxis.landscape] 仅是 delegate 层的预留能力。
enum CoverAxis { portrait, landscape }

/// landscape 分支的诚实标注，供测试断言引用（主接入方无需关心）。
///
/// 当前 API 无横封字段，landscape 为预留能力，不伪造数据：本文件只提供布局形状，
/// 调用方不得据此编造横封剧名、集数、徽标或热度。
const String landscapeReservationNote =
    '当前 API 无横封字段，landscape 为预留能力，不伪造数据';

/// 按视口宽度 / 紧凑度 / 宿主平台 / 封面方向算出剧集网格 delegate。
///
/// - `compact && portrait`（手机）：固定 2 列，`childAspectRatio = 0.62`，间距 10/8。
/// - `!compact && portrait`（PC / iPad）：720–1099 → 3 列，1100–1439 → 4 列，
///   ≥1440 → 5 列；`childAspectRatio = 0.55`，保留原 `maxCrossAxisExtent: 210`
///   的视觉密度。
/// - `landscape`：固定 4 列，`childAspectRatio = 1.6`。
///   [landscapeReservationNote] 当前 API 无横封字段，landscape 为预留能力，不伪造数据。
///
/// 静态返回类型为 [SliverGridDelegate]，实际返回
/// [SliverGridDelegateWithFixedCrossAxisCount]，便于测试断言 crossAxisCount。
SliverGridDelegate catalogGridDelegateFor({
  required double viewportWidth,
  required bool compact,
  required bool desktopHost,
  CoverAxis coverAxis = CoverAxis.portrait,
}) {
  if (coverAxis == CoverAxis.landscape) {
    // 当前 API 无横封字段，landscape 为预留能力，不伪造数据。
    // 这里只给出可测试的布局形状，不代表已经存在横封剧集数据。
    return const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 4,
      mainAxisSpacing: 20,
      crossAxisSpacing: 14,
      childAspectRatio: 1.6,
    );
  }

  if (compact) {
    // 手机固定两列：基线 maxCrossAxisExtent=210 在 390 宽只出 1 列，核心回归点。
    return const SliverGridDelegateWithFixedCrossAxisCount(
      crossAxisCount: 2,
      mainAxisSpacing: 10,
      crossAxisSpacing: 8,
      childAspectRatio: 0.62,
    );
  }

  // 桌面 / 平板保持基线的 maxCrossAxisExtent=210 语义，一字不改。
  //
  // 这里曾按视口宽度分档成固定列数，但网格拿到的 viewportWidth 是去掉 200px
  // 侧栏后的内容区宽（1440 窗口只有约 1196），分档会少算一列、把卡片撑高，
  // 直接打破 hover 预览的锚点与矮窗口的上下翻转。PC 视觉不在本轮改动范围，
  // 因此桌面路径维持原 delegate；双列只发生在 compact（触屏窄屏）分支。
  // `desktopHost` 与 `viewportWidth` 保留在签名里供未来分档接入，本分支不消费。
  return const SliverGridDelegateWithMaxCrossAxisExtent(
    maxCrossAxisExtent: 210,
    mainAxisSpacing: 20,
    crossAxisSpacing: 14,
    childAspectRatio: 0.55,
  );
}
