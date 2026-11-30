# 修复契约：PC 端「推荐」tab 打开沉浸 feed 后无法切换目的地

状态：生效（2026-11-30）
基线：`main @ 91f9d30`（tag `v0.3.40`，版本 `0.3.40+52`，已发布）

## 1. 问题与根因

- 现象：PC（宽屏桌面布局）点击侧栏「推荐」后，沉浸 feed 以**全屏独立路由**（`pushAppPage(AppScreen.immersiveFeed)`）压在整个 shell 之上，左侧导航栏被盖住，用户无法点击/切换到剧场、榜单、我的；只能靠系统 Back 退出。
- 根因：`library_page.dart` `_selectTab` 对 index 0 无平台区分，所有平台都走全屏路由。
- 设计稿依据（真理源）：
  - `docs/design/redesign/pc-research.md`：PC 形态是「左 rail 常驻 + 顶栏 + 内容区」，导航结论为"保持 4+1 轻量结构"，rail 永不被内容盖住；PC「发现」首屏是继续观看横带 + chip rail + 推荐栅格，**没有全屏沉浸 feed tab 的定义**。
  - `docs/design/redesign/mobile-research.md` §3：全屏 9:16 竖向沉浸 feed 是**移动端**形态。
- 结论：v0.3.40 把移动端形态无差别套到了 PC，属于实现与设计稿的偏差，不是设计意图。

## 2. 修复方案（与 榜单/我的 overlay 同构）

| 平台形态 | 「推荐」行为 | 依据 |
|---|---|---|
| 非 compact（宽屏，侧栏常驻） | feed 作为**内容区覆盖层**（`Positioned.fill`），侧栏保持可见可点；点其他目的地 = 关层 + 切换；Esc/Back 关层 | pc-research 左 rail 常驻 |
| compact（移动端/窄窗，底部 NavigationBar） | 保持现状：全屏沉浸路由 `pushAppPage` | mobile-research §3 全屏沉浸 |

实现要点（全部在主 agent 公用文件，不涉子 agent）：

1. `library_page_state.dart`：新增 `bool feedOpen = false;`（与 `mineOpen`/`rankOpen` 同位）。
2. `library_page.dart`：
   - `_catalogLayerOpen` 纳入 `feedOpen`（Esc 分层、`_hasOverlays`、Offstage/ExcludeFocus 自动覆盖）。
   - `_closeCatalogLayer` 关层时同时复位 `feedOpen`，复用既有的保活恢复（`_switchFeed` + `_scheduleMore`）。
   - `_selectTab` index 0：`compact` → 路由；`!compact` → 新增 `_openFeedOverlay()`（仿 `_openMine`，与 rank/mine 互斥，记录返回焦点与层序）。
   - `selected` 计算：`feedOpen ? 0 : rankOpen ? 2 : mineOpen ? 3 : 1`。
   - 内容区 Stack：`if (feedOpen) Positioned.fill(child: ImmersiveFeedPage(...))`。
   - 窗口缩窄兜底：compact 下若 `feedOpen` 残留，先复位再走路由。

## 3. 真值红线（延续 P2 契约）

- feed 数据链路不动：仍为 `hot_score` browse + 真实 `detail().episodes` 集号 + `FavoriteButton`；本次只改**承载方式**，不改内容。

## 4. 验证口径

| 项 | 命令 | 标准 |
|---|---|---|
| 单测 | `flutter test --no-pub -j 1 test/catalog_tabs_test.dart test/immersive_feed_page_test.dart` | 全过；新增 3 用例：桌面 overlay + 侧栏可达可切走、Esc 关层、compact 仍走路由 |
| 全量 | `flutter test --no-pub -j 1 test` + `flutter analyze --no-pub` | 全过 / 0 issue |
| 回归 | immersive_feed_page_test（页面本体）、theme_rail_test 等 | 不回归 |
