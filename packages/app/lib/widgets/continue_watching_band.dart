import 'package:flutter/material.dart';

import '../personal/personal_library.dart';
import '../platform/runtime_contract.dart';
import 'drama_cover.dart';
import 'horizontal_wheel.dart';

/// 发现页首屏的「继续观看」横带。
///
/// 剧名、集数、进度一律取自 [WatchRecord]，不自行拼造真值。数据源是
/// [PersonalLibrary.history]（已按更新时间倒序），过滤掉已看完的记录后取前
/// [maxItems] 条。续播动作交给调用方接 `my_page.dart` 的 `_continue` 路径，
/// 本组件只负责展示并把命中的记录原样交回。
class ContinueWatchingBand extends StatelessWidget {
  const ContinueWatchingBand({
    super.key,
    required this.runtime,
    required this.library,
    required this.onContinue,
    this.maxItems = 8,
  });

  /// 由调用方传入，供接入层复用同一运行时；横带本身不发起任何播放准备。
  final AppRuntime runtime;
  final PersonalLibrary library;
  final void Function(WatchRecord) onContinue;
  final int maxItems;

  @override
  Widget build(BuildContext context) {
    final records = <WatchRecord>[
      for (final record in library.history)
        if (!record.completed) record,
    ].take(maxItems).toList();
    // 空态不占位、不渲染标题：发现页首屏在无续播记录时保持原样。
    if (records.isEmpty) return const SizedBox.shrink();

    return Column(
      key: const ValueKey('continue-watching-band'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Text(
            '继续观看',
            key: const ValueKey('continue-watching-title'),
            style: Theme.of(context).textTheme.titleMedium,
          ),
        ),
        const SizedBox(height: 8),
        _BandWheel(
          cards: [
            for (var i = 0; i < records.length; i++)
              _card(context, records[i], i),
          ],
        ),
      ],
    );
  }

  Widget _card(BuildContext context, WatchRecord record, int index) => SizedBox(
    width: 112,
    child: InkWell(
      key: ValueKey('continue-watching-card-$index'),
      onTap: () => onContinue(record),
      borderRadius: BorderRadius.circular(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: double.infinity,
            height: 156,
            child: DramaCover(drama: record.drama),
          ),
          const SizedBox(height: 6),
          Text(
            record.drama.title,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodyMedium,
          ),
          const SizedBox(height: 2),
          Text(
            _progressLine(record),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: Theme.of(context).textTheme.bodySmall,
          ),
        ],
      ),
    ),
  );

  /// 与 `my_page.dart:333-336` 同一口径；`completed` 分支为复用口径保留，
  /// 本横带按契约只展示未完成记录，正常不会出现「已看完，可重看」。
  String _progressLine(WatchRecord record) =>
      '第 ${record.episode} 集 · '
      '${record.completed ? "已看完，可重看" : "观看至 ${record.positionMs ~/ 60000}:${((record.positionMs ~/ 1000) % 60).toString().padLeft(2, '0')}"}'
      '${record.local ? " · 本地" : ""}';
}

/// 横滑容器单独持有 controller，保证 StatelessWidget 的对外形态不变且
/// controller 能随子树卸载正常释放。
class _BandWheel extends StatefulWidget {
  const _BandWheel({required this.cards});

  final List<Widget> cards;

  @override
  State<_BandWheel> createState() => _BandWheelState();
}

class _BandWheelState extends State<_BandWheel> {
  final ScrollController _controller = ScrollController();

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => HorizontalWheel(
    controller: _controller,
    child: SingleChildScrollView(
      controller: _controller,
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.symmetric(horizontal: 12),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          for (final card in widget.cards)
            Padding(padding: const EdgeInsets.only(right: 10), child: card),
        ],
      ),
    ),
  );
}
