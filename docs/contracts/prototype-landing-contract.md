# 三端原型落地契约（P0 + P1 + 主题）

状态：生效（2026-11-28）
基线：`origin/main` @ `b6b8bfe`（tag `v0.3.35`，版本 `0.3.35+47`）
分支：`feature/prototype-landing`
真相源：`docs/design/redesign/README.md`（验收优先级）+ `docs/contracts/platform-interaction-redesign.md`（模块边界）+ `docs/design/redesign/theme-mode-contract.md`（主题模型）

## 0. 范围与诚实基线

本轮把上一轮三端 HTML 原型设计落地到 Flutter 真代码，范围 = P0 + P1 + 主题切换补齐。落地前实查基线，以下能力**已存在，不重复实现**：

| 能力 | 基线状态 | 本轮动作 |
|---|---|---|
| 主题切换 `themeMode` system/light/dark | 已完整：`AppSettings.themeMode` + `buildAppTheme` + `SettingsStore` 文件持久化 + Riverpod 广播实时生效 + 测试 | 补齐 3 处局部 `ThemeData.dark` 硬覆盖，让浅色真正生效；TV 侧栏加 D-pad 可达主题入口 |
| TV 焦点/选中底层语义分离 | 已完整：`focusable.dart` 的 `checked`/`selected`/`node.hasFocus` 三变量独立，`focus_geometry_test` 有契约 | 补 `Semantics.focused`，不倒退"焦点即筛选"行为（原型契约明确保留） |
| TV 尾部焦点/截断 inset | 已修复：`TvGrid.focusInset=20`、`TvChoiceRail` 12/8、`episode_pager` 16/14、`related_dramas_section` 16 | 回归验证，不重写 |
| 详情页 A1–A5 操作区 | 已符合：换源在 AppBar、三态逻辑、追剧/缓存/合成、稳定 key | 不触碰，回归验证 |

本轮**真正新增/修复**的差距（均有代码证据）：

1. **P0 继续观看横带**：首页首屏无横带；数据层 `PersonalLibrary.history` + `resolveResumeDetail` 已完整，缺 UI 与接入。
2. **P0 浅色局部覆盖**：`player_surface.dart:454`、`tv_detail_page.dart:215-217`、`player_page.dart:75-76` 三处强制 `ThemeData.dark`，浅色模式下不可读。
3. **P1 移动端双列网格**：`library_page.dart:3514/3537` 用 `SliverGridDelegateWithMaxCrossAxisExtent(maxCrossAxisExtent: 210)`，390 宽只出 1 列；需按平台出 2 列。
4. **P1 网格 delegate 抽象 + 移动端双列**：移动端用固定 2 列（基线 390 宽只出 1 列）；抽象出 `catalogGridDelegateFor` 按平台/封面方向计算。**PC 桌面档位保持基线 `maxCrossAxisExtent:210` 一字不改**——分档固定列数会把卡片撑高，打破 hover 预览锚点与矮窗口翻转（实测 `discover_desktop_layers_test` 3 例回归），因此 PC 双栅格不作为本轮改动；`landscape` 仅作 delegate 层预留（当前 API 无横封字段，不伪造数据）。
5. **P1 TV 首页聚合**：`features/tv/` 无 Hero、无焦点预览占位；侧栏 5 目的地不变，Hero 挂在题材页头之前，成为路由内焦点。
6. **P1 移动端筛选就地化**：基线 `discover_filter_page.dart` 已有顶部抽拉抽屉（0.3.35 含 `873ad5c`）；本轮只做"一级/二级 chip 行在窄屏的就地展开态"微调，不改 Binding 写回链路、不新建页。

## 1. 全局硬约束

1. **契约优先**：先读本文档，再改代码；不改契约外文件。
2. **不重叠写**：每个 agent 只写自己文件集；`main.dart` / `app_settings.dart` / `settings_store*.dart` / `bootstrap.dart` / `app_navigation.dart` / `library_page.dart` / `library_page_state.dart` 为**公用文件**，由主 agent 统一处理，子 agent 一律不动。
3. **不提交**：子 agent 只改工作区，不执行 `git add/commit/push`；主 agent 统一提交。
4. **analyze 通过 ≠ 能编译**：每个模块必须跑 `flutter analyze` 与对应 test，把"已验证 / 未验证缺口"分开报告。
5. **测试命令**：在包目录内跑 `flutter test --no-pub -j 1 <相对路径>`；不要从仓库根跑单包测试（会误跑 integration_test + 相对路径资源失败）。
6. **flutter 路径**：用 `~/fvm/versions/3.47.8/bin/flutter`（PATH 上的 stable 也指向同版本，可直接用 `flutter`，但禁用旧 3.41.4）。
7. **真值红线**：剧名/集数/徽标/热度/词表/赛道/榜块一律不编造；`CatalogDim` 词表来自 `hongguo_api`；横封能力无真值字段时必须标注为预留，不得伪造数据。

## 2. 模块边界（严格不重叠，多 agent 并行）

### Agent A — 继续观看横带（共享组件）

**只允许写**：
- 新建 `packages/app/lib/widgets/continue_watching_band.dart`
- 新建 `packages/app/test/continue_watching_band_test.dart`

**对外 API（定死，主 agent 按此接入 `library_page.dart`）**：

```dart
class ContinueWatchingBand extends StatelessWidget {
  const ContinueWatchingBand({
    super.key,
    required this.runtime,          // AppRuntime
    required this.library,          // PersonalLibrary
    required this.onContinue,       // void Function(WatchRecord)
    this.maxItems = 8,
  });
}
```

- 数据源：`library.history`（已按 updated 倒序），过滤 `!r.completed`，取前 `maxItems`。
- 空态：返回 `SizedBox.shrink()`（首页不显示空横带），不渲染标题。
- 标题：`继续观看`；卡上进度文案复用 `my_page.dart:333-336` 口径（`第 N 集 · 观看至 m:ss` / `已看完，可重看`）。
- 稳定 key：容器 `continue-watching-band`；卡片 `continue-watching-card-<i>`；标题 `continue-watching-title`。
- 卡片用现成 `DramaCover`；横滑用现成 `HorizontalWheel`；点击调 `onContinue(record)`，由调用方接 `my_page.dart:158-207` 的续播路径。
- 测试：空/有记录/已看完过滤/点击回调/横滑不溢出；`-j 1` 通过。

### Agent B — 浅色主题局部覆盖修复

**只允许写**：
- `packages/tv/lib/src/player_surface.dart`（L454 附近）
- `packages/app/lib/features/tv/tv_detail_page.dart`（L215-217 附近）
- `packages/app/lib/features/player_page.dart`（L75-76 附近）
- 新建 `packages/app/test/light_theme_surfaces_test.dart`

契约：这三处 `ThemeData.dark` 强制覆盖必须改为跟随 `Theme.of(context).brightness`（深色保持原样，浅色用 `ThemeData(useMaterial3:true, colorScheme: ColorScheme.fromSeed(...brightness:light))` 或直接复用父主题）；播放器**视频画面**保持深色底（品牌识别），但**控制条/文字/按钮**在浅色下必须可读。测试断言浅色主题下关键文字色非白底白字。

### Agent C — TV 首页聚合 + 焦点语义

**只允许写**：
- `packages/app/lib/features/tv/tv_library_page.dart`
- `packages/app/lib/features/tv/tv_feed_page.dart`
- `packages/tv/lib/src/focusable.dart`（仅补 `Semantics.focused`，不改焦点/选中/checked 三变量独立契约）
- `packages/tv/test/focus_geometry_test.dart`
- `packages/app/test/tv_catalog_test.dart`

契约：
- 侧栏 5 目的地/索引/`_sidebarRoutes`/`labels`/`genres`/`nav`/`panes`/`routes`/`remembered` **一律不变**（避免破坏两次 Back 与 tv_feed_test 五栏断言）。
- Hero 挂在题材页 `_TvGenrePage.header()` 之前，**不新增侧栏目的地**；焦点注册进 `panes[index]`，首焦点仍为 `nav-0`（`tv_catalog_test:67` 断言不破）。
- Hero 数据源 `personalLibraryFor(runtime).history` 里最近 1 条未完成记录；无记录则不渲染 Hero，首焦点行为与基线一致。
- Hero 是 `TvFocusable`，确认键进入续播（复用 `resolveResumeDetail` → `pushAppPage(player)`）；焦点态描边+辉光+缩放形态不变。
- "焦点预览占位"以 Hero 卡自身承担（焦点时显示剧名/集数/进度），**不新增第二套预览浮层**。
- `focusable.dart` 只加 `Semantics.focused: node.hasFocus`；**不改** `choice_rail.dart:99-103` 的 `onFocusChange -> onSelected`（"焦点即筛选"是原型契约明确保留项，TV 报告建议改属未决项，本轮不动）。
- 补测试：Hero 存在/缺席、焦点可达、确认续播、Back 归位、`Semantics.focused` 断言。

### Agent D — 网格 delegate 抽象

**只允许写**：
- 新建 `packages/app/lib/features/catalog_grid.dart`
- 新建 `packages/app/test/catalog_grid_test.dart`

**对外 API（定死，主 agent 按此接入 `library_page.dart`）**：

```dart
enum CoverAxis { portrait, landscape }

SliverGridDelegate catalogGridDelegateFor({
  required double viewportWidth,   // LayoutBuilder 给的 maxWidth
  required bool compact,            // width < 720
  required bool desktopHost,        // host_policy.dart
  CoverAxis coverAxis = CoverAxis.portrait,
});
```

规则：
- `compact && portrait`：固定 2 列，`childAspectRatio ≈ 0.62`（9:16 竖封 + 文案），spacing 10/8。
- `!compact && portrait`：按宽度分档（720–1099 → 3 列；≥1100 → 4–5 列），`childAspectRatio ≈ 0.55`，保留 `maxCrossAxisExtent: 210` 的视觉密度。
- `landscape`：4 列、`childAspectRatio ≈ 1.6`；**必须在代码注释与测试断言里标注"当前 API 无横封字段，landscape 为预留能力"**，不得伪造数据。
- 测试：各宽度列数、aspect 区间、compact/桌面差异、landscape 预留标注；`-j 1` 通过。

### 主 agent — 公用接入与验证

**负责**：
- `packages/app/lib/features/library_page.dart`：接入 Agent D 的 `catalogGridDelegateFor`（替换 `:3514-3519` 与 `:3537-3542` 两处 delegate）；接入 Agent A 的 `ContinueWatchingBand` 到发现页首屏（标题之后、题材 rail 之前）；窄屏筛选就地展开态微调。
- `packages/app/lib/features/library/library_page_state.dart`：仅当就地展开需要新状态时新增 1 个 bool，不改 `genre/theme/dims` 共享语义。
- `packages/app/lib/features/discover_filter_page.dart`：仅在契约第 6 条范围内微调。
- 版本号三处 + `docs/release-notes.md`：发版时统一改。
- 全量门禁、真机/模拟器验证、git 提交/推送/合并/发版。

## 3. 验证口径（主 agent 统一执行）

| 阶段 | 命令 | 通过标准 |
|---|---|---|
| analyze | `flutter analyze`（app/tv 各自包目录） | 零问题 |
| 单包测试 | `flutter test --no-pub -j 1 test/<file>` | 全过，新增测试带回归敏感性断言 |
| app 全量 | `cd packages/app && flutter test --no-pub -j 1 test` | 全过（skip 如实计） |
| tv 全量 | `cd packages/tv && flutter test --no-pub -j 1 test` | 全过 |
| 发布契约 | `python3 tool/ci/release_meta.py version`、`python3 tool/ci/validate_release.py` | 版本/tag/三段式说明通过 |
| 模拟器 | Android TV：局域网设备或新建 ATV 模拟器；mobile：Windows Android 模拟器 | D-pad/触摸交互走查，截图留证但不入仓 |
| 提交 | 主 agent 分模块 commit | message 标模块，附验证命令与结果 |

## 4. 未验证缺口（如无法完成必须如实披露）

- Windows 上 Android 模拟器需 VT-x/HAXM/WHPX 支持；若不可用，只能通过 widget test + 真机（若有）覆盖，须写明。
- 局域网 TV 设备当前 adb 无连接；若无法建立，用新建 ATV 模拟器替代，须写明。
- 横封能力无真值字段支撑，只落地 delegate 预留 + 测试，不伪造数据。
- 所有本地 main 领先 origin 的 6 个提交（0.3.36/0.3.37）不在本分支基线，本轮发版基于远端 0.3.35 递增；合并 main 时须处理分叉冲突，不得丢失任一侧改动。
