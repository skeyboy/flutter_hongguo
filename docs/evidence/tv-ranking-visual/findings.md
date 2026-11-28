# TV 榜单适配视觉验证记录

- 日期：2026-11-28
- 设备：Android TV 模拟器 `127.0.0.1:5555`（`sdk_google_atv64_arm64`，1920×1080）
- 构建：`app-tv-debug.apk`，TV flavor，arm64-v8a（commit `7f1c2ea` / tag `v0.3.36`）
- 方法：`adb shell input keyevent`（D-pad 20/19/22/21，确认 23，返回 4）逐键驱动；`adb shell screencap -p` 原样截取，未做修图。全部按键走系统级输入，未用 `tester.tap` 或调试后门。

## 截图与观察

| 截图 | 场景 | 视觉结论 |
| --- | --- | --- |
| `emulator/01-sidebar-cold-start.png` | 冷启动 | 侧栏 6 项齐全（短剧/漫剧/AI 短剧/榜单/本地缓存/我的），「榜单」位于第 4 位；焦点在「短剧」。 |
| `emulator/02-ranking-initial.png` | 进入榜单首屏 | 标题「漫剧 · 推荐榜」；赛道选中「漫剧」，榜块选中「推荐榜」；位次 1–4 金/银/铜/深色徽标齐全，热度各一条，趋势为 `--- 趋势` 占位；无重叠、无「榜榜」。 |
| `emulator/03-track-focus.png` | 赛道行焦点 | 焦点圈落在「漫剧」chip，侧栏「榜单」仍为选中底色；**标题未变**——方向键只搬焦点，符合契约。 |
| `emulator/04-track-switched-human.png` | 确认键切赛道 | 赛道选中切到「真人剧」，标题变「真人剧 · 推荐榜」；榜块行扩为 6 项，位次与热度同步刷新。 |
| `emulator/05-board-focus-hotsearch.png` | 榜块焦点即筛选 | 焦点圈在「热搜榜」，标题随之变「真人剧 · 热搜榜」，赛道仍「真人剧」；热度文案变为「371万热搜」等，证明 feed 已换。 |
| `emulator/06-rank-grid-focus.png` | 位次网格焦点 | 焦点圈在第 3 张卡片；名次徽标、剧名、热度排版无重叠或截断，顶部筛选行不被滚动带走。 |
| `emulator/07-detail-opened.png` | 位次卡片确认 | 打开 TV 详情「我大专毕业当柜姐，亮出实力后他们慌了」，标签/简介/开始观看/分集齐全，焦点在「开始观看」。 |
| `emulator/08-back-restores-focus.png` | 详情返回 | 回到榜单原位置，焦点仍在第 3 张卡片；与 `06` 的 PNG SHA-256 完全相同，说明状态逐像素恢复。 |
| `emulator/09-left-moves-to-previous-card.png` | 非首项左键 | 从第 3 张卡片左移到第 2 张——符合「只有第 0 项向左回侧栏」的契约。 |
| `emulator/09b-left-boundary-to-sidebar.png` | 连续左键到边界 | 从第 6 张一路左移到第 0 张，再左键回到侧栏「榜单」，焦点圈清晰可见。 |
| `emulator/10-local-cache-pane.png` | 跨 pane | 侧栏「本地缓存」选中，主区域显示「本地缓存剧集」空态文案，无异常。 |
| `emulator/11-ranking-return.png` | 切回榜单 | 与 `09b` 的 PNG SHA-256 完全相同：焦点、标题、赛道/榜块选中与列表数据逐像素恢复；无空白、无焦点丢失。 |
| `emulator/12-rank-grid-scrolled.png` | 位次列表深滚动 | 滚到 9/10 位，焦点在第 9 张；热度 199万/197万 正常，无「加载更多」按钮，符合契约。 |

## 结论

12 张截图覆盖冷启动、赛道确认切换、榜块焦点筛选、位次网格、详情往返、左边界、跨 pane 与深滚动，**全部通过**。此前截图中的「真人剧 · 热搜榜榜」重复后缀已消失：实测标题为「漫剧 · 推荐榜」「真人剧 · 推荐榜」「真人剧 · 热搜榜」「真人剧 · 收藏榜」。

## 备注

- 错误态 / 空榜态 / 加载态的遥控器可达性由 `packages/app/test/tv_ranking_test.dart` 覆盖，本轮未人为断网制造视觉证据。
- 触控族榜单页 `packages/app/lib/ranking/ranking_page.dart` 有同样的双「榜」拼接，但 TV 接入契约明确不改触控页，本轮未处理。

## 追加：移除提示文案与焦点截断修复（同日）

- 改动：移除筛选项上方两行静态提示（「赛道 · 方向键只移动焦点…」「榜单 · 焦点即筛选…」）；移除位次卡片里 `rec_arrow_type` 的虚线趋势占位（四次取样全 0、语义未证实，焦点放大 1.05 时把底部文案挤出视口）。操作规则仍保留在 `TvFocusable.label` 的读出窗。
- `emulator/13-hints-removed-initial.png`：赛道行与榜块行直接起排，无提示文字，网格首屏多出一排可见空间。
- `emulator/14-focus-no-truncation.png`：焦点在「热播榜」，标题「漫剧 · 热播榜」；位次行完整。
- `emulator/15-rank-focus-no-truncation.png`：焦点在第 1 张卡片，名次徽标、两行剧名、热度「7516万热度」全部在描边内可读，焦点描边与光晕完整，无「趋势」文案。
- 门禁：app analyze / tv analyze 无问题；app 643 pass、tv 55 pass；CI 契约 12/12。
- 说明：剧名仍按 `maxLines: 2` 省略，属于长标题的正常省略，不是焦点放大导致的截断。
