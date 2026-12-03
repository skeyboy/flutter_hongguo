# 契约：同步 reference 视频取源/编解码增量（egdi 全链路）

- 基线：main @ `b03e62c`（0.3.42+54），远端已同步（`git fetch origin`，main 与 origin/main 0/0）。
- 目标：补一个 reference 明确、可验证、主仓库确实缺失的协议增量，验证后发版（下一个版本号由主 agent 在发版阶段定）。
- 真理源：`references/hongguo-android`（pin `07791ca`，v8.1）与 `references/hongguo-web`（pin `28ade6b`，v1.3.4）。

## 0. 调研结论（先核对，避免重复修复）

三个 reference 子模块 + 主仓库逐项交叉核对，**以下已对齐，本轮不动**：

| 项 | reference | 主仓库 | 结论 |
|---|---|---|---|
| v5 medusa wire field 21 | web 0.16.14：377→312 | `playback_sign.dart:620` 已是 312 | 已对齐 |
| 29 字段 device query | Android `MobilePlayerV5.deviceQuery` | `v5DeviceQuery` 字段/顺序一致 | 已对齐 |
| branch 0 抖动 | `_rticket` 滚动至 branch 0 | `playback_sign.dart:711/752` 已滚动 | 已对齐 |
| video_tab 签名 GET | Android `requestVideoTab` / web `recoverFromVideoTab` | `appVideoTabV5` 路由 + `_v5VideoTabTrack` | 已对齐 |
| player/v1 gzip + need_all_video_definition | `v5Payload` | `v5PlayerBody` 一致 | 已对齐 |
| key_seed URL AES 解密 | `selectTrack` AES | `MediaUrlDecoder.decrypt(candidate, seed)` | 已对齐 |
| CENC/spade 解密 + 渐进式 faststart | Android ProgressiveVideoDataSource | `progressive_decrypt.dart` / `Mp4Cenc` | 已对齐 |
| BVC2(ByteVC2/VVC) 拦截 + AVC 优先 | web `CODEC_BYTEVC2` | `Mp4Cenc.isBvc2` + `selectTrack` rank(h264=0/hevc=1/其它丢弃) | 已对齐 |
| fallback_api 二跳 | web `getPlain(fallback_api)` | `video_model_client.dart:501` | 已对齐 |
| 严格同集校验 | web `recoverFromVideoTab` 只认 `rows[vid]` | `_v5VideoTabTrack` 取 `_envelope(rows[vid])` | 已对齐 |

## 1. 真缺口：`klink_egdi` 全链路未接

**证据**：
- Android reference `PlaybackDevice.java:104-116`：`Identity` 携带 `egdi`（注册响应 `klink_egdi`，可为空，可能包在 `data` 层下，见 `responseEgdi`）；`AppSource.java:978,999` 把 `identity.egdi` 传给 `MobilePlayerV5.request(...)` / `requestVideoTab(...)`。
- Android reference `MobilePlayerV5.kt:26-32` 注释明确：注册下发 `klink_egdi` 时播放 query 必须附带，**空值不写避免污染签名串**；此前只发 21 参数、缺这些分量时上游回 HTTP 200 + 0 字节。
- 主仓库签名器 `v5DeviceQuery({String? egdi})` **支持**该参数（`v5_playback.dart:37,70`），但：
  - `PlaybackDevice`（`playback_device.dart:18`）只有 `deviceId/iid/cdid`，无 `egdi`；
  - `parseDevice()` 只提 `device_id_str/install_id_str`，未提 `klink_egdi`；
  - `video_model_client.dart:665,738` 两个 `v5Builder` 调用点均未传 `egdi`。

**修复要求**：
1. `PlaybackDevice` 增 `String egdi` 字段（默认 `''`，保持现有所有 `PlaybackDevice(...)` 构造点与常量向量兼容——用可选位置参数或带默认值的命名参数，避免破坏 100+ 现有构造）。
2. `parseDevice` 从响应顶层或 `data.klink_egdi` 提取字符串，trim 后存入 `egdi`；空值给 `''`；不得因缺字段而失败（字段可选）。
3. `video_model_client.dart` 的 `_v5PlayerTrack` / `_v5VideoTabTrack` 把 `identity.egdi` 传给 `v5Builder.player/videoTab` 的 `egdi` 参数（签名器内部已有"空值不写"逻辑，无需重复判断）。
4. 既有注册向量 fixture 不含该字段 → 老测试必须保持通过（egdi 为空时签名串字节级不变）；新增用例证明"注册响应带 klink_egdi → 签名 query 含 klink_egdi 且值正确 → 空值不写"。

## 2. 真值红线

- `egdi` 只来自注册响应真实字段，不编造、不写死；空就是空，不填占位串。
- 不得改变现有签名字节序、字段顺序、branch 抖动逻辑——egdi 为空时输出必须与改前逐字节一致。
- 不引入新依赖、不改 pubspec、不碰 UI。

## 3. 文件边界（严格不重叠）

- **Agent A（设备身份）**：`packages/api/lib/src/playback_device.dart`、`packages/api/test/playback_device_test.dart`、`packages/api/test/fixtures/`（可新增独立 fixture，不改既有 `register_vector.json`）。
- **Agent B（播放签名调用）**：`packages/api/lib/src/video_model_client.dart`、`packages/api/test/video_model_client_test.dart`。
- 两者只通过 `PlaybackDevice.egdi` 接口对接，互不改对方文件。主 agent 统一接入、验证、提交。

## 4. 验证口径

- `cd packages/api && flutter analyze --no-pub`：0 issue。
- `flutter test --no-pub -j 1 test`（api 包全量）：全绿，含新增 egdi 用例。
- 回归 app / tv / core 全量测试不退化。
- 版本号一致性（根/app pubspec + app_release.dart + release_meta）。
- 真机真实取源（200+0 字节是否消失）属未验证缺口，如实披露，不宣称已真网验证。
