# 播放页 PageView 上下切集改造契约

基线：`origin/main` @ `f97c389`（0.3.45），参考 `packages/app/lib/features/immersive_feed_page.dart` 的竖版 `PageView` 范式。

## 1. 目标与边界

- 播放页剧集切换从「`EpisodeSwipeArea` 直接回调 `_step`」改为「PageView 页面切换 + 自定义阈值手势驱动」。
- 沿用现有手感阈值：位移 `80px` 或速度 `800px/s`（`episode_swipe.dart` 常量），不采用 Flutter 默认半页吸附。
- 同一时刻只允许一个 `Player` / native Video surface；PageView 不得为每个剧集创建独立播放器。
- 仅改造 mobile/compact 播放路径；TV、系统 PiP 分支保持原样。

## 2. 结构契约

```
CompactControls(
  video: EpisodeSwipeArea(          // 保留阈值手势识别，onStep 改为驱动 PageController
    blocked: _swipeBlocked,
    onStep: _stepByPage,            // 新增：offset -> animateToPage
    child: Stack([
      _videoSurface(),              // 固定单实例 Video（不随页销毁）
      PageView.builder(             // 每集一个透明页面，承载当前集覆盖层/信息
        controller: _pageController,
        scrollDirection: Axis.vertical,
        physics: const NeverScrollableScrollPhysics(), // 手势由 EpisodeSwipeArea 独占
        itemCount: detail.episodes.length,
        onPageChanged: _onEpisodePageChanged,
        itemBuilder: (_, i) => _episodePageOverlay(i),
      ),
    ]),
  ),
)
```

- `PageController(viewportFraction: 1)` 在 `_PlayerPageState` 中持有，`dispose` 时释放。
- `_episodePageOverlay(i)` 只渲染第 i 集的 preparing / error / 提示层；`Video` 始终在 Stack 底层。
- 新增组件若拆文件，放在 `packages/app/lib/playback/`，命名为 `episode_page_controller.dart`；不得改动 `episode_swipe.dart` 的既有阈值。

## 3. 行为契约

| 场景 | 契约 |
| --- | --- |
| 上滑/下滑达到阈值 | `EpisodeSwipeArea.onStep(+1/-1)` → `_stepByPage` → `_pageController.animateToPage(target, duration: 220ms, curve: easeOutCubic)` |
| 动画期间再次滑动 | `_pageAnimating == true` 时忽略新 step（不排队），动画结束复位 |
| 首/末集越界 | 不调用 animateToPage，复用 `_fleetingNotice('已经是第一集'/'已经是最后一集')` |
| 页面落定 | `onPageChanged(index)` → `_selectEpisode(index)` 现有逻辑（`autoNextRecovery.cancel()`、`_play(index)`、隐藏控件/面板） |
| 播放状态 | 一次翻页只触发一次 `_play`；`generation` 票据继续负责异步竞态；`preparing/错误` 遮罩按新 position 显示 |
| blocked（PiP/投屏/后台/preparing 闸门） | `EpisodeSwipeArea.blocked` 保持现有判定；blocked 时 PageView 不翻页 |
| 点击选集 / 上一下按钮 / PageUp/Down / 连续播放 | 统一走 `_selectEpisode`，必须同步 `_pageController.jumpToPage(index)`（无动画），保证 PageView 与 position 一致 |
| 数据变化 | `didUpdateWidget` 中 clamp `position` 到新 `detail.episodes.length`，并 `jumpToPage` 校正；vid 变化按 vid→index 映射而非裸 int |
| 全屏/旋转/theater | PageController 留在 State 中，布局重建后保持当前页，不回退第 0 集 |
| PiP 分支 | 不构建 PageView，走原简化页 |

## 4. 预取与资源

- `PrefetchWindow` 扩展为双向窗口（当前实现仅向后），至少覆盖 `position-1`。
- 切集时旧源 `player.stop()` 仍在 `_play` 内；PageView 动画不改变资源释放顺序。
- Video surface 不随 PageView 页回收；`AutomaticKeepAlive` 不需要。

## 5. 测试契约

- `packages/app/test/episode_swipe_test.dart`：新增 PageView 驱动用例（阈值内的 animateToPage、越界提示、动画中忽略、blocked 不翻）。
- `packages/app/test/`：新增 `player_pageview_test.dart`，用替身 runtime 挂载 `PlayerPage`，断言竖版 PageView、viewportFraction=1、每集 overlay、onPageChanged 后 position/_play 同步。
- `packages/app/integration_test/mobile_episode_swipe_test.dart`：保留现有阈值用例，补充 PageView 落定后播放源切换断言。
- 验证命令：`fvm flutter test packages/app/test/episode_swipe_test.dart packages/app/test/player_pageview_test.dart` 与 `fvm flutter analyze`。

## 6. 不重叠分工

- 实现 agent：`packages/app/lib/features/player_page.dart` + `packages/app/lib/playback/`（新增控制器文件时）。
- 测试 agent：`packages/app/test/` + `packages/app/integration_test/`。
- 契约/验证：本文件由主 agent 维护；两个 agent 不得修改对方目录。
