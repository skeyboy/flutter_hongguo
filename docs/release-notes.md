# Hongguo $VERSION 发布日志

## 修改了什么
- 对齐 reference（hongguo-android / hongguo-web）的播放设备身份协议：匿名注册响应里的 `klink_egdi` 现在会从身份对象一路带到 v5 播放请求。
- 播放 query 的构造逻辑不变——只在设备上确实下发了 `klink_egdi` 时附加该字段，空值保持原样。

## 修复了什么
- 修复播放请求始终缺少 `klink_egdi` 导致的取源失败（reference 明确：缺该字段时上游会返回 HTTP 200 + 空 body，观众看到"暂时取不到播放信息"）。此前签名器已支持该参数，但注册身份不解析、调用点不传递，字段永远为空。
- 兼容响应把 `klink_egdi` 包在 `data` 层的情况（`responseEgdi` 语义）；缺失或非字符串一律视为空标签，不影响注册成功。

## 增加了什么
- 新增回归测试：注册响应顶层 / `data` 包裹的 `klink_egdi` 正确提取与 trim；非字符串降级为空；player/v1 与 video_tab 两条 v5 请求都把 egdi 签进 query，空值与改前逐字节一致（防止签名串被污染）。
- 协议对齐依据与已核对项记录：`docs/contracts/reference-playback-codec-sync.md`（含 field21=312、29 字段 device query、branch 抖动、CENC/BVC2 等已对齐项清单）。
