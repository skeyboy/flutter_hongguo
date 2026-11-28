# TV 榜单接入契约（实施轮）

本文件是 TV 榜单接入的**唯一真相源**，权威来自 `discover-filters-and-ranking.md §6.2` 与 `android-tv-implementation.md §两道门槛`。多个 agent 按不重叠文件边界并行实施，都以此契约为准。

## 1. 结论与边界

- TV flavor 下 `main.dart` 挂 `TvLibraryPage`（不是 `LibraryPage`），所以触控族 `RankingPage` 的整条链路（library_page.dart 的 `rankOpen` 覆盖层、`RankEntryCard`）在 TV **不执行、也不复用**。
- 实施 = **新增 `tv_ranking_page.dart` + 侧栏第 6 个「榜单」目的地**；不是改造触控页。页面、导航与 6 项遥控交互用例已实现；最终门禁结果以提交/发布记录为准。
- 数据层/状态层已完备，**不改** `packages/api`、`RankingController`、`ranking_page.dart` 等触控族文件。

## 2. 文件边界（多 agent 不重叠）

| 边界 | 文件 | 负责 |
|---|---|---|
| A | `packages/app/lib/features/tv/tv_ranking_page.dart`（新） | TV 榜单页面本体 |
| B | `packages/app/lib/features/tv/tv_library_page.dart`（改） | 侧栏第 6 目的地挂载 |
| C | `packages/app/test/tv_ranking_test.dart`（新） | TV 榜单 widget 测试 |

主 agent 负责：契约文档、门禁验证、提交发版。**任何 agent 不得改对方边界内的文件。**

## 3. 契约 A：`TvRankingPage`

构造签名（对齐 `TvFeedPage`，B 按此调用）：

```dart
class TvRankingPage extends StatefulWidget {
  const TvRankingPage({
    super.key,
    required this.runtime,       // AppRuntime，runtime.catalog 供 controller
    required this.routeId,       // 当前路由 id，用于 active 判定
    required this.active,        // ValueNotifier<String>，切 pane 时 TickerMode 停活
  });
  final AppRuntime runtime;
  final String routeId;
  final ValueNotifier<String> active;
}
```

行为契约（§6.2 榜单行）：
- **controller**：`late final RankingController ranking = RankingController(catalog: runtime.catalog)`；`initState` 里 `ranking.addListener(...)` + `active.addListener(...)`，`dispose` 全部移除并 dispose。进入激活态时 `unawaited(ranking.open())`。复用 `packages/app/lib/ranking/ranking_controller.dart`，不重写状态层。
- **赛道行**：`selected == true` 的一枚用确认键切换 → 用 `TvFocusable(label, selected, onActivate: () => ranking.selectTrack(id))`，**不能用 `TvChoiceRail` 的焦点即筛选**；焦点经过时读出窗明说「按确认键切换赛道」。赛道全部常驻，不折叠。
- **榜块行**：焦点即筛选（只换 feed，不重置赛道）→ 用 `TvChoiceRail(choices: ranking.boards, selected: ranking.board ?? 默认, onSelected: ranking.selectBoard)`。无 board 名的赛道不画空行。
- **位次列表**：`TvGrid(maxExtent: 190, aspectRatio: .68, ids: ranking.entries 的 id, label: 标题, activate: 打开 TV 详情, onNearEnd: 预取, hasMore: false)`。位次 = `cell_data` 下标（金银铜 1/2/3）；**一行一个焦点目标**，行内不放二级链接；热度只显示一个（取 `rec_text_item`，不显示 `play_cnt`）；**不画趋势占位**（`rec_arrow_type` 实测全 0、语义未证实，且焦点放大 1.05 时会把卡片底部挤出视口）；无「加载更多」按钮。
- **提示文案**：筛选项上方不显示「赛道 · 方向键…」「榜单 · 焦点即筛选…」两行静态提示，把高度让给位次网格；操作规则仍保留在 `TvFocusable.label` 的读出窗里。
- **标题**：`赛道 · 榜名`，榜名取上游 `show_name` 原文（已自带「榜」：推荐榜/热搜榜/热播榜…），**不得再拼一次「榜」**；只有赛道名时补「榜」，两者皆无写「榜单」。用 `ValueKey('tv-rank-heading')` 锚定回归测试。
- **状态**：加载骨架 / 错误重试 / 空结果都用 `TvFocusable` 让遥控器可达；错误重试走 `ranking.retry()`。
- **激活态**：`TickerMode(enabled: active.value == routeId)` 包裹；非激活时不申请焦点、不预取。
- **Back / 左边界**：Back 交给外层 `TvNavigation`/`TvBackDispatcher`，页面自身不拦；第 0 项向左靠 `TvGrid` 的 `TvPaneBoundary.exitLeft` 回侧栏。
- **详情**：`activate` 打开 TV 详情路由；沿用 app 现有 TV 详情入口（`tv_detail_page.dart`），不自造。若无法接详情，activate 给出明确 TODO 说明且不崩。
- **十英尺视觉**：字号 ≥20、焦点描边用 `TvFocusable` 自带 3px primary + 1.05 缩放；不复用 `HoverGlow`/`HoverZoomCover`（TV 无 hover）。

## 4. 契约 B：侧栏第 6 目的地

`packages/app/lib/features/tv/tv_library_page.dart` 改动点（共 7 处，全部 index 5）：
- `_sidebarRoutes` 加 `'TvRanking'`（放在 3 个 catalog 之后、`TvLocalCache` 之前 → index 3，原 local-cache/my 顺移为 4/5）。**排序按 §6.2**：榜单挨着短剧/漫剧/AI 短剧会暗示「这是短剧的榜」，故榜单放在 3 个 catalog **之后**、本地缓存之前。
- `static const labels`（两处：shell 与 `_TvGenrePageState`）加 `'榜单'` 到同位置。
- `nav` / `panes` 的 `List.generate(5→6)`；`routes` 循环 `5→6`。
- `_TvGenrePageState` 的 `genres` 仍 3 项不变（榜单不属于 genre），但 `labels` 与 nav 索引需与 shell 对齐；`selected` 切到 index 3 时走榜单路由。
- `router.children` 在 catalog 循环之后、local-cache 之前加：
  ```dart
  NamedRouteDef(
    name: _sidebarRoutes[3],
    path: 'ranking',
    builder: (_, data) => _TvSidebarPane(
      index: 3,
      args: data.argsAs<_SidebarArgs>(),
      child: TvRankingPage(
        runtime: widget.runtime,
        routeId: _sidebarRoutes[3],
        active: data.argsAs<_SidebarArgs>().active,
      ),
    ),
  )
  ```
  原 local-cache/my 的 index 改 4/5，`_sidebarRoutes[3/4]` 引用同步改 `[4]/[5]`。
- `import 'tv_ranking_page.dart';`
- 触控族 `RankEntryCard` 不在 TV 加。

## 5. 契约 C：测试

`packages/app/test/tv_ranking_test.dart`（新），范式取 `tv_library_surfaces_test.dart`：
- `MaterialApp(builder: TvEnvironment(enabled:true) + TvNavigation)`，用真实 `LogicalKeyboardKey`（select/arrow/escape），**不用 `tester.tap`** 验证焦点行为。
- 覆盖：①赛道需确认键切换（方向键聚焦不改赛道、select 才改）；②榜块焦点即筛选（方向键聚焦即换 feed）；③位次列表一行一焦点、无「加载更多」、热度只一个；④错误态 `TvFocusable` 重试可达；⑤Back/左边界回侧栏不卡死；⑥切 pane 后 TickerMode 停活。
- 假数据用 `ranking_pull_test.dart` 的 `_BoardCatalog` 风格（`CatalogRepository` fake，含 tracks/boards/entries）。
- **不要**依赖 `tvBuild` 编译期分支（页面用 `TvEnvironment.of` 取样），这样无需 `--dart-define`，普通 `flutter test` 即可跑。

## 6. 门禁

- `cd packages/app && ~/fvm/versions/3.47.8/bin/flutter analyze`（必须 0）
- `cd packages/app && ~/fvm/versions/3.47.8/bin/flutter test test/tv_ranking_test.dart test/tv_library_surfaces_test.dart --concurrency=1`
- app 全量 `flutter test test --concurrency=1`、tv 全量 `flutter test test --concurrency=1`
- 真机不在线（USB 无设备、无线 192.168.0.26:40709 不通），达人体验仅 widget 测试覆盖，如实披露。

## 7. 不做

- 不改触控族榜单页 / library_page.dart 的 rankOpen 覆盖层。
- 不在 TV 榜单位置列表加「加载更多」按钮。
- 不折叠赛道/榜块为「更多 ▾」弹层。
- 不显示 `play_cnt`、不做日/周/月周期维（上游无此维）。
