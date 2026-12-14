import 'package:flutter/widgets.dart';

/// 沉浸式播放的取景策略。
///
/// 短剧是 9:16 竖屏内容，手机屏幕却更细长（约 9:20）。等比「适应」
/// （[BoxFit.contain]）会把整帧缩到屏幕中间，上下各留一大块纯黑——这正是
/// 推荐页与播放页上下黑屏的来源。竖屏下改用 [BoxFit.cover]：以填满为目标，
/// 只裁掉左右各一小条，字幕居中不受影响，观感与抖音/红果一致。
///
/// 横屏窗口/桌面不能这么做：竖剧在横向视口里用 cover 会被裁掉大半个画面，
/// 因此仍保持 [BoxFit.contain]。
BoxFit immersiveVideoFit(BuildContext context) =>
    MediaQuery.orientationOf(context) == Orientation.portrait
    ? BoxFit.cover
    : BoxFit.contain;
