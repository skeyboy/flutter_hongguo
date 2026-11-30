# Changelog — 搜索落地页设计包

格式遵循 SemVer，版本号与 `VERSION` 同步。日期使用 `YYYY-MM-DD`。

## [1.0.0] — 2026-11-30

### Added
- 三端搜索落地页调研报告 `research-report.md`：定义 S0/S1/S2 三态链路、14 条来源、三端对比矩阵、10 个设计模式、对红果短剧的适配建议与风险清单。
- 三端离线原型：PC（1280×800）、Mobile（390×844）、TV（1920×1080），含入口/聚焦/结果/空结果（TV 含语音态）。
- 共享样式 `prototypes/search-prototype.css` 与模拟数据 `prototypes/search-prototype-data.js`。
- 设计包版本管理：本文件、`VERSION`、`README.md` 版本基线章节。

### Notes
- 基线 `848fdf8` / 应用版本 `0.3.40+52`；本版本不动业务代码、不 bump 应用版本。
- TV 语音态、对话式搜索标记为 P2 方向，仅原型演示，未排期实现。
