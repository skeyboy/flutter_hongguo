import 'package:flutter/widgets.dart';

/// 允许的最大裁切比例（左右或上下合计）。超过这个值就宁可留黑边，
/// 也不截掉画面内容。2% 在这个量级下肉眼不可见；9:19.5 的手机屏
/// 相对 9:16 短剧要裁掉约 18% 的宽度，属于必须避免的截取。
const double kMaxVideoCropFraction = 0.02;

/// 按「真实视频宽高比」与「屏幕宽高 / 横竖方向」自适应取景。
///
/// - 两者比例接近（裁切 ≤ 2%）时用 [BoxFit.cover] 铺满；
/// - 差别较大时用 [BoxFit.contain]，整帧可见、不裁内容，代价是留边；
/// - 首帧还没拿到视频尺寸（[videoWidth]/[videoHeight] 为 null 或 0）时
///   一律 contain，宁可暂时留边也不要先按猜的比例裁掉内容。
///
/// 横屏 / 桌面、横版视频、竖版视频都走同一套比例计算，方向由
/// [MediaQuery] 的屏幕宽高自然表达，不再写死「竖屏一律 cover」。
BoxFit adaptiveVideoFit(
  BuildContext context, {
  int? videoWidth,
  int? videoHeight,
}) {
  final size = MediaQuery.sizeOf(context);
  if (size.width <= 0 || size.height <= 0) return BoxFit.contain;
  final width = videoWidth, height = videoHeight;
  if (width == null || height == null || width <= 0 || height <= 0) {
    return BoxFit.contain;
  }
  final viewportAspect = size.width / size.height;
  final videoAspect = width / height;
  final cropFraction = viewportAspect < videoAspect
      ? 1 - viewportAspect / videoAspect // 屏幕更窄：cover 会裁左右
      : 1 - videoAspect / viewportAspect; // 屏幕更宽：cover 会裁上下
  return cropFraction <= kMaxVideoCropFraction
      ? BoxFit.cover
      : BoxFit.contain;
}
