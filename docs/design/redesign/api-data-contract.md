# Hongguo 网络 API 数据契约（三端原型设计真相源）

> 分支：`research/platform-ui-redesign`；基线：`5a45689`（`main`，tag `v0.3.37`）。本文只描述**数据契约**，不改业务代码、不 bump 版本。
>
> **标记约定**：`【实测】` = 有留样或源码直读支撑；`【推断】` = 由实测事实推得、未直接观测；`【时点】` = 证据取样时（2026-10-30）与当前基线代码状态不同，两者都写清；`【硬约束】` = 编号进入 §6，供三端原型逐条对照。禁止把推断写成实测字段。

---

## §1 取样口径与可信度

### 1.1 四次运行矩阵（全部匿名只读，同一天 71 秒内、同一网络）

跑法：`packages/api/tool/rank_sample.dart`，走 app 自己在用的 `CatalogClient`（同一签名策略、同一重试器），所以读到的是**产品将来能读到的**，不是抓包猜的。重试器设为 `NetworkRetry(delays: const [])`（不等待，只记形态）。

| 文件 | `at`（UTC） | short_play 词表 | comic_series 词表 | ai_series 词表 | 三块榜 | 三类型 feed |
| --- | --- | --- | --- | --- | --- | --- |
| `live-sample.json` | 2026-10-30T02:04:01Z | 缺（空 200） | 9 维 | 7 维 | 3/3 各 10 条 | 漫剧 18 / AI 18 / 真人剧**失败** |
| `sample-1.json` | 02:04:56Z | 缺 | 缺 | 缺 | 3/3 各 10 条 | 漫剧 18 / AI 18 / 真人剧**失败** |
| `sample-2.json` | 02:05:04Z | 7 维 | 8 维 | 7 维 | 3/3 各 10 条 | 真人剧 18 / 漫剧**失败** / AI**失败** |
| `sample-3.json` | 02:05:11Z | 7 维 | 缺 | 7 维 | 3/3 各 10 条 | 真人剧 18 / 漫剧**失败** / AI 18 |

结论（`【实测】`，证据 README §1 + 四份 JSON 顶层 `feeds`/`filterVocabulary`/`leaderboards` 逐项复核）：

1. 词表与 feed **按类型分次缺席**：真人剧成功 **2/4**、漫剧 **2/4**、AI 剧 **3/4**；缺席形态统一为 `IncompleteCatalogResponse: 内容接口未返回数据，请稍后重试`（上游 **HTTP 200 + 空 body**，`catalog.dart:588-595` 因此把该客户端的请求策略升级为签名请求，不旋转身份、不伪造凭据）。词表与 feed 打同一个 `landpage/v` 端点，但**每次请求独立失败**，不能由一个的成功推另一个：sample-1 三类型词表全缺而漫剧/AI feed 各回满 18 条；sample-2 三类型词表全有而漫剧/AI feed 失败。所以「筛选行可缺」「feed 可缺」「榜单全通」是三种独立状态。
2. 榜单**四次全通**、每块 10 条、名次稳定（推荐榜第 1 名一直是《糯糯下山，师兄们都慌了》）。「榜」比「筛选词表」可靠 → **筛选与榜单必须解耦**。
3. 四次取样覆盖矩阵是 4 个样本，不是 4 次独立接口契约。维度项数会跨日漂移（见 §4.1 的 26/80 对照），因此**任何条数、名称、id 都只能现读，不能常量化**。

### 1.2 脱敏范围（读什么、不读什么）

`rank_sample.dart` 用 `_isSensitive` 拦键名、`shape()` 把 >40 字符的字符串折成 `<string:N>`。留样**只有**：维度名、`selector_item_id`、`cate_*` id、榜卡的标题/集数/热度文案/评分/徽标/主色，以及字段是否存在与是否为 null 的形状读数。评论只记条数。

**没有落盘**：URL、请求头、签名参数、媒体 key、cookie、手机号/设备号，也没有任何整包响应体（`docs/evidence/ranking-fields/README.md:9`）。因此本文所有字段路径来自**源码直读 + 脱敏形状读数**，不含任何真实签名材料。

### 1.3 哪些是实测、哪些是推断

| 结论 | 级别 | 依据 |
| --- | --- | --- |
| 9 维按类型发布、真人剧主题 29/设定 42、漫剧独有画风/状态 | 【实测】 | 四次并集，`sample-2.json` 真人剧 29/42、`live-sample.json` 漫剧 9 维 |
| 词表/feed 按类型缺席、榜单全通 | 【实测】 | §1.1 矩阵 + 四份 JSON 逐项复核 |
| `cell_selector` 发布 5 赛道 / 25–27 榜块、`inner_rows` 全空 | 【实测】 | 四份 JSON `cellSelectorSample`；块数 25/27/27/26 |
| 位次=下标、热度取 `rec_text_item`、推荐榜 `rank_version` 空串、30 卡 `rec_arrow_type` 全 0 | 【实测】 | 四份 JSON `leaderboards.*` |
| `play_cnt` 与热度差四个数量级、**不可并排** | 【实测】 | 热播榜第 3/4 名：1035/984 vs「6182万/6038万热度」 |
| 「日/周/月」不能做 | 【实测事实 + 设计决策】 | `inner_rows` 四次全空是实测；「删掉该设计」是据此作出的决策 |
| 「更新于 HH:MM」而非「实时」 | 【推断】 | `rank_version` 是整分钟 epoch（实测），滞后取样 0–4 分钟（实测）→ 文案口径是推断 |
| 趋势箭头语义未证实 | 【推断】 | 字段位存在且 30 卡全 0（实测），语义无法从 0 反推 → 保持虚线占位 |
| 「上游按 HTTP 200 空 body 做节流」 | 【推断】 | 实测形态如此；诱因（节流/风控/灰度）未观测，不要写进界面 |
| 签名分支策略与参数顺序 | 【实测（源码）】 | `catalog.dart:497-613`、`video_model_client.dart:107-180`；未抓包验证线上字节 |

### 1.4 时点说明（重要，不要混淆）

证据 README（2026-10-30）记录的是**当时**的实现状态：`_selection()` 只组 7 键、画风/状态两键没发、`_themes()` 只读一行。当前基线（`5a45689`）**API 层已追上**：`catalog.dart:24-32` 的 `catalogDimKeys` 已含 `category_dim_art_style` 与 `creation_status`，`_selection()`（`catalog.dart:641-649`）按 `catalogDimKeys` 全集组键；`FilteredCatalogRepository.filterRows()` 已存在，app 的 `library_page.dart:1996-2008` 走 `filterRows()`，`discover_filter_page.dart` 已落「更多筛选」入口页；榜单侧 `ranking_controller.dart` 已从 `cell_selector` 现读赛道×榜块。

**对原型的口径**：上游数据契约没变，§1.1 的可用性事实与 §6 的硬约束仍成立；但不要再把「app 只有两个筛选」「只接 3 块榜」写成当前代码现状——它们是**2026-10-30 取样时的实现缺口**，用于解释为什么证据要单独留样。三端原型按**上游真值**画，不按某一版 app 的旧缺口画。

---

## §2 实体与关系图谱

### 2.1 实体字段表（字段 / 类型 / 来源 / 备注）

**内容域（`packages/api/lib/src/catalog.dart`）**

| 实体 | 字段 | 来源（上游路径或计算） | 备注 |
| --- | --- | --- | --- |
| `Drama` | `id: String` | `video_data[0].series_id` → `book_id` → `value.book_id` → `search_result_id`（`_first` 顺序） | 榜卡与 feed 共用；空 id 的行被 `_browse`/`_rankBoard` 丢弃 |
| | `title: String` | `series_title` / `title` / `detail.series_title` / `value.name`，再 `_clean` 去 HTML 标签 | |
| | `cover: String` | `series_cover` / `cover` / `detail.series_cover` | 脱敏样本不含 URL |
| | `intro: String` | `series_intro` / `video_desc` / `detail.series_intro`，`_clean` | |
| | `episodeCount: int` | `episode_cnt` 或 `detail.episode_cnt` | 搜索路径另有 `>0` 过滤 |
| | `tagNames: List<String>` | `category_schema`（字符串化 JSON 的 `name`）优先，回退单个 `tag_info.text`；**故意忽略** `cover_tag_info_list` | 同题材推荐据此匹配（`related_dramas` 证据） |
| `Episode` | `vid: String` | 详情接口 `video_list[].vid`；官网回退 `vid_list[]` | 必须匹配 `^\d{1,30}$`，不透明 token 触发换源 |
| | `index: int` | `vid_index`；官网回退用数组下标 +1 | 两路都是 1 起 |
| | `title: String` | `video_list[].title`，`_clean` | |
| | `accessibleCount: int?` | 官网 `accessible_episode_cnt`，`min(值, vids.length)` | 限免边界，`beyondFree = index > accessibleCount` |
| | `locked: bool` | 默认 false；第三方适配器归一时填 | 仅提示，不绕过鉴权 |
| `DramaDetail` | `drama: Drama` + `episodes: List<Episode>` | `Drama.fromJson` + 两路详情比较 | 取集数更多的一路，继承限免标记 |
| `CatalogPage` | `items: List<Drama>` + `nextCursor: String?` | `data.video_data[]` + `has_more`/`next_offset` | `nextCursor` 是 offset 字符串（feed）或 base64url JSON（搜索） |
| `CatalogFilter` | `name` / `id` | `selector_rows[].items[].show_name` / `selector_item_id` | `id` 为空或 `name` 为空的行被丢弃 |
| `CatalogDim` | `key` / `label` / `selectionType` / `items` | 行 `type`（或 `row_name` 反查）/ `row_name` / `selection_type` / `items[]` | **单选/多选由上游给**，前端不猜 |
| `CatalogQuery` | `genre` / `sort` / `dims` / `cursor?` / `seen` | 调用方输入 | `dims` 键必须 ∈ `catalogDimKeys`，否则 `ArgumentError` |
| `CatalogRequestScope` / `RequestBudget` / `MetadataTiming` | 取消/总期限/隐私计时 | `request_control.dart` | 计时只含操作名与耗时，不含 URL/签名 |

**榜单域（`packages/api/lib/src/ranking.dart`）**

| 实体 | 字段 | 来源 | 备注 |
| --- | --- | --- | --- |
| `RankTrack` | `id` / `label` / `boards` / `selected` | `cell_selector.outer_row.items[]` 的 `selector_item_id` / `show_name` / `sub_cell_selector` / `is_selected` | `selected` 是上游标记的默认赛道 |
| `RankBoard` | `id` / `label` / `selected` | `sub_cell_selector.outer_row.items[]` 同上 | 无子选择器的赛道 `boards` 为空（演员赛道在 `live-sample` 即如此） |
| `RankEntry` | `drama: Drama` | `cell_data[i].video_data` → `Drama.fromJson` | |
| | `position: int` | **数组下标 +1**，上游无名次字段 | |
| | `heat: String?` | `rec_text_item.RecommendText`（如「997万推荐」） | 界面唯一允许的「热度」口径 |
| | `collect: String?` | `secondary_info_list[].content` 中含「收藏」的第一条 | 「422.8万收藏」 |
| | `score` / `badge` / `subtitle` | `score` / `tag_info.text` / `sub_title` | 「8.2」/「爆剧」/「玄幻·全63集」 |
| | `dominateColor: String?` | `color_dominate`，须匹配 `^#(6|8 位 hex)$` | 只当占位主色，不当封面 |
| | **无 `play_cnt`** | 故意不保留 | 与热度差四个数量级，禁止并排 |
| `RankPage` | `entries` / `nextCursor?` / `updatedAt?` / `tracks` / `unrecognizedCards` | `cell_data[]` / `has_more`+`next_offset` / `rank_version` / `cell_selector` / 无法解析的卡计数 | `unrecognizedCards` 让演员榜「不是剧」可被说明，而不是被当空榜 |

**播放域（`packages/api/lib/src/video_model_client.dart`、`playback_routes.dart`）**

| 实体 | 字段 | 来源 | 备注 |
| --- | --- | --- | --- |
| `PlaybackRouteId`（枚举 8 值） | `webPublic` / `appVideoTabV5` / `appPlayerV5` / `appSingleV1` / `appMultiV1` / `appMultiV1Hl` / `legacyPreload` / `webAnonymous` | `playbackRoutes(webFirst, set)` 产出有序梯 | `appMultiV1Hl` 换 host；`webAnonymous` 需 `seriesId` |
| `VideoTrack` | `url` / `spadeA` / `definition` / `size` / `userAgent` / `referer` / `fromWeb` / `source` / `format`（mp4/hls）/ `candidates?` / `policy?` | `selectTrack()` 从 `video_list` 选：<br>编码 `h264>hevc>其他`，`spade_a` 须能解包出合法 key，候选 `main_url`/`backup_url`/`backup_url_list` | `encrypted = spadeA.isNotEmpty`；官网轨 `fromWeb=true`、明文 MP4 |
| `VideoQuality` | `value` / `label` / `width` / `height` | `availableQualities()` 逐个分辨率校验可播后生成 | 首项恒为 `best/自动` |
| `SourceMatch` | `sourceId` / `sourceLabel` / `drama` / `detail` | `SourceResolver.resolve()`：跨源搜索 → 标题精确/包含匹配 → 详情 | `episodeAt(index)` 按 index 对齐，越界取最后一集 |

### 2.2 关系图（ASCII）

```
                   ┌──────────────────────── landpage/v (POST) ────────────────────────┐
                   │  data.video_data[]              data.selector_rows[]              │
                   └──────────┬───────────────────────────┬───────────────────────────┘
                              │ Drama.fromJson            │ _dimKeyOf + items
                              ▼                           ▼
                        ┌───────────┐              ┌──────────────┐
                        │  Drama    │              │  CatalogDim  │
                        │ id,title, │              │ key,label,   │
                        │ episodeCnt│              │ selectionType│
                        └─────┬─────┘              └──────┬───────┘
                              │                           │ 1..n
                              │                           ▼
                              │                    ┌───────────────┐
                              │                    │ CatalogFilter │
                              │                    │ name(show_name)│
                              │                    │ id(sel_item_id)│
                              │                    └───────────────┘
                              │ CatalogPage{items,nextCursor}
                              ▼
   ┌────────────────────── cell/change/v (GET) ──────────────────────┐
   │ data.cell_view.cell_data[i] → video_data[0]                     │
   │   └─ Drama.fromJson ──► RankEntry{drama,position,heat,collect,…} │  ×10/块
   │ data.cell_view.cell_selector → RankTrack[] ──► RankBoard[]       │  5 赛道 / 25–27 块
   │ data.rank_version → updatedAt?（推荐榜 '' → null）               │
   └──────────────────────────┬──────────────────────────────────────┘
                              ▼
                        ┌───────────┐
                        │  RankPage │── unrecognizedCards（演员榜条目不是剧）
                        └─────┬─────┘
                              │ 榜单卡点进去（同一 Drama.id）
                              ▼
              ┌───────── detail (app 接口 + 官网两页竞速) ─────────┐
              │ data[id].video_data.video_list[]  /  player 页       │
              └──────────────────┬───────────────────────────────────┘
                                 ▼
                     ┌────────────────────┐
                     │ DramaDetail        │
                     │  Drama + Episode[] │── Episode.accessibleCount（限免边界）
                     └─────────┬──────────┘
                               │ Episode.vid（纯数字）
                               ▼
   ┌─────── playback route ladder（8 路由，webFirst 可重排）────────┐
   │ fetchVideoInfo(vid,host) → video_model.video_list / fallback_api │
   └──────────────────┬───────────────────────────────────────────────┘
                      ▼
              ┌───────────────┐         ┌──────────────────┐
              │  VideoTrack   │────────►│  VideoQuality[]  │
              │ url/spadeA/…  │         │ best + 720p/…    │
              └───────┬───────┘         └──────────────────┘
                      │ 播放失败
                      ▼
              ┌──────────────────┐
              │ SourceResolver   │──► SourceMatch（跨源同名，排除当前源）
              └──────────────────┘
```

**关键关系语义**：

- `Drama` 是贯通三域的主键实体；`RankEntry` 挂一个 `Drama` + 榜专有展示信号；`DramaDetail` 是 `Drama` 的展开（多 `Episode`）；`VideoTrack` 由 `Episode.vid` 换得。
- **榜单请求不吃 genre/theme**：`rankBoard(track, board, cursor)` 的入参里没有它们（`ranking.dart:81-85`）。所以「榜单是目的地」在数据层天然成立。
- **词表与 feed 同源但异用途**：都打 `landpage/v`，靠 `need_selector_panel`/`req_type` 区分；`themes()` 只返回主题一行，`filterRows()` 返回全部行。
- **演员榜例外**：`RankEntry.drama.id` 为空时计入 `unrecognizedCards`，不能假设每条榜卡都挂得住 `Drama`。

---

## §3 请求契约与参数

### 3.0 公共：主机、签名、重试

| 项 | 值 / 策略 | 来源 |
| --- | --- | --- |
| 元数据主机 | `api5-normal-sinfonlinea.fqnovel.com`（`AppSettings.apiHost` 代码默认；`API-reference.md` §5 的 1.1.1 配置同为 sinfonlinea，二者一致） | `app_settings.dart:136` |
| 播放主机 | `api5-normal-sinfonlineb.fqnovel.com`（`videoHost`），另有换 host 路由 `api5-normal-hl.fqnovel.com` | `app_settings.dart:137`、`playback_routes.dart:58-62` |
| 签名 | `PureSign.sign(url, bytes, ts)` + `branchOf(url, bytes, ts)`；列表类只在 `signLists=true` 或**收到空 body 后升级**本客户端策略时签；搜索/详情恒签 | `catalog.dart:497-613` |
| 公共 query | `aid=8662`、`app_name=novelread`、`version_code/version_name`（catalog 7.2.2.32/72232；video 7.1.3.32/71332）、`channel=audit`、`device_platform=android`、`device_type=audit-windows`、`os_version=12`、`device_id`、`_rticket` | `catalog.dart:528-541`、`video_model_client.dart:80-106` |
| 请求节流 | 相邻请求起点至少 260ms（`_queue` + `_lastRequest`）；签名分支最多试 32 次（catalog）/ 128 次（video） | `catalog.dart:506-518`、`video_model_client.dart:158-178` |
| POST 头 | `content-type: application/json; charset=utf-8`、`x-ss-stub: md5(body).toUpperCase()`、`content-length` | `catalog.dart:568-572` |
| Retry | `NetworkRetry`：catalog 默认 `maxRecoveries=2`、delay 300–500ms + 800–1000ms；**空信封/HTTP 200 空 body 才给满 recovery，传输错误只给 1 次**；风控/过期会话/业务码不重试；429 读 `Retry-After`（超过剩余期限则不睡） | `network_retry.dart:32-167` |
| 总期限 | `CatalogRequests.run` 每键一个 `RequestBudget`：catalog 12s、video 20s；同键在途合并、取消传播到 Dio `CancelToken` | `request_control.dart:159-266` |
| 缓存 | 词表 6h/类型；详情 6h（限免前缀降级 10min）、100 条/2MB；播放信息 3min、256 条/4MB | `catalog.dart:337-341, 942-962, 1068-1072`、`video_model_client.dart:288, 303-305` |

### 3.1 browse / browseFiltered（feed 与筛选共用）

- **请求**：`POST /reading/distribution/category/landpage/v`（body）

| 参数 | 值 | 说明 |
| --- | --- | --- |
| `req_scene` | `short_play` → `default`；否则原值 `comic_series` / `ai_series` | 换类型 = 换页 |
| `select_items` | `_selection(genre, sort, dims)`：7 维键（`category_dim_theme`/`category_dim_role`/`category_dim_epoch`/`category_dim_art_style`/`creation_status`/`gender`/`online_time`）各一列 + `genre:[genre]` + `sort:[sort]` | 未选的键**必须送空数组**（上游把空数组当「不限」）；键名不在 `catalogDimKeys` 直接 `ArgumentError` |
| `offset` | `int.tryParse(cursor ?? '0')` | **唯一换内容的杠杆**（见 §4.4） |
| `limit` | `browsePageSize`，默认 18，允许 1–50 | 实测样本 18 |
| `filter_ids` | `seen.join(',')` | 不是「换一批」开关，只是客户端去重清单 |
| `session_id` | 默认 `''` | 实测换数字/UUID 都是同 18 条 |
| `need_selector_panel` / `req_type` | `false` / `'only_content'` | 与词表请求区分 |
| `client_req_type` | `3` | |

- **出参**：`data.video_data[]` → `Drama`；`has_more`、`next_offset`/`offset` → `CatalogPage.nextCursor`（有更多且 `next>offset` 才给）。行去重条件：`id` 非空且不在 `seen`。
- **校验**：`genre ∈ {short_play, comic_series, ai_series}`、`sort ∈ {online_time, hot_score, hot_collect}`，否则 `ArgumentError`。

### 3.2 filter / themes（词表）

- **请求**：同一端点，`need_selector_panel: true`、`req_type: 'default'`、`offset: 0`、`limit: 1`、`select_items` 全空。
- **出参**：`data.selector_rows[]` → `CatalogDim` 列表；`_dimKeyOf` 先按行 `type` 匹配 `catalogDimKeys`，再按 `row_name` 反查 `catalogDimRowNames`（主题/设定/背景/画风/状态/受众/时间）；无 key 或无 items 的行**丢弃而不是补空**。
- **降级**：请求失败向上抛（页面可「重试」）；但**空词表回落**到该类型上次成功值（6h TTL），因为上游按请求发词表、同一类型前一分 9 维下一分 0 维。`themes()` 仍只返回主题一行，`filterRows()` 返回全部。

### 3.3 rank（榜单）

- **请求**：`GET /reading/bookapi/bookmall/cell/change/v`（query）

`cell_id=7470092475068071998`、`tab_type=26`、`client_req_type=2`、`client_template=2`、`screen_width_px=1350`、`selected_items=track`（默认 `rankSeedTrack='comic_series_rank'`）、`sub_selected_items=board?`（**省略时上游按 `is_selected` 给默认榜**）、`session_uuid=` 新 UUID v4、`offset`（>0 才带）。`track`/`board` 都过 `validateSelectorId`（`^[a-z0-9_]{1,64}$`）。

- **出参**：`data.cell_view.cell_data[]` → `RankEntry[]` + `cell_selector` → `RankTrack[]`；`data.rank_version` → `updatedAt`（空串/不可解析/早于 1e9 秒 → `null`）；`has_more`/`next_offset` → `nextCursor`（API 解析，但 app 侧下拉刷新不消费，见 §6）。
- **坑**：node `_rankBoard` 把 `unrecognizedCards` 计数后**不丢**，留给界面说「这一榜的条目不是剧」。

### 3.4 detail（详情 / 分集）

两路可配置顺序（`DetailSourceOrder`，默认 `webFirst`，可切 `appFirst`）：

1. **App 富接口**：`POST /novel/player/multi_video_detail/preload/v1`，body `series_id`、`dr_scene='preload'`、`biz_param`（`detail_page_version:0`、`disable_digg_stat:false`、`image_shrink_datas_str` 用源码常量、`need_all_video_definition:false`、`need_mp4_align:false`、`screen_width_px:'900'`、`source:7`、`use_os_player:false`、`use_server_dns:false`）。出参 `data[id].video_data.video_list[]` → `Episode`（`vid_index`/`vid`/`title`）。
2. **官网两页竞速**：`GET /player/{id}` 与 `/detail?series_id={id}` 并行（各 6s），任一解析出与请求一致的分集即用；`parseEpisodeListHtml`（带身份与去重校验、绝不从推荐位取数）优先，旧页回退 `vid_list` 正则。

**换源判据**：集数少于声明 或 有非数字 vid（不透明 token）→ 走另一路补齐，取集数更多的一路。两路都失败抛第一路错误。详情 6h 缓存，限免前缀降级 10min。

### 3.5 landpage（同 §3.1，两种形态）

`latest`（`online_time` + 非短剧附加 `online_time=[days_7]`）、`browse`（带筛选映射）、`filters`（`need_selector_panel=true`）共用同一路径。官方 Node 1.1.1 本地服务把它们映射为 `/latest`、`/browse`、`/filters`（`API-reference.md` §2/§5），**本地服务不是本契约的数据源**。

### 3.6 search（三层）

1. 官网 JSON：`$siteOrigin$searchResultPath?aid=8662&query=…&page=N`（免签，6s），空列表即到头；`searchListFromJson` / `searchHasMore`。
2. 官网 SSR：`GET /search/{query}` 正则捞 `"searchList"`（JSON 结构变化时的兜底）。
3. App：`GET /reading/bookapi/search/tab/v`，query `query`、`tab_name=feed`、`search_source=1`、`offset`、`count=10`、`use_correct=true`、`passback?`、`search_id?`。出参 `search_tabs[0].data[]`、`next_offset`、`passback`、`search_id`、`has_more`。

游标是 base64url(JSON)：官网层 `{'web': page+1}`，App 层 `{'offset','passback','search_id'}`。**第 1 层翻到第 2 页后继续在官网翻**，不换 App 源（排序/去重口径不同，会重复）。

### 3.7 playback（取址）

- **身份**：每次未命中都先 `PlaybackDeviceRegistry.get()`（ttEncrypt 匿名注册，`device_id`/`iid`/`cdid`），失败丢弃、成功复用进程内。
- **请求**：`POST /novel/player/multi_video_model/v1/`，body `mixed_video_id_map:{"1004":[vid]}` + `biz_param`（`device_level:3`、`video_platform:1024`、`need_all_video_definition:true` 等）；query 含固定设备模板 + 注册身份 + `ts`/`_rticket`（滚动 `_rticket` 直到 `branchOf==0`，最多 128 次）；头含 `playbackUserAgent`、`x-ss-req-ticket`、`x-tt-dt:''` 等。
- **出参**：`data[vid].video_model` 内联 `video_list` 时用之；否则取 `fallback_api` 再 `GET`（仅 UA）→ `video_info.data.video_list` + `key_seed`。`selectTrack` 选可播轨 → `VideoTrack`。
- **重试**：`playbackRetry()` = 3 次 recovery，delay ≈700–900ms / 2–2.3s / 4–4.5s（按秒窗口而非单次请求）。业务码非 0 = 答案不是故障，不重试，抛 `PlaybackUnavailable`。
- **路由梯**：`extended`（默认）8 路由；`webFirst` 仅对 `best/auto/空` 生效，`preferApp` 把官网层退到末尾。每条失败只记 `onRouteFailure(routeId, failureType)`（无 URL/签名），最终抛第一条 App 错误原类型。

### 3.8 跨源（xifan / dramabox / reelshort / hema / custom）

`SourceAdapter` 统一 5 方法（`browse`/`search`/`detail`/`fetchTrack` + `id`/`label`/`kind`/`matches`/`enabled`）：

| 源 | 主机 | 代表路径 |
| --- | --- | --- |
| 红果 hongguo | 内置 | 走 §3.1–3.7，恒启用；`matches` = 纯数字 id |
| 西饭 xifan | `xifan-api-cn.youlishipin.com` | `/xifan/drama/portalPage`、`/xifan/search/getSearchList`、`/xifan/drama/getDuanjuInfo`；明文 MP4、无 CENC |
| Dramabox | `www.dramabox.com` | `/browse`、`/search`、`/drama/{bookId}`（SSR/Next 数据） |
| ReelShort | `www.reelshort.com` | `/`、`/api/ms/hall/webInfo`（fallback）、`/movie/{slug}-{bookId}`、`/episodes/...`、`/search` |
| 河马 hema | `www.kuaikaw.cn` | `/browse[/slug][/page]`、`/drama/{bookId}`、`/seo/video/6007` |
| custom | 用户配置 | 连通性测试 `SourceTestCapability`，未给字段先建骨架 |

`SourceResolver` 跨源同名解析顺序：精确标题 > 互相包含；detail 延后到确定返回哪个源；总预算 8s；红果永不在候选中。

---

## §4 数据可用性矩阵

### 4.1 词表维度 × 类型（实测项数 / 成功率）

9 维来自上游并集；`—` = 该类型**从未发布**这一维（不是「本次没给」）。

| 维度（`type` / `row_name`） | 真人剧 short_play | 漫剧 comic_series | AI 剧 ai_series |
| --- | --- | --- | --- |
| `genre` / 全部体裁 | 3（与词表请求同生共死，缺席请求里整行没有） | 3 | 3 |
| `category_dim_theme` / 全部主题 | **29**（`sample-2`；`detail-related` 10-30 另测 26 → 项数会漂） | 8 | 8 |
| `category_dim_role` / 全部设定 | **42**（同日另测 80，漂移更大） | 8 | 8 |
| `category_dim_epoch` / 全部背景 | 11（同日另测 24） | 9 | 9 |
| `gender` / 全部受众 | 2（`1`男频 / `0`女频） | 2 | 2 |
| `online_time` / 全部时间 | 4（`days_7/14/30/90`） | 4 | 4 |
| `sort` / 全部推荐 | 3（`online_time`/`hot_score`/`hot_collect`） | 3 | 3 |
| `category_dim_art_style` / 全部画风 | **—** | **3**（`cate_5415/5416/5417`） | **—** |
| `creation_status` / 全部状态 | **—** | **2**（`creation_status_0/1`） | **—** |
| **词表整体成功率** | **2/4** | **2/4** | **3/4** |
| **feed 成功率（同端点）** | **2/4**（成功时 18 条 + `nextCursor=18`） | **2/4** | **3/4** |

- `selection_type` 四次样本全为 `2`；具体单选/多选语义以字段为准，**不要前端写死**。
- 真人剧 29/42/11 与 `detail-related-2026-10-30` 的 26/80/24 同属实测，说明**维度项数跨请求/跨日漂移**；原型写「该类型本次给 n 项」而不是固定数字。

### 4.2 榜单可用性

| 项 | 实测 | 降级形态 |
| --- | --- | --- |
| 推荐/热播/新剧三块 | **4/4 次全通**，各 10 条，名次稳定 | 无（样本内未失败） |
| 赛道数 | **5**（`all` / `comic_series_rank` / `human` / `ai_playlet` / `ranklist_celebrity`），四次都在 | 某赛道本次可整个缺 `sub_cell_selector`（演员赛道 `live-sample` 0 块） |
| 榜块数 | **25 / 27 / 27 / 26**（并集 27） | `sample-3` 全部赛道少返回臻果榜，且赛道顺序变化；**不得写死条数/顺序** |
| `inner_rows`（周期维） | **四次全 `[]`** | 日/周/月**不做**（不是暂缓） |
| 演员赛道 2 块 | 剧星榜 `ranklist_series_actor` / 星光榜 `ranklist_actor_fans` | 条目不是剧 → `unrecognizedCards`，界面与剧榜分开 |
| 「全部」赛道 | 独占臻果榜/预约榜 `ranklist_subscribe`/追更榜 `ranklist_chase_update`（另两次也独占） | 不是其余赛道的并集 |
| `rank_version` | 推荐榜恒 `''`；热播/新剧给整分钟 epoch（`1793325600`=02:00Z、`1793325840`=02:04Z） | 空串 → 不显示「更新于」；非空 → 只写分钟，不写「实时」 |
| 趋势 `rec_arrow_type` | 30 卡全 `0`（位于 `secondary_info_list[].rec_arrow_type`） | 画虚线占位并注明语义未证实 |

### 4.3 榜卡字段可用率（`videoSignalNonNullCounts`，单次 10 卡）

| 字段 | 非空 | 界面可用性 |
| --- | --- | --- |
| `series_id` / `title` / `play_cnt` / `score` / `episode_cnt` / `duration` / `content_type` / `rec_text_item` / `secondary_info_list` / `category_schema` / `color_dominate` / `sub_title` / `sub_title_list` | 10/10 | 可用；但 `play_cnt` **禁止并排**（见下） |
| `recommend_info` / `recommend_group_id` / `recommend_reason_list` | 10/10 | 本轮不用 |
| `tag_info` | 推荐榜 **1/10**、热播榜 **5/10**、新剧榜 **9/10** | 徽标有无随榜而变 → 按字段显隐，不占位、不画空白框 |
| `hot_comments` | 4/10 | 只记条数，本轮不用 |
| `book_exist` / `copyright` / `disable_play` / `pay_info` / `support_listen` | 10/10 | 本轮不用 |

**两条硬坑（复核实测）**：

1. `play_cnt` 与 `rec_text_item` 不是一个口径：热播榜第 3/4 名《遇棠方知涉：被偏执大佬黏上了3》《烛九阴第八季》 `play_cnt` = **1035 / 984**，而 `rec_text_item.RecommendText` = **「6182万热度」/「6038万热度」**，差四个数量级。一张卡只许出现一个「热度」，取 `rec_text_item`；`play_cnt` 不得并排显示。
2. `rank_version` 整分钟且滞后取样时刻 **0–4 分钟** → 「更新于 10:04」可以，「实时」不可以，更不能在三块榜上统一写「每日更新，统计前一日」（统计窗口未证实）。

### 4.4 feed 确定性与深度（`feed-rotation-2026-11-01`）

| 假设 | 读数 | 结论 |
| --- | --- | --- |
| 上游按设备/会话给不同推荐 | 同参连发 `sameParamsIdenticalOrder:true`（18/18 同序）；`session_id` 换数字/UUID/between 都是 18 | 否，同参确定性，且不认 session |
| `filter_ids` 是「换一批」开关 | 填 18 个已展示 ID → 客户端回 0 条，但上游 `next_offset` 照常到 18（上游把那一页原样重发） | 否，只是客户端去重清单 |
| `offset` 换得动内容 | offset 18/90/360/900/2000/5000 各回满 18 条，与首页重合 0 | 是，列表很深；唯一杠杆 |
| 顶端页自己会换 | 36 秒内两个进程 18/18 相同；15 分钟间隔换页 | 会换，稳定窗口夹在 36s–15min（未二分） |

产品侧对策在**调用方**：冷启动/下拉第一发用快照已落盘的 `nextCursor` 起步 + 当前屏 ID 作 `seen`，去重清空则回顶端，超过 90 行（约 5 屏，产品取舍非协议边界）回卷到顶端。`CatalogClient` 保持「参数定 = 请求定」，已撤销旧的 API 层随机窗口。

### 4.5 延迟与失败形态（`network-latency`）

- 正常单跳 transport ≈ **0.2–0.6s**；空 body 重试：实测连续 3 次 `status:200, bytes:0` 后第 4 次拿到 59KB；`themes` 首次常需 2–3 次尝试（≈2.2s，backoff 占 1.2s）。
- 词表 6h 进程内缓存命中后 `attempts:0, elapsed≈0.08ms`，是必要的容错。
- 失败形态按优先级：**HTTP 非 200**（`CatalogError('内容接口 HTTP …')`）→ **200 空 body**（`IncompleteCatalogResponse`，触发重试/签名升级）→ **业务码非 0**（`CatalogError`）→ **结构不完整**（`need_selector_panel`/`only_content` 缺关键数组 → `IncompleteCatalogResponse`）。

### 4.6 实测样本值速查（供原型直接引用，全部来自 `live-sample.json`）

> 这一节是**具体值**而非口径：原型可直接抄，但不得据此推断「每次都是这些值」——赛道块数、词表项数会漂（§4.1/§4.2）。

**（1）赛道漂移四次对照**

| 样本 | 全部 `all` | 漫剧 `comic_series_rank` | 真人剧 `human` | AI 剧 `ai_playlet` | 演员 `ranklist_celebrity` | 合计 |
| --- | --- | --- | --- | --- | --- | --- |
| `live-sample` | 9 | 4 | 6 | 6 | **0（整个 `sub_cell_selector` 缺失）** | 25 |
| `sample-1` | 9 | 4 | 6 | 6 | 2 | 27 |
| `sample-2` | 9 | 4 | 6 | 6 | 2 | 27 |
| `sample-3` | **8（少 `ranklist_prestige` 臻果榜）** | 4 | 6 | 6 | 2 | 26 |

`sample-3` 的赛道**顺序也变了**：全部 / 真人剧 / 漫剧 / AI 剧 / 演员。→ 顺序与条数都不许写死。

**（2）漫剧 `comic_series` 主题词表 8 项（真值，id 原样）**

| show_name | `selector_item_id` |
| --- | --- |
| 剧情 | `cate_316` |
| 奇幻 | `cate_6` |
| 玄幻 | `cate_7` |
| 末世 | `cate_68` |
| 脑洞 | `cate_755` |
| 豪门 | `cate_936` |
| 科幻 | `cate_1092` |
| 冒险 | `cate_1182` |

> 注意：`comic_series` 是**漫剧**，不是真人剧。真人剧 `short_play` 的主题在 `sample-2` 是 29 项（另一次同题材证据测得 26 项），不可与本表混用。

**（3）推荐榜前 5 条（`cell_data` 下标 = 位次）**

| 位次 | 标题 | 集数 | `tagNames` |
| --- | --- | --- | --- |
| 1 | 糯糯下山，师兄们都慌了 | 63 | 萌宝 / 异界 |
| 2 | 万妖图录传第一季 | 81 | 玄幻 / 穿越 / 系统 / 逆袭 / 异界 |
| 3 | 搞笑疯人院：满级病友竟是大佬 | 82 | 恋爱 / 穿越 / 搞笑 / 都市 / 豪门 |
| 4 | 末日漂流：从小木筏开始无限升级 | 104 | 末世 / 系统 / 升级流 |
| 5 | 全球死考：刚下刑场你让我去考试第一季 | 154 | 脑洞 / 穿越 / 求生 / 无限流 / 异界 |

**（4）`browse(comic_series)` 前三卡（另一个口径坑）**

| 标题 | 集数 | `score` | `play_cnt` | `tag_info.text` | `color_dominate` | `sub_title_list[0].content` |
| --- | --- | --- | --- | --- | --- | --- |
| 从黑龙开始，吞噬诸天第二季 | 70 | 8.6 | 1018 | 新剧 | `#181010` | 382万 |
| 南星照寒林：破院发家 | 65 | 8.5 | 958 | 新剧 | `#302018` | 313万 |
| 世子爷装疯，满朝皆惊 | 206 | 8.5 | 1001 | 红果首发 | `#301008` | 396万 |

**坑（与 C10 同源、不同字段对）**：这里的 `play_cnt`=1018/958/1001 与 `sub_title_list[0].content`=「382万/313万/396万」也是两个口径，差三个数量级。browse 卡与榜卡一样：**只说一个「热度」，取文案字段（`browse` 取 `sub_title_list[].content`，榜卡取 `rec_text_item.RecommendText`），`play_cnt` 不并排显示**。徽标文案因卡而异（新剧 / 红果首发），按字段显隐。

**（5）`cellSelectorSample` 结构元数据**

`outer_row.selection_type = 3`、`outer_row.item_count = 5`、`outer_row.row_name = ''`、`outer_row.type = 'outer_row'`；顶层 `no_collapse_arrow = true`、`inner_rows = []`、`inner_title = ''`、`selector_display_style = 3`、`show_style = 0`。→ 赛道行不可折叠（`no_collapse_arrow`），且再次印证没有周期维（`inner_rows` 空）。

---

## §5 数据缺口与实现待办

### 5.1 上游有、当时 app 没接（【时点】：当前基线 API 层已补，原型按上游真值画）

1. **赛道×榜单**：上游发布 5 赛道 / 25–27 块；2026-10-30 取样时 app 只认漫剧赛道 3 块（`sub_selected_items ∈ {comic_series_hot_rank, comic_series_hot_play, comic_series_new_rank}`）。现 `catalog.dart:757-809` 的 `rankBoard(track, board)` 与 `ranking.dart:93-124` 的 `parseRankTracks` 已参数化，`ranking_controller.dart` 从响应现读赛道；**界面仍不得写死 3 块或任何条数**。
2. **完整词表**：上游按类型发 7–9 维；取样时 `_selection()` 只组 7 键、设定/背景/受众/时间恒送空数组、画风/状态从未发，`_themes()` 只读一行。现 `catalogDimKeys` 已含 7 维、`filterRows()` 已返回全表、`discover_filter_page.dart` 已提供「更多筛选」入口；**缺行分支（`filterRows()` 返回上次成功值或空）仍必须保留**。
3. **榜卡展示字段**：热度/收藏/评分/徽标/副标题/主色/更新时刻都有真值，`Drama` 模型当年一个都没留；现 `RankEntry` 已保留除 `play_cnt`/趋势外的全部字段。**趋势 `rec_arrow_type` 不能画实箭头**。
4. **演员赛道**：两块是演员榜、条目不是剧；现以 `unrecognizedCards` 计数，界面须把它与剧榜分区，不能当空榜。

### 5.2 app 曾经发了空值 / 仍需注意

- 未选维度必须送**空数组**（不是省略键）：`_selection()` 对 `dims` 未给出的键填 `const []`；省略键与空数组在上游是否等价**未实测**，不要改。
- 「推荐」不是第四档排序：`catalogSortKeys` 只有三项；旧界面「推荐」不对应任何 `sort`，须折回默认态，不能当第四种请求。
- `session_id` 默认空串是协议字段，不是用户身份；不要为「换内容」去改它（实测无效）。
- `filter_ids` 不是换一批开关；换内容只能靠 `offset`，且要由调用方带 `seen` 去重。

### 5.3 上游没有、不能做（做了就是编造）

| 需求 | 状态 | 原因 |
| --- | --- | --- |
| 榜单日/周/月周期、历史快照 | **删掉** | `cell_selector.inner_rows` 四次全空 |
| 推荐榜「更新于」 | 不做 | `rank_version` 恒空串 |
| 「实时」「每日更新统计前一日」 | 不写 | 实测整分钟、滞后 0–4min；统计窗口未证实 |
| 趋势箭头真实方向 | 虚线占位 | `rec_arrow_type` 30 卡全 0，语义未证实 |
| 榜单页「加载更多」追加续页 | 不做 | 位次是下标、页头时刻属本次答案；app 侧只读一页，下拉/页头刷新是同一 `track|board`、`cursor:null` 的替换语义 |
| 固定赛道数/榜块数/维度项数表单 | 不做 | 25–27 块漂移、维度项数跨日漂移；只能现读 |
| `play_cnt` 与热度并排 | 禁止 | 同一卡差四个数量级 |
| 从榜单反推「当前类型」 | 不做 | `rankBoard` 入参无 genre/theme；赛道是独立词汇 |

### 5.4 需要上游/后端确认（非前端能凑）

- 「全部」赛道独占三块榜的产品语义（臻果/预约/追更）是否要单独入口。
- 演员榜专用的条目模型（演员名/粉丝数等字段未取样，本轮只计数不建模）。
- 统计窗口文案（「每日更新」之类）需上游确认，当前只能写「更新于 HH:MM」。

---

## §6 对交互设计的硬约束清单（三端原型逐条对照）

> 编号供 PC / mobile / TV 原型与评审逐条打勾；每条都注明端面影响。

| # | 硬约束 | 实测依据 | 三端落点 |
| --- | --- | --- | --- |
| C1 | **筛选与榜单解耦**：词表失败/缺席时筛选行可整行消失，榜模块必须照常显示；二者不共用一次请求成功 | §1.1 词表 2/4–3/4 vs 榜 4/4 | 三端都要有「有词表/加载中/缺行/请求失败」四态；缺行 ≠ 空状态 |
| C2 | **维度按类型现读**：上游给几行画几行，漫剧独有画风/状态；不得画固定表单 | 9 维矩阵、漫剧 9 维 vs 真人剧/AI 7 维 | 抽屉/筛选面板按 `filterRows()` 行数渲染 |
| C3 | **单选/多选读 `selection_type`**，不由前端猜 | 行字段 `selection_type` | 交互控件形态由字段决定 |
| C4 | **维度项数不写死**：真人剧主题 29（另测 26）、设定 42（另测 80）会漂 | §4.1 | 用「本次 n 项」文案，横滑/滚动容器不限高死值 |
| C5 | **词表缓存容错**：空词表回落上次成功值，失败才可重试 | 6h TTL + 回落逻辑 | 原型数据状态机要含「缺行回落」 |
| C6 | **排序恒三档**：`最新上架/最高热度/最高收藏`，「推荐」不是第四档 | `catalogSortKeys` 与样本 `sort` 行一致 | 三端排序控件只列三项 |
| C7 | **赛道×榜单，不是周期**：5 赛道 / 25–27 块，条数顺序现读；`inner_rows` 全空 → 无日/周/月 | §4.2 | 榜单页两层并列切换；TV 榜块焦点语义按本端既有契约 |
| C8 | **某赛道无子榜时不画空 tab**；演员榜条目不是剧，另行说明 | 演员赛道 0–2 块漂移、`unrecognizedCards` | 三端缺子榜时隐藏该入口 |
| C9 | **位次 = 数组下标**，无名次字段；1–3 可强调但不编造名次文案 | `parseRankCard` position | 榜卡左侧序号链 |
| C10 | **只说一个「热度」**：榜卡取 `rec_text_item.RecommendText`，browse 卡取 `sub_title_list[].content`；`play_cnt` 一律不并排 | 榜卡 1035 vs 6182万（差四个数量级）；browse 卡 1018 vs 382万（差三个数量级） | 榜卡、发现页榜单入口卡、feed 卡统一口径 |
| C11 | **「更新于 HH:MM」仅当 `rank_version` 非空**；不写「实时」/统计窗口承诺 | 推荐榜空串、热播/新剧整分钟滞后 0–4min | 页头时间行可整行消失 |
| C12 | **趋势画虚线占位**，注明「字段位存在、语义未证实」 | 30 卡全 0 | 不画假箭头，不用颜色暗示方向 |
| C13 | **徽标按字段显隐**：推荐榜仅 1/10、热播 5/10、新剧 9/10 有 `tag_info`，无徽标不画空框 | `videoSignalNonNullCounts.tag_info` 三榜实测 | 榜卡徽标位按字段显隐 |
| C14 | **占位主色只作封面缺位时的底色**，不当封面、不当内容 | `color_dominate` 实测 | 封面加载失败时显示纯色块 |
| C15 | **榜单不吃类型/题材**：从榜单页进详情、从详情回榜单都不改写发现页筛选状态 | `rankBoard(track,board)` 无 genre/theme | 三端导航状态隔离 |
| C16 | **feed 换内容靠 `offset` 续位 + `seen` 去重**，不靠 `session_id`/`filter_ids`；冷启动续位 >90 行回卷顶端 | §4.4 | 信息流首屏/下拉刷新逻辑一致 |
| C17 | **详情只给限免前缀时标边界**，不伪装全集、不绕过鉴权 | `accessibleCount` / `beyondFree` | 选集区显示限免提示 |
| C18 | **播放失败走路由梯与跨源解析**，错误按「可重试/不可播/需鉴权」分类，不把空信封显示为格式错误 | 8 路由 + `SourceResolver` | 三端播放器错误态统一文案口径 |
| C19 | **搜索翻页不中途换源**：第 1 层第 2 页起继续官网 JSON，不切 App 搜索 | `_search` 的 `webPage>=1` 分支 | 搜索结果滚动去重 |
| C20 | **所有诊断只含路由 id / 操作名 / 耗时**，原型与实现不得出现 URL、签名头、媒体 key | 脱敏约定 + `MetadataTiming`/`onRouteFailure` | 读出窗/调试面板只显示参数名与条数 |

---

## 附：本文引用的一手证据清单

- `docs/evidence/ranking-fields/README.md` + `live-sample.json` / `sample-1.json` / `sample-2.json` / `sample-3.json`（四次运行矩阵、脱敏口径、9 维、赛道×榜单、榜卡字段、两条坑）
- `docs/evidence/feed-rotation-2026-11-01/findings.md`（feed 确定性、offset 唯一杠杆、冷启动续位）
- `docs/evidence/discover-ranking-2026-10-30/findings.md`（分层落地、桌面分支崩溃修复、下钻口径）
- `docs/evidence/detail-related-2026-10-30/live-sample*.json`（维度项数漂移、同题材命中率）
- `docs/evidence/related-dramas/live-sample.json`（同题材推荐回退「平台热门」）
- `docs/evidence/network-latency/*.json`（空 body 重试、缓存命中、单跳耗时）
- `docs/analysis/API-reference.md`、`docs/project-map.md`（本地服务映射与代码目录表）
- `docs/design/discover-filters-and-ranking.md` §1/§4/§8（分层、接口约束与真值口径）
- 源码：`packages/api/lib/src/{catalog,ranking,video_model_client,playback_routes,source_resolver,request_control}.dart`、`packages/api/lib/src/sources/*`、`packages/core/lib/src/config/app_settings.dart`、`packages/app/lib/features/library_page.dart`、`packages/app/lib/ranking/ranking_controller.dart`
