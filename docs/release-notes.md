# Hongguo $VERSION 发布日志

## 修改了什么
- **详情接口迁移**：上游已废弃 `multi_video_detail/preload/v1`（恒返回 HTTP 200 + 0 字节 body），详情获取全部迁移到 `POST /novel/player/multi_video_detail/v1`（请求体不变）。
- **同步 reference 到最新节点**：hongguo-web@4664a39、hongguo-android@cf3fe7c、hongguo-drama@fd87858。
- **播放取源链路对齐 reference**：路由优先级改为单播优先（SINGLE_TAB → SINGLE_V5 → MOBILE_V5 → LEGACY_MULTI → TAB_V5）；a 域名取源（`api5-normal-sinfonlinea.fqnovel.com/novel/player/video_model/v1/`）；请求体补齐 28 字段设备画像（cdid、klink_egdi 等）并 gzip 压缩（去 content_type、video_platform:3、device_level:1）；版本号 74332/7.4.3.32；`x-ss-req-ticket` 头；`caller_scene:'player'` 与混合 map 键。

## 修复了什么
- 修复影视详情获取异常：旧 preload 接口已死导致详情恒为空。新接口 `data` 为空时 3 次 @400ms 重试后抛 `IncompleteCatalogResponse`，不再 fabricate 空剧集。
- 移除已死的网页端剧集兜底（上游 `vid_list` 已改为不透明 token，旧解析只会造出假剧集）；同系列守卫保持 fail-closed。
- 修复取源播放失败：声明加密但缺 `spade_a` 的场景不再误判；新增 `BVC2_ONLY` 不可播放错误码（纯 BVC2 编码内容明确报"暂不支持"）。
- 新增 `fallback_api` 二次跳转：a 域取源失败时按 reference 逻辑落到 fallback 域。

## 增加了什么
- 新增测试：详情请求迁移回归（`catalog_detail_requests_test.dart`）、单播路由优先级（`single_route_test.dart` 重写）、video_model_client 协议字段与 gzip（+5 用例）。api 包 383/383 通过，`dart analyze --fatal-infos` 无告警。
- 协议对齐依据记录于 `docs/contracts/reference-playback-codec-sync.md`。

## 已知事项
- `packages/core/player_sign.dart` 中 x-argus 消息体仍内嵌旧版本常量（7.3.5.32/25053RT47C/16/update_64），与 query 侧的 74332 不一致；本轮未改动 core，后续单独对齐验证。
