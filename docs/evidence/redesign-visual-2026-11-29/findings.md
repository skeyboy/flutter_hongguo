# 三端自动化视觉交互验证报告（2026-11-29）

## 验证对象与环境

- 代码基线：`main` HEAD `04a89b1`（tag `v0.3.38`，版本 `0.3.38+50`），验证期间修复一处触控榜单页标题 bug（见下）。
- 真机/模拟器：3 个 Android TV 模拟器（1920×1080 / Android 14）；唯一 AVD `hongguo_tv_api34`；Chrome 158 headless + CDP。
- APK：`flutter build apk --debug --flavor tv|mobile --no-pub` 现场构建，versionCode 50 / versionName 0.3.38。
  - TV 包名 `com.example.hongguo_app.tv`；mobile 包名 `com.example.hongguo_app`。
- 依赖恢复：`flutter pub get --offline`（首次验证因 `.dart_tool/package_config.json` 缺失导致全量失败，非代码问题）。

## 一、原型三端验证（Chrome CDP，脚本 `cdp_verify.py`）

| 端 | 视口 | 交互步 | 真值断言 | 编造数据 | 结论 |
|---|---|---|---|---|---|
| PC | 1280×800 | 5/5（发现/分类/榜单/数据状态/主题） | `hasNuoNuo=true` | `[]` | 通过 |
| Mobile | 390×844 | 4/4（发现/榜单/数据状态/详情） | `hasNuoNuo=true` | `[]` | 通过 |
| TV | 1920×1080 | 3/3（首页/榜单/数据状态） | `hasNuoNuo=true` | `[]` | 通过 |

截图：`pc/01-05`、`mobile/01-04`、`tv/01-03`。三端视觉完整、无外链、真值剧名加载正确、无「重回1990/重生九零/总裁夫人马甲掉了/飙升榜/2.3亿/上新日历」等编造残留。

## 二、TV 真机验证（D-pad，0.3.38 TV APK）

截图 `tv/tv-app-01..07`：

- 冷启动首屏：左侧六目的地（短剧/漫剧/AI短剧/榜单/本地缓存/我的）、题材 chips、短剧海报网格，正常渲染。
- D-pad 下移焦点到「榜单」+ 确认键：进入榜单页，赛道行（全部/漫剧/真人剧/AI剧）、榜块行（推荐榜/热播榜/新剧榜/热搜榜）、标题「漫剧·推荐榜」（**无双榜**）。
- 右键焦点到赛道 chip：红橙描边 + 1.05 放大 + glow 焦点态清晰；位次卡片真实海报加载，热度 993万/984万/974万/971万推荐完整，**无截断**（此前修复的焦点截断问题未回归）。

## 三、Mobile 真机验证（0.3.38 mobile APK）

截图 `mobile/mobile-app-01..08`：

- 发现页：左侧 rail、搜索、类型/题材 chips、「为你发现·短剧」、榜单入口条（漫剧·推荐榜 + 2./3./4. 热度）、真实海报网格，正常加载。
- 榜单页：uiautomator 语义完整（赛道 4、榜块 4、位次 1-4），真值热度 993万/984万/980万/965万推荐、爆剧徽标、评分、题材·集数齐全。

## 四、验证中发现并修复的 bug

**触控榜单页标题双「榜」后缀**：初版截图显示「漫剧·推荐榜榜」。

- 根因：`packages/app/lib/ranking/ranking_page.dart:198` 无条件拼 `'榜'`，而上游 `show_name` 已自带「榜」。TV 端 `_heading()` 早已处理，触控页遗漏（11-28 历史记录已标注为遗留项）。
- 修复：对齐 TV 端口径——榜名已带后缀则原样使用，仅赛道名或榜名不带后缀时补「榜」。
- 回归测试：`packages/app/test/ranking_pull_test.dart` 新增一条，先 tap `rank-track-human` + `rank-board-human_hot_play` 让标题带榜名，再断言无「榜榜」。
- 门禁：ranking_pull 5/5、app analyze clean、**app 全量 670 pass（3 skip）**。
- 修复后重建 mobile APK 装机复验：标题为「漫剧·推荐榜」（单榜），截图 `mobile/mobile-app-08-ranking-fixed.png` 确认。

## 结论

PC / mobile / TV 三端原型与真机视觉交互验证**全部通过**；验证中发现的一处触控榜单页双榜 bug 已修复并复验通过。代码变更（2 文件 +33/-1）与 32 份截图/脚本证据归档于本目录。

**未纳入本次**：GitHub 推送仍受外部网络阻断（`SSL_ERROR_SYSCALL`），本次修复尚未推送；网络恢复后需 `git push origin main && git push origin v0.3.38`（或先 cut 新版本）再触发发布。
