# 三端原型主题模式切换契约（多 agent 唯一真相源）

## 版本与范围

| 项 | 值 |
|---|---|
| 分支 | `research/platform-ui-redesign` |
| 基线 | `5a45689`（`main` / tag `v0.3.37`，版本 `0.3.37+49`，不改版本）；本分支 HEAD `912a796`（仅文档/原型） |
| 本轮目标 | ①完善三端原型交互细节 ②加入统一的**主题模式切换**（深色/浅色） |
| 改动范围 | 仅 `docs/design/redesign/prototypes/{mobile,pc,tv}-redesign.html` + 本目录文档 |
| 硬约束 | 单文件离线、无 CDN/外链、中文文案、真值数据不倒退、不碰业务代码 |

## 背景：现状盘点（2026-11-28 实测）

| 端 | 主题现状 | 缺口 |
|---|---|---|
| PC | 有 `.app.light` + 顶栏 `#themeBtn`（月亮/太阳 SVG）+ `#settingsTheme` 设置入口 | **无持久化、无系统偏好跟随**；设置页文案声称"主题持久化"但代码没实现 |
| Mobile | 仅 `:root` 深色 token，顶栏有 `.icon-btn` 位置 | 无浅色 token、无切换入口、无持久化 |
| TV | 仅 `:root` 深色 token（10 英尺规范），顶栏/侧栏无主题入口 | 无浅色 token、无切换入口、无持久化 |

三端均**无** `localStorage` / `prefers-color-scheme` 使用。

## 契约 A：统一主题模型（三端必须一致）

### A1. 存储与初始化
- **localStorage key 统一**：`hg-theme`，值为 `'dark'` | `'light'`。
- **初始化优先级**：`localStorage['hg-theme']` > `window.matchMedia('(prefers-color-scheme: light)').matches ? 'light' : 'dark'` > 默认 `'dark'`。
  - 三端基线是深色沉浸，因此**默认深色**（与 PC 现状一致）；系统偏好仅在无存储时生效。
- 切换时写回 localStorage，并在页面内即时生效（不刷新）。
- 代码需 try/catch 包住 localStorage（某些 `file://` 浏览器禁用存储），失败时降级为内存态、不报错。

### A2. Token 映射（浅色只覆盖颜色 token，几何/字号/圆角 token 不动）
各端变量名不同，**就地覆盖各端已有的颜色变量**，不得改名、不得新增第二套命名：

| 端 | 需覆盖的颜色 token | 落点 |
|---|---|---|
| PC | `--bg --surface --raised --soft --ink --muted --faint --line --accent-soft --shadow` + `color-scheme` | 已有 `.app.light`，**保留并复用**，不另起 class |
| Mobile | `--bg --surface --surface-2 --surface-3 --text --sub --muted --line` + 新增 `color-scheme` | 新增 `.phone.light`（挂手机外壳上） |
| TV | `--bg --surface --surface-raised --line --ink --muted --focus --focus-glow --selected` + `color-scheme` | 新增 `#viewport.light` 或 `body.light`（择一，全端一致写在根容器） |

**浅色取值参考**（可按各端视觉微调，但需保证 A3 对比度）：
- PC 已有值可直接用（`--bg:#f7f6f2 --surface:#fff --ink:#202329 ...`），无需重设计。
- Mobile 建议：`--bg:#f4f5f7 --surface:#fff --surface-2:#eaecf1 --surface-3:#dfe2e9 --text:#16181d --sub:#4a5060 --muted:#82889a --line:rgba(0,0,0,.10)`。
- TV 建议：`--bg:#ECEEF2 --surface:#FBFBFC --surface-raised:#E2E6EC --line:#C4CAD4 --ink:#141821 --muted:#565E6B --focus:#B3341F --selected:#C25A00`，焦点描边在浅底上必须仍清晰。

### A3. 可访问性硬约束（不可协商）
- **焦点/选中不能只靠颜色**：TV 焦点态必须保持 `outline/box-shadow` 描边 + 放大（`--focus-ring`/`--focus-scale`），浅色下描边颜色随 `--focus` 变量变化但**形态不变**。
- 正文对比度：浅色下 `--text/--ink` 对 `--bg` 至少 4.5:1；深色下维持现状。
- 品牌色（红/橙渐变）两端模式可保持不变（品牌识别），但若浅色下文字压在品牌色上不清晰，须加暗色文字或描边。
- `color-scheme` 跟随主题切换（原生控件/滚动条适配）。

### A4. 切换入口（各端按输入方式落地）
- **PC**：复用现有 `#themeBtn`（顶栏）+ `#settingsTheme`（设置页），补持久化与系统偏好。图标 moon/sun 切换、toast 提示保留。
- **Mobile**：在顶栏 `.topbar` 加一个 `.icon-btn`（`id="themeBtn"`，月亮/太阳 SVG，与 `.ico` 同风格），点击切换 + toast；设置页若存在主题项一并联动（无则新增到"我的"页）。
- **TV**：主题入口必须 **D-pad 可达且有焦点态**。在侧栏底部（`side-foot` 区域）或"我的"页加一个可聚焦的 `button`（`id="themeBtn"`），`aria-label="切换主题"`，确认键（Enter/Select）触发切换 + toast；不得只做鼠标点击热区。

## 契约 B：各端"完善"范围（克制，不重构、真值不倒退）

1. **三端共同**：把"主题切换"入口接进来后，所有硬编码色值（如 `rgba(13,14,18,.94)` 顶栏、`#08090c` body、`.ep.lock` 斜纹里的白透明度）在浅色模式下不能产生"白底白字/深底黑字"不可读块。逐端自查硬编码颜色：
   - 能改成对应变量的改变量；
   - 确实需保留的（如品牌渐变、封面主色占位），确认浅色下仍可读。
2. **PC**：兑现设置页"主题持久化"文案（A1 落地即兑现）；检查 `.app.light` 是否覆盖全部场景（详情、播放、抽屉、hint 层）。
3. **Mobile**：检查 `rgba(13,14,18,.94)` 顶栏、`.phone` 边框、状态栏、沉浸 feed 在浅色下的表现。
4. **TV**：检查 10 英尺字号在浅色下不变、焦点/选中形态不变、过扫描安全区不变；侧栏新增入口**不挤占现有 6 目的地**的焦点顺序，放在 `side-foot`，不引入 index 错位。
5. **真值红线**：剧名/集数/评分/徽标/热度/词表/赛道/榜块一律不动；"限免余额/简介/封面主色"占位标注保留；"词表缺行"状态保留；一张卡一个 `rec_text_item` 热度、无 `play_cnt` 并排。

## 契约 C：验证口径（agent 自查 + 主 agent 汇总）

- 用 `node --check`（把 `<script>` 内容抽出）或浏览器控制台确认 **JS 无语法错**、**无控制台报错**。
- 三端各自确认：默认进入深色（或按系统偏好）、点/按切换入口后变浅色、刷新后主题保持（localStorage）、再次切回深色、持久化写回。
- 单文件、无外链（grep `http`/`src=`/`href=` 确认无 CDN）。
- 主 agent 汇总时逐端过 README.md 的"真值一致性自检清单"。

## 文件边界（严格遵守，不重叠）

| agent | 只允许改 |
|---|---|
| mobile-agent | `docs/design/redesign/prototypes/mobile-redesign.html` |
| pc-agent | `docs/design/redesign/prototypes/pc-redesign.html` |
| tv-agent | `docs/design/redesign/prototypes/tv-redesign.html` |

- 三 agent **不得**改契约文档、README、研究.md、其他端原型、业务代码、版本号。
- 三 agent **不得**执行任何 `git add/commit/push`。
- 主 agent 负责：契约文档、README 记录、汇总验证、统一提交。
