import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart' show ScrollDirection;
import 'package:hongguo_api/hongguo_api.dart';

import '../features/detail_page.dart';
import '../navigation/app_navigation.dart';
import '../platform/background/host_policy.dart';
import '../platform/runtime.dart';
import 'board_tabs.dart';
import 'rank_card.dart';
import 'ranking_controller.dart';

/// 榜单 as its own destination.
///
/// Two rows -- 赛道 then 榜 -- and a vertical ranked list under them, because the
/// request behind this page (`cell/change/v`) takes neither 类型 nor 题材: it is a
/// different question from the one the discover page asks, which is why it lives
/// beside those pages rather than inside one of their chip rows. The page is
/// layered over the catalog the same way 我的 is, so leaving it restores the list
/// and the scroll position the viewer was reading.
class RankingPage extends StatefulWidget {
  final AppRuntime runtime;

  /// Held by the shell in production so the destination keeps its own rows across
  /// a round trip to 发现 and back; a page built on its own creates one.
  final RankingController? controller;
  const RankingPage({super.key, required this.runtime, this.controller});

  @override
  State<RankingPage> createState() => _RankingPageState();
}

class _RankingPageState extends State<RankingPage> {
  RankingController? _own;
  late RankingController controller;

  /// web sticky 模式的本页解法：筛选行常驻在滚动区外，由列表的滚动方向决定
  /// 自己收起还是展开——下滑把屏幕让位给榜单内容，上滑瞬时回到手指边。
  bool filtersVisible = true;

  @override
  void initState() {
    super.initState();
    controller =
        widget.controller ??
        (_own = RankingController(catalog: widget.runtime.catalog));
    controller.addListener(_onChange);
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(controller.open());
    });
  }

  void _onChange() {
    if (mounted) setState(() {});
  }

  @override
  void didUpdateWidget(RankingPage oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller == widget.controller) return;
    controller.removeListener(_onChange);
    controller =
        widget.controller ??
        (_own = RankingController(catalog: widget.runtime.catalog));
    controller.addListener(_onChange);
  }

  @override
  void dispose() {
    controller.removeListener(_onChange);
    _own?.dispose();
    super.dispose();
  }

  /// The desktop row stops at eight chips and puts the rest in 更多 ▾: a pointer
  /// does not drag a list sideways to page it, and this app already refuses that
  /// gesture for pages. A finger gets the scrollable row.
  int? get _overflowAfter => desktopHost ? 8 : null;

  @override
  Widget build(BuildContext context) {
    final tracks = [
      for (final value in controller.tracks) (id: value.id, label: value.label),
    ];
    final boards = [
      for (final value in controller.boards) (id: value.id, label: value.label),
    ];
    return NotificationListener<ScrollNotification>(
      onNotification: _onScrollNotification,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          AnimatedSize(
            duration: MediaQuery.disableAnimationsOf(context)
                ? Duration.zero
                : const Duration(milliseconds: 150),
            curve: Curves.easeOutCubic,
            alignment: Alignment.topCenter,
            child: filtersVisible
                ? Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      if (tracks.isEmpty)
                        const _RowSkeleton()
                      else
                        RankSelectorRow(
                          key: const ValueKey('rank-tracks'),
                          label: '赛道',
                          items: tracks,
                          selectedId: controller.track,
                          onPick: controller.selectTrack,
                          keyPrefix: 'rank-track',
                          scrollable: !desktopHost,
                          overflowAfter: _overflowAfter,
                        ),
                      if (tracks.isNotEmpty && boards.isEmpty)
                        // Upstream can publish a 赛道 whose sub-selector did not
                        // come back -- one of the four samples lost the 演员
                        // track's entirely. The row says so instead of painting
                        // an empty tab strip.
                        const _NoBoardsStrip()
                      else if (tracks.isNotEmpty)
                        RankSelectorRow(
                          key: const ValueKey('rank-boards'),
                          label: '榜单',
                          items: boards,
                          selectedId: controller.board,
                          onPick: controller.selectBoard,
                          keyPrefix: 'rank-board',
                          scrollable: !desktopHost,
                          overflowAfter: _overflowAfter,
                        ),
                    ],
                  )
                : const SizedBox(width: double.infinity),
          ),
          _Heading(controller: controller),
          const Divider(height: 1),
          Expanded(
            child: _List(controller: controller, onOpen: _open),
          ),
        ],
      ),
    );
  }

  /// 只听竖向的用户滚动：筛选行自己的横向滑轨、发现页借来的横滚条也冒
  /// ScrollNotification，轴过滤把它们挡在外面。停在顶部时永远展示——顶部的
  /// 过冲回弹不是一次「上滑」，但列表确实回到了起点。
  bool _onScrollNotification(Notification notification) {
    if (notification is! ScrollNotification) return false;
    if (notification.metrics.axis != Axis.vertical) return false;
    if (notification is UserScrollNotification) {
      final direction = notification.direction;
      if (direction == ScrollDirection.reverse && filtersVisible) {
        setState(() => filtersVisible = false);
      } else if (direction == ScrollDirection.forward && !filtersVisible) {
        setState(() => filtersVisible = true);
      }
    } else if (notification is ScrollUpdateNotification &&
        notification.metrics.pixels <= notification.metrics.minScrollExtent &&
        !filtersVisible) {
      setState(() => filtersVisible = true);
    }
    return false;
  }

  void _open(Drama drama) => pushAppPage<void>(
    context,
    AppScreen.detail,
    (_) => DetailPage(runtime: widget.runtime, initial: drama),
  );
}

/// The page's own line: which 榜 this is, the one time claim upstream
/// allowed, and the 刷新 target.
///
/// 「实时」 is never written -- 推荐榜 answers `rank_version` empty. The refresh
/// button sits here rather than only in the error strip because 下拉刷新, the other
/// way to ask again, is a gesture a hand on a trackpad or a wheel does not
/// naturally make: the panel stays re-askable without scrolling to the list at
/// all. Both routes call the same `retry()`, which re-asks this 榜 and replaces
/// these rows.
class _Heading extends StatelessWidget {
  final RankingController controller;
  const _Heading({required this.controller});

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final track = controller.selectedTrack?.label;
    String? board;
    for (final value in controller.boards) {
      if (value.id == controller.board) board = value.label;
    }
    // 上游 show_name 自带后缀（推荐榜/热搜榜/热播榜…），再拼一次会写成
    // 「漫剧 · 推荐榜榜」。与 TV 榜单页 _heading() 同口径：榜名已带后缀时
    // 原样用；只有赛道名、或榜名不带后缀时才补「榜」。
    final boardText = board == null
        ? ''
        : board.endsWith('榜')
            ? board
            : '$board榜';
    final joined = [
      if (track != null && track.isNotEmpty) track,
      if (boardText.isNotEmpty) boardText,
    ].join(' · ');
    final name = joined.isEmpty
        ? '榜单'
        : boardText.isEmpty
            ? '$joined榜'
            : joined;
    final updated = controller.updatedAt;
    final stamped = updated == null
        ? null
        : TextSpan(
            text: '  更新于 ${_hhmm(updated)}',
            style: TextStyle(fontSize: 12, color: scheme.onSurfaceVariant),
          );
    return Padding(
      key: const ValueKey('rank-heading'),
      padding: const EdgeInsets.fromLTRB(16, 6, 8, 6),
      child: Row(
        children: [
          Expanded(
            child: Text.rich(
              TextSpan(
                children: [
                  TextSpan(
                    text: name,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  ?stamped,
                ],
              ),
            ),
          ),
          IconButton(
            key: const ValueKey('rank-refresh'),
            tooltip: '刷新本榜',
            onPressed: () => unawaited(controller.retry()),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
    );
  }

  static String _hhmm(DateTime value) {
    final local = value.toLocal();
    return '${local.hour.toString().padLeft(2, '0')}:'
        '${local.minute.toString().padLeft(2, '0')}';
  }
}

class _List extends StatelessWidget {
  final RankingController controller;
  final ValueChanged<Drama> onOpen;
  const _List({required this.controller, required this.onOpen});

  @override
  Widget build(BuildContext context) {
    final entries = controller.entries;
    if (controller.loading && entries.isEmpty) return const _Skeleton();
    if (!controller.supported) {
      return _Message(
        key: const ValueKey('rank-unsupported'),
        text: '这个运行时没有接榜单接口',
      );
    }
    if (controller.error != null) {
      // The rows the viewer was reading stay; a failure is a strip over them,
      // not an erasure of the page.
      return Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(12),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    _why(controller.error!),
                    style: TextStyle(
                      color: Theme.of(context).colorScheme.error,
                    ),
                  ),
                ),
                TextButton(
                  key: const ValueKey('rank-retry'),
                  onPressed: () => unawaited(controller.retry()),
                  child: const Text('现在重试'),
                ),
              ],
            ),
          ),
          if (entries.isEmpty)
            const Expanded(child: _Message(text: '这一榜还没有内容，重试可以再看一次'))
          else
            Expanded(child: _pullToRefresh()),
        ],
      );
    }
    if (entries.isEmpty) {
      if (controller.unrecognizedCards > 0) {
        // A 演员榜 answers rows that are not episodes. That is not an empty list,
        // and pretending it is would hide what the board actually is.
        return _Message(
          key: const ValueKey('rank-not-dramas'),
          text: '这一榜排的是人，不是剧（${controller.unrecognizedCards} 条无法按剧集读出来），本版本未接',
        );
      }
      return _Message(
        key: const ValueKey('rank-empty'),
        text: '这一榜这次没有内容',
        action: () => unawaited(controller.retry()),
      );
    }
    return _pullToRefresh();
  }

  /// Pulling the board is the only way to ask it again.
  ///
  /// There is no 加载更多 at the foot of the list any more: a hand has to reach
  /// the bottom to press it, and the answer it bought was a second block stapled
  /// under the first. 下拉刷新 asks the same 榜 for its current rows instead,
  /// which is also what the 我的 and 发现 pages do.
  Widget _pullToRefresh() => RefreshIndicator(
    onRefresh: () => controller.retry(),
    child: _Rows(controller: controller, onOpen: onOpen),
  );

  static String _why(Object failure) =>
      failure is CatalogError ? failure.message : '榜单暂时读不出来，请重试';
}

class _Rows extends StatelessWidget {
  final RankingController controller;
  final ValueChanged<Drama> onOpen;
  const _Rows({required this.controller, required this.onOpen});

  @override
  Widget build(BuildContext context) => CustomScrollView(
    key: const ValueKey('rank-list'),
    controller: controller.scrollOf(controller.currentKey),
    // Without this the short board -- a 榜 with fewer rows than the screen --
    // cannot be pulled at all, and RefreshIndicator only ever fires from a
    // scrollable that will accept the drag.
    physics: const AlwaysScrollableScrollPhysics(),
    slivers: [
      SliverList(
        delegate: SliverChildBuilderDelegate((context, index) {
          final entry = controller.entries[index];
          return RankCard(entry: entry, onTap: () => onOpen(entry.drama));
        }, childCount: controller.entries.length),
      ),
      const SliverToBoxAdapter(child: SizedBox(height: 24)),
    ],
  );
}

class _Skeleton extends StatelessWidget {
  const _Skeleton();
  @override
  Widget build(BuildContext context) => ListView(
    key: const ValueKey('rank-loading'),
    padding: const EdgeInsets.all(12),
    shrinkWrap: true,
    physics: const NeverScrollableScrollPhysics(),
    children: const [
      _SkeletonRow(),
      _SkeletonRow(),
      _SkeletonRow(),
      _SkeletonRow(),
      _SkeletonRow(),
    ],
  );
}

class _SkeletonRow extends StatelessWidget {
  const _SkeletonRow();
  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Row(
      children: [
        Container(
          width: 32,
          height: 32,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(8),
          ),
        ),
        const SizedBox(width: 12),
        Container(
          width: 62,
          height: 82,
          decoration: BoxDecoration(
            color: Theme.of(context).colorScheme.surfaceContainerHighest,
            borderRadius: BorderRadius.circular(12),
          ),
        ),
        const SizedBox(width: 12),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Container(
                height: 14,
                width: 160,
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
              ),
              const SizedBox(height: 8),
              Container(
                height: 12,
                width: 100,
                color: Theme.of(context).colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.7),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

/// The rows themselves are waiting on the first answer, so they hold the height
/// a real row would take: the list under them does not move when the vocabulary
/// arrives.
class _RowSkeleton extends StatelessWidget {
  const _RowSkeleton();
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 52,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Row(
        children: [
          for (final width in [56.0, 72.0, 56.0, 88.0])
            Padding(
              padding: const EdgeInsets.only(right: 8),
              child: Container(
                width: width,
                height: 28,
                decoration: BoxDecoration(
                  color: Theme.of(context).colorScheme.surfaceContainerHighest,
                  borderRadius: BorderRadius.circular(16),
                ),
              ),
            ),
        ],
      ),
    ),
  );
}

class _NoBoardsStrip extends StatelessWidget {
  const _NoBoardsStrip();
  @override
  Widget build(BuildContext context) => SizedBox(
    height: 52,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16),
      child: Align(
        alignment: Alignment.centerLeft,
        child: Text(
          '这一赛道这次没有返回子榜',
          style: TextStyle(
            fontSize: 13,
            color: Theme.of(context).colorScheme.onSurfaceVariant,
          ),
        ),
      ),
    ),
  );
}

class _Message extends StatelessWidget {
  final String text;
  final VoidCallback? action;
  const _Message({super.key, required this.text, this.action});

  @override
  Widget build(BuildContext context) => Center(
    child: Column(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Text(text, textAlign: TextAlign.center),
        if (action != null)
          TextButton(
            key: const ValueKey('rank-message-retry'),
            onPressed: action,
            child: const Text('现在重试'),
          ),
      ],
    ),
  );
}
