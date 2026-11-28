import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:hongguo_api/hongguo_api.dart';
import 'package:hongguo_tv/hongguo_tv.dart';

import '../../platform/runtime.dart';
import '../../ranking/ranking_controller.dart';
import '../../widgets/drama_cover.dart';
import 'tv_detail_page.dart';

/// 榜单在 TV 上的本体：赛道行（确认键切换）+ 榜块行（焦点即筛选）+ 位次网格。
///
/// 状态层完全复用 [RankingController]，这里只负责把它的赛道/榜块/条目翻译成
/// 遥控族的三行焦点模型；触控族的 hover 预览、行内二级链接、加载更多按钮都
/// 不属于这一族。
class TvRankingPage extends StatefulWidget {
  const TvRankingPage({
    super.key,
    required this.runtime,
    required this.routeId,
    required this.active,
  });
  final AppRuntime runtime;
  final String routeId;
  final ValueNotifier<String> active;

  @override
  State<TvRankingPage> createState() => _TvRankingPageState();
}

class _TvRankingPageState extends State<TvRankingPage> {
  late final RankingController ranking = RankingController(
    catalog: widget.runtime.catalog,
  );

  final _trackNodes = <String, FocusNode>{};

  bool get isActive => widget.active.value == widget.routeId;

  /// 1–3 才配金银铜；再往后一枚徽章只是装饰。
  static const _medal = <int, Color>{
    1: Color(0xffc8a45c),
    2: Color(0xffa8adb8),
    3: Color(0xffb5764a),
  };

  FocusNode _trackNode(String id) => _trackNodes.putIfAbsent(
    id,
    () => FocusNode(debugLabel: 'tv-rank-track-$id'),
  );

  @override
  void initState() {
    super.initState();
    ranking.addListener(_onRankingChanged);
    widget.active.addListener(_onActiveChanged);
    WidgetsBinding.instance.addPostFrameCallback((_) => _openIfActive());
  }

  void _onRankingChanged() {
    if (mounted) setState(() {});
  }

  void _onActiveChanged() {
    if (!mounted) return;
    setState(() {});
    _openIfActive();
  }

  void _openIfActive() {
    if (mounted && isActive) unawaited(ranking.open());
  }

  /// 靠近尾部时没有下一页可预取：一条榜记录只装接口当次给的一页，也没有
  /// 「加载更多」。这里只保证尚未问过的块在走到尾部时补问一次，非激活态
  /// 不预取。
  void _prefetch() {
    _openIfActive();
  }

  @override
  void dispose() {
    ranking.removeListener(_onRankingChanged);
    widget.active.removeListener(_onActiveChanged);
    for (final node in _trackNodes.values) {
      node.dispose();
    }
    ranking.dispose();
    super.dispose();
  }

  String get _selectedBoard {
    final boards = ranking.boards;
    if (boards.isEmpty) return '';
    final current = ranking.board;
    if (current != null && boards.any((b) => b.id == current)) return current;
    for (final board in boards) {
      if (board.selected) return board.id;
    }
    return boards.first.id;
  }

  Widget _trackRow() {
    final tracks = ranking.tracks;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 8, 20, 0),
          child: Text(
            '赛道 · 方向键只移动焦点，按确认键切换赛道',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
        ),
        if (tracks.isEmpty)
          TvFocusable(
            label: '赛道加载中，按确认键重试',
            onActivate: () => unawaited(ranking.retry()),
            child: const Padding(
              padding: EdgeInsets.fromLTRB(20, 10, 20, 10),
              child: Text('赛道加载中…', style: TextStyle(fontSize: 20)),
            ),
          )
        else
          ScrollConfiguration(
            behavior: ScrollConfiguration.of(context)
                .copyWith(scrollbars: false),
            child: SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var i = 0; i < tracks.length; i++)
                    Padding(
                      padding: const EdgeInsets.only(right: 10),
                      // 赛道要换页并重置榜块，所以方向键只搬焦点，确认键才切换。
                      child: Focus(
                        canRequestFocus: false,
                        onKeyEvent: (_, event) {
                          if (event is KeyUpEvent) {
                            return KeyEventResult.ignored;
                          }
                          final delta =
                              event.logicalKey == LogicalKeyboardKey.arrowLeft
                              ? -1
                              : event.logicalKey ==
                                    LogicalKeyboardKey.arrowRight
                              ? 1
                              : 0;
                          if (delta == 0) return KeyEventResult.ignored;
                          final next = i + delta;
                          if (next < 0) {
                            final pane = TvPaneBoundary.maybeOf(context);
                            if (pane != null) {
                              pane.exitLeft();
                              return KeyEventResult.handled;
                            }
                            return KeyEventResult.ignored;
                          }
                          if (next >= tracks.length) {
                            // 右边界交给外层 TvNavigation 的几何遍历去榜块行。
                            return KeyEventResult.ignored;
                          }
                          _trackNode(tracks[next].id).requestFocus();
                          return KeyEventResult.handled;
                        },
                        child: TvFocusable(
                          label: '${tracks[i].label} 赛道，按确认键切换赛道',
                          focusNode: _trackNode(tracks[i].id),
                          selected: ranking.track == tracks[i].id,
                          onActivate: () => ranking.selectTrack(tracks[i].id),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 14,
                              vertical: 6,
                            ),
                            child: Text(
                              tracks[i].label,
                              style: const TextStyle(fontSize: 20),
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
            ),
          ),
      ],
    );
  }

  Widget _boardRow() {
    final boards = ranking.boards;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Padding(
          padding: EdgeInsets.fromLTRB(20, 0, 20, 0),
          child: Text(
            '榜单 · 焦点即筛选（只换内容，不换赛道）',
            style: TextStyle(fontSize: 20, fontWeight: FontWeight.w600),
          ),
        ),
        if (boards.isEmpty)
          TvFocusable(
            label: '这一赛道这次没有返回子榜，按确认键重试',
            onActivate: () => unawaited(ranking.retry()),
            child: const Padding(
              padding: EdgeInsets.fromLTRB(20, 10, 20, 10),
              child: Text(
                '这一赛道这次没有返回子榜 · 按确认键重试',
                style: TextStyle(fontSize: 20),
              ),
            ),
          )
        else
          TvChoiceRail(
            key: ValueKey('tv-rank-boards-${ranking.track}'),
            choices: [
              for (final board in boards) TvChoice(board.id, board.label),
            ],
            selected: _selectedBoard,
            onSelected: ranking.selectBoard,
          ),
      ],
    );
  }

  Widget _heading() {
    final track = ranking.selectedTrack?.label ?? '';
    String board = '';
    for (final value in ranking.boards) {
      if (value.id == ranking.board) board = value.label;
    }
    // 上游 show_name 自带后缀（推荐榜/热搜榜/热播榜…），再拼一次会写成
    // 「真人剧 · 热搜榜榜」。只有榜名没带后缀、或只有赛道名时才补「榜」。
    final boardText = board.isEmpty
        ? ''
        : board.endsWith('榜')
            ? board
            : '$board榜';
    final name = [
      if (track.isNotEmpty) track,
      if (boardText.isNotEmpty) boardText,
    ].join(' · ');
    final heading = name.isEmpty
        ? '榜单'
        : board.isEmpty
            ? '$name榜'
            : name;
    return Padding(
      padding: const EdgeInsets.fromLTRB(20, 4, 20, 8),
      child: Text(
        heading,
        key: const ValueKey('tv-rank-heading'),
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: const TextStyle(fontSize: 22, fontWeight: FontWeight.w700),
      ),
    );
  }

  Widget _center(Widget child) => LayoutBuilder(
    builder: (context, constraints) => SingleChildScrollView(
      key: const ValueKey('tv-rank-status'),
      child: ConstrainedBox(
        constraints: BoxConstraints(minHeight: constraints.maxHeight),
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 720),
              child: child,
            ),
          ),
        ),
      ),
    ),
  );

  Widget _skeleton() => TvFocusable(
    label: '榜单加载中，按确认键重试',
    onActivate: () => unawaited(ranking.retry()),
    child: Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        const Text('榜单加载中…', style: TextStyle(fontSize: 22)),
        const SizedBox(height: 16),
        for (var i = 0; i < 5; i++)
          Padding(
            padding: const EdgeInsets.only(bottom: 10),
            child: Container(
              height: 56,
              decoration: BoxDecoration(
                color: Theme.of(context).colorScheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(10),
              ),
            ),
          ),
      ],
    ),
  );

  Widget _message(String text, {bool retry = true}) => TvFocusable(
    label: retry ? '$text，按确认键重试' : text,
    onActivate: retry ? () => unawaited(ranking.retry()) : null,
    child: Padding(
      padding: const EdgeInsets.symmetric(vertical: 16),
      child: Text(
        text,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 22),
      ),
    ),
  );

  Widget _errorState() {
    final failure = ranking.error;
    final reason = failure is CatalogError ? failure.message : '榜单暂时读不出来，请重试';
    return TvFocusable(
      label: '加载失败：$reason，按确认键重试',
      onActivate: () => unawaited(ranking.retry()),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 16),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Icon(Icons.cloud_off_outlined, size: 36),
            const SizedBox(width: 16),
            Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text('加载失败', style: TextStyle(fontSize: 24)),
                const SizedBox(height: 4),
                Text(reason, style: const TextStyle(fontSize: 20)),
                const Text('按确认键重试', style: TextStyle(fontSize: 20)),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _entryCell(BuildContext context, int index) {
    final entry = ranking.entries[index];
    final drama = entry.drama;
    final scheme = Theme.of(context).colorScheme;
    final medal = _medal[entry.position];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Expanded(child: DramaCover(drama: drama)),
        const SizedBox(height: 6),
        Row(
          children: [
            Container(
              key: ValueKey('tv-rank-position-${entry.position}'),
              width: 44,
              height: 44,
              alignment: Alignment.center,
              decoration: BoxDecoration(
                color: medal ?? scheme.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(medal == null ? 8 : 22),
              ),
              child: Text(
                '${entry.position}',
                style: TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.w700,
                  color: medal == null ? scheme.onSurfaceVariant : Colors.white,
                ),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                drama.title.isEmpty ? '未命名短剧' : drama.title,
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                style: const TextStyle(
                  fontSize: 20,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ),
          ],
        ),
        // 只显示一个热度字段名（rec_text_item）；play_cnt 从不出现。
        if (entry.heat != null)
          Padding(
            padding: const EdgeInsets.only(top: 4),
            child: Text(
              entry.heat!,
              key: ValueKey('tv-rank-heat-${entry.position}'),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(fontSize: 20, color: scheme.primary),
            ),
          ),
        // rec_arrow_type 实测四次全 0，语义未证实：只留虚线占位，不造箭头。
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: Tooltip(
            message: '趋势：上游有这一位（rec_arrow_type），四次取样全为 0，语义未证实',
            child: Row(
              key: const ValueKey('tv-rank-trend-unknown'),
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 3; i++)
                  Padding(
                    padding: const EdgeInsets.only(right: 3),
                    child: Container(
                      width: 6,
                      height: 2,
                      color: scheme.onSurfaceVariant,
                    ),
                  ),
                const SizedBox(width: 4),
                Text(
                  '趋势',
                  style: TextStyle(
                    fontSize: 20,
                    color: scheme.onSurfaceVariant,
                  ),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Future<void> _openDetail(Drama drama) async {
    final focus = FocusManager.instance.primaryFocus;
    await Navigator.of(context, rootNavigator: true).push(
      MaterialPageRoute<void>(
        settings: RouteSettings(name: '/tv/detail/${drama.id}'),
        builder: (_) => TvDetailPage(runtime: widget.runtime, initial: drama),
      ),
    );
    if (!mounted) return;
    await WidgetsBinding.instance.endOfFrame;
    if (mounted && focus?.context?.mounted == true) {
      focus?.requestFocus();
    }
  }

  void _activate(int index) {
    final entries = ranking.entries;
    if (index < 0 || index >= entries.length) return;
    final drama = entries[index].drama;
    if (drama.id.isEmpty) {
      // 演员榜等赛道可能给出无法按剧集读出的条目：明说，不要崩。
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        const SnackBar(
          content: Text(
            '这条榜单记录没有对应的剧集，暂时无法打开详情',
            style: TextStyle(fontSize: 20),
          ),
        ),
      );
      return;
    }
    unawaited(_openDetail(drama));
  }

  Widget _body() {
    final entries = ranking.entries;
    if (ranking.loading && entries.isEmpty) return _center(_skeleton());
    if (!ranking.supported) {
      return _center(_message('这个运行时没有接榜单接口', retry: false));
    }
    if (ranking.error != null && entries.isEmpty) {
      return _center(_errorState());
    }
    if (entries.isEmpty) {
      if (ranking.unrecognizedCards > 0) {
        return _center(
          _message(
            '这一榜排的是人，不是剧（${ranking.unrecognizedCards} 条无法按剧集读出来），本版本未接',
            retry: false,
          ),
        );
      }
      return _center(_message('这一榜这次没有内容'));
    }
    return Stack(
      fit: StackFit.expand,
      children: [
        FocusTraversalGroup(
          child: TvGrid(
            maxExtent: 190,
            aspectRatio: .68,
            ids: [
              for (final entry in entries)
                entry.drama.id.isEmpty
                    ? 'rank-${entry.position}'
                    : entry.drama.id,
            ],
            label: (i) {
              final entry = entries[i];
              return '第 ${entry.position} 名 ${entry.drama.title}'
                  '${entry.heat == null ? '' : '，${entry.heat}'}';
            },
            activate: _activate,
            onNearEnd: _prefetch,
            // 一条榜记录只有当前这一页；没有下一页，也没有加载更多按钮。
            hasMore: false,
            navigationEnabled: isActive,
            itemBuilder: _entryCell,
          ),
        ),
        if (ranking.error != null)
          Positioned(
            key: const ValueKey('tv-rank-status'),
            left: 20,
            right: 20,
            bottom: 8,
            child: Align(
              alignment: Alignment.bottomLeft,
              child: TvFocusable(
                label: '榜单加载失败，按确认键重试',
                onActivate: () => unawaited(ranking.retry()),
                child: Material(
                  color: Theme.of(context).colorScheme.surfaceContainerHigh,
                  borderRadius: BorderRadius.circular(10),
                  child: const Padding(
                    padding: EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                    child: Text(
                      '加载失败 · 按确认键重试',
                      style: TextStyle(fontSize: 20),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) => TickerMode(
    enabled: isActive,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        _trackRow(),
        const SizedBox(height: 4),
        _boardRow(),
        _heading(),
        Expanded(child: _body()),
      ],
    ),
  );
}
