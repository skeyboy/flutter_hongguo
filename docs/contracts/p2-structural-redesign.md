# P2 结构性改版落地契约（TV IA + Mobile 沉浸 feed + PC 剧院模式）

状态：生效（2026-11-30）
基线：`main` @ `0e01009`（tag `v0.3.39`，版本 `0.3.39+51`），已推送 origin、已发版
发版目标：`v0.3.40+52`，三块一次性落地，全量验证通过后发一个版本
真相源：`docs/design/redesign/README.md` + `tv-research.md` §5.1/§5.5 + `mobile-research.md` + `pc-redesign.html` 播放页
上游契约：`docs/contracts/prototype-landing-contract.md`（P0/P1 已完成，本契约是 P2 续篇，不倒退其结论）

## 0. 诚实基线（先查证再动手，以下已实测）

| 项 | 事实 |
|---|---|
| redesign 文档/原型 | `research/platform-ui-redesign` 的 10 文件已在 main（`1bec98c` 带入），无待合并内容 |
| P0/P1 功能 | 已在 main 并随 v0.3.39 发布，`analyze` 0、`app 676 pass(3 skip)`、`tv 56 pass` |
| TV 侧栏 | 当前 6 目的地 `短剧/漫剧/AI短剧/榜单/本地缓存/我的`，Hero 硬挂 index 0；`MyPage` 已有本地缓存 shortcut，无需新建入口 |
| Mobile tab | 当前 4 个 `发现/分类/榜单/我的`，前两个共用 catalog feed；**无沉浸 feed、无竖屏 PageView、无真实推荐接口**（上游仅 hot_score 等三档 sort） |
| PC 小窗 | PiP 已完整（macOS 系统 PiP / Win-Linux 缩窗置顶 / Android PiP）；**原型 pc-redesign.html 无小窗交互** |
| PC 剧院模式 | 原型有 T 键剧院 + 0–9 跳进度，代码**未实现**（`player_page.dart:2278-2334` 快捷键表无 T / 数字键） |

## 1. 全局硬约束

1. **契约优先**：先读本契约再改代码；子 agent 只写自己边界内文件，不碰公用文件。
2. **不重叠写**：公用文件由主 agent 统一处理，子 agent 一律不动：
   `main.dart`、`app_navigation.dart`、`app_settings.dart`、`settings_store*.dart`、`bootstrap.dart`、`library_page.dart`、`library_page_state.dart`。
3. **不提交**：子 agent 只改工作区，不执行 `git add/commit/push`；主 agent 统一提交。
4. **真值红线**：不编造剧名/集数/热度/榜名；沉浸 feed 的集号必须来自真实 `DramaDetail.episodes`，禁止用列表索引伪装集号；评论/分享无后端则不画或明示占位，不造假交互。
5. **analyze 通过 ≠ 能编译**：每块跑 `flutter analyze` + 对应 test，分开报告"已验证 / 未验证缺口"。
6. **测试命令**：包目录内 `flutter test --no-pub -j 1 <相对路径>`；flutter 用 PATH 上的 stable（3.47.8），不用旧 3.41.4。
7. **平台契约不倒退**：TV 方向键全可达 + 焦点态；mobile 4 tab + 触控目标 ≥44px；PC hover/滚轮/键盘焦点。P0/P1 既有断言（含 6 目的地 `nav-0`、`Semantics.focused`、hover peek、继续观看横带）不得删除或降级，只按本契约迁移 index。

## 2. 模块边界（严格不重叠，三 agent 并行）

### Agent TV — TV 侧栏 IA 重构

**只允许写**：
- `packages/app/lib/features/tv/tv_library_page.dart`
- `packages/app/test/tv_catalog_test.dart`
- `packages/app/test/tv_feed_test.dart`
- `packages/app/integration_test/tv_sidebar_interaction_test.dart`

**目标 IA**（`tv-research.md` §5.1）：仍是 6 目的地，顺序改为
`首页(0) / 短剧(1) / 漫剧(2) / AI短剧(3) / 榜单(4) / 我的(5)`，本地缓存从一级移除并入"我的"（`MyPage` 已有 shortcut，不新建）。

**硬约束**：
- `_sidebarRoutes`、`labels`（两处 :173/:586）、`nav`/`panes`/`routes`/`remembered`/`selected`、`_change`/`_exitLeft`/`_enterRight`、侧栏上下键边界、Hero 挂载判定，全部按新 index 同步；主题入口仍独立于 `nav[]`，末项向下到 `themeNode` 不变。
- 新首页目的地承接 `heroRecord`（继续观看 Hero 从"短剧"迁到"首页" index 0）：首页 = 聚合页（Hero + 继续观看 + 榜单/短剧入口），可复用现有组件，不新建第二套预览浮层。
- 三个内容目的地 `genres` 映射：`短剧=short_play` / `漫剧=comic_series` / `AI短剧=ai_series`，索引 1/2/3，`genre = genres[(section-1).clamp(0,2)]`。
- 榜单目的地 index 4（`_sidebarRoutes[4]`），routeId 沿用 `'TvRanking'`；`tv_ranking_test.dart` 的 `_route='TvRanking'` 不应因 index 变化而失效（routeId 与 index 解耦）。
- 首焦点仍 `nav-0`，`nav-0` 现在是"首页"；D-pad 上下遍历 6 项 + 主题入口，左右进入 pane / 返回，两次 Back 语义不倒退。
- 测试：把 `tv_catalog_test` 的 labels 数组、`tv_feed_test` 的 `for(index=1;index<6)`、`tv_sidebar_interaction_test` 的 nav-0…nav-4 genre 断言同步到新 IA；新增"首页上位、缓存不在一级"断言。不要删 `focus_geometry_test` 与 `tv_sidebar_layout_test`（后者在缩放 1.0/1.3/1.5 下断言侧栏不裁切，6 目的地数量不变故应继续通过）。

### Agent Mobile — 新建真沉浸 feed

**只允许写（新建）**：
- `packages/app/lib/features/immersive_feed_page.dart`
- `packages/app/test/immersive_feed_page_test.dart`

**对外 API（定死，主 agent 按此接入）**：
```dart
class ImmersiveFeedPage extends StatefulWidget {
  const ImmersiveFeedPage({super.key, required this.runtime});
  final AppRuntime runtime;
}
```

**实现契约**：
- 竖向 `PageView.builder`（`scrollDirection: Axis.vertical`，`viewportFraction: 1`），一页一部剧；数据源 `runtime.catalog.browse(genre: 'short_play', sort: 'hot_score', cursor: ...)` 分页，复用 `library_page.dart:1197-1277` 的缓存/去重/revision 保护口径（把取数逻辑抽成本页内部方法，不改 library_page.dart）。
- 每页：真 `DramaDetail`（`catalog.detail(id)`）→ `PersonalLibrary.playbackStart` 定位续播 → 内嵌 `PlayerPage`（同一路由页 widget，可复用其 `detail`/`initialPosition` 入参）。**集号来自真实 episodes，不得用 feed index 伪装**。
- 切剧：竖向翻页到下一部；切集：复用 `EpisodeSwipeArea.onStep`（`episode_swipe.dart:26`）在本剧 episodes 范围内 ±1，末集向上翻到下一部（真集数判断）。
- 互动条：只接 `FavoriteButton` + `PersonalLibrary`（追更/收藏）；评论/分享无后端 → 不画或 `Tooltip` 明示"占位"，禁止假计数。
- 空态/错误/加载：与现有 feed 一致的错误分类与重试，不造数据。
- 测试：空列表不崩、翻页加载下一页、去重、真集号断言、追更写入 PersonalLibrary、评论分享不出现、竖屏手势不被横向 feed 抢占。

### Agent PC — 剧院模式 + 0–9 跳进度

**只允许写**：
- `packages/app/lib/features/player_page.dart`
- `packages/app/lib/playback/playback_transport.dart`
- `packages/app/test/player_controls_test.dart`

**实现契约**：
- 原型 `pc-redesign.html` 播放页定义：`T` 切换剧院模式（隐藏顶栏/侧栏选集，画面铺满，再按 T 或 Esc 还原）、`0–9` 跳进度（按百分比 0%=0 … 9%=90%，或 0→0%、1→10% … 9→90%）。
- 在 `player_page.dart:2278-2334` 的 `CallbackShortcuts` 增加 `keyT`（`theater` bool，切换时隐藏 chrome 并 `compactControls` 重算）与 `digit0..digit9`（调用 `_seekPercent(n)`，基于 `player.state.duration`）；`playbackHotkeysBlocked()` 同样拦截。
- `playback_transport.dart` 的 `ControlSurface.desktopWide` 控制条增加剧院模式按钮 `theater-toggle`（tooltip '剧院模式'/'退出剧院模式'），键位 T 与 0–9 在桌面提示文案中出现。
- 不碰现有 PiP（`enter-pip`/`exit-pip`）与小窗尺寸/置顶逻辑；剧院模式与全屏互斥（切全屏时 theater=false）。
- 测试：`player_controls_test.dart` 增 `desktopWide` 含 `theater-toggle`、快捷键表含 T/数字键的断言；`desktopNarrow` 仍无该按钮（保持现有降级）。

### 主 agent — 公用接入与验证

**负责**：
- `app_navigation.dart`：`AppScreen` 增 `immersiveFeed('ImmersiveFeed', '/immersive-feed')`（路由表由 `AppScreen.values` 自动生成，无需另写 NamedRouteDef）。
- `library_page.dart`：把移动端 tab 0「发现」改为「推荐」并接入 `ImmersiveFeedPage`（通过 `pushAppPage` 或 tab 路由，保持 4 tab：推荐/剧场/榜单/我的；「剧场」沿用现 catalog 浏览页；tab 数量与 index 2/3 榜单/我的语义不变）；`destinations` label 与 `_selectTab` 的 index==0 分支同步。
- `library_page_state.dart`：仅当 tab 语义需要新状态时新增最小字段（如 feed 入口标记），不改 genre/theme/dims 语义。
- 版本号三处（根 pubspec、app pubspec、`app_release.dart`）+ `docs/release-notes.md` 以三端 P2 改版为主角重写。
- 全量门禁、真机/模拟器验证、git 提交/推送/合并/发版。

## 3. 验证口径（主 agent 统一执行）

| 阶段 | 命令 | 通过标准 |
|---|---|---|
| analyze | `flutter analyze`（app/tv 各自包目录） | 零问题 |
| 单包测试 | `flutter test --no-pub -j 1 test/<file>` | 全过，新增测试带回归敏感性断言 |
| app 全量 | `cd packages/app && flutter test --no-pub -j 1 test` | 全过（skip 如实计，基线 676/3 skip） |
| tv 全量 | `cd packages/tv && flutter test --no-pub -j 1 test` | 全过（基线 56） |
| 发布契约 | `python3 tool/ci/release_meta.py version`、`python3 tool/ci/validate_release.py` | 版本/tag/三段式说明通过 |
| 真机/模拟器 | Android TV D-pad 走查 6 目的地；mobile 竖屏 feed 上下滑；PC 快捷键 | 截图留证但不入仓，或如实标注缺口 |
| 提交 | 主 agent 分模块 commit | message 标模块，附验证命令与结果 |

## 4. 未验证缺口（如无法完成必须如实披露）

- Windows 上 Android 模拟器需 VT-x/HAXM/WHPX；不可用则 widget test + 真机（若有）覆盖，写明。
- 沉浸 feed 若内嵌 PlayerPage 触发 media_kit 单例/路由生命周期冲突，降级为"点卡片进独立播放页 + feed 内上下滑切剧"，并如实标注"切集在详情页完成"。
- 上游无真实推荐接口：feed 诚实标注为"热门"，不宣称个性化推荐。
- PC 数字键跳进度基于本地 duration，若视频未初始化则该键 no-op 并显示提示。
