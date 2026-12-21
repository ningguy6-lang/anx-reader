import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/dashboard_tiles_provider.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:anx_reader/widgets/statistic/reading_breakdown.dart';
import 'package:anx_reader/widgets/statistic/reading_ranking.dart';
import 'package:anx_reader/widgets/statistic/reading_summary.dart';
import 'package:anx_reader/widgets/statistic/statistic_card.dart';
import 'package:anx_reader/widgets/statistic/statistic_chart.dart';
import 'package:anx_reader/widgets/statistic/statistics_dashboard.dart';
import 'package:anx_reader/widgets/statistic/statistics_dashboard_title.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class StatisticPage extends ConsumerStatefulWidget {
  const StatisticPage({super.key, this.controller});
  final ScrollController? controller;
  @override
  ConsumerState<StatisticPage> createState() => _StatisticPageState();
}

class _StatisticPageState extends ConsumerState<StatisticPage> {
  bool _showCards = false;
  final _localController = ScrollController();
  ScrollController get _scroll => widget.controller ?? _localController;

  @override
  void dispose() {
    _localController.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final state = ref.watch(readingOverviewProvider);
    ref.listen(readingOverviewProvider, (before, after) {
      final old = before?.asData?.value;
      final view = after.asData?.value;
      if (old != null &&
          view != null &&
          (old.chart.mode != view.chart.mode ||
              old.frameStart != view.frameStart) &&
          _scroll.hasClients) {
        _scroll.jumpTo(0);
      }
    });
    final editing = _showCards && ref.watch(dashboardTilesProvider).isEditing;
    final l = L10n.of(context);
    return Scaffold(
      body: SafeArea(
        bottom: false,
        child: state.when(
          skipLoadingOnRefresh: false,
          loading: () => const Center(child: CircularProgressIndicator()),
          error: (_, _) => Center(
            child: TextButton.icon(
              icon: const Icon(Icons.refresh),
              label: Text(
                l.stats('加载统计失败，点此重试', 'Could not load statistics. Retry'),
              ),
              onPressed: () => ref.invalidate(readingOverviewProvider),
            ),
          ),
          data: (view) => Align(
            alignment: Alignment.topCenter,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1420),
              child: LayoutBuilder(
                builder: (context, c) {
                  final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                  final large = c.maxWidth >= 950 && scale < 1.5;
                  final inline = c.maxWidth >= 1110 && scale <= 1.18;
                  final gap = large ? 16.0 : 12.0;
                  final side = large ? 26.0 : 12.0;
                  final pinned = !inline && c.maxHeight >= 440;
                  final selector = PeriodSelector(view);
                  final header = StatisticsDashboardTitle(
                    showCards: _showCards,
                    chart: view.chart,
                    period: inline
                        ? SizedBox(width: 570, child: selector)
                        : null,
                    onToggle: () => setState(() => _showCards = !_showCards),
                  );
                  return Column(
                    children: [
                      Padding(
                        padding: EdgeInsets.fromLTRB(
                          side,
                          large ? 16 : 6,
                          side,
                          inline ? 18 : 6,
                        ),
                        child: header,
                      ),
                      if (pinned)
                        Padding(
                          padding: EdgeInsets.fromLTRB(side, 0, side, 8),
                          child: selector,
                        ),
                      Expanded(
                        child: RefreshIndicator(
                          onRefresh: () async {
                            ref.invalidate(readingTrashProvider);
                            await ref
                                .read(readingOverviewProvider.notifier)
                                .reload();
                          },
                          child: SingleChildScrollView(
                            key: ValueKey(_showCards),
                            controller: _scroll,
                            physics: const AlwaysScrollableScrollPhysics(),
                            padding: EdgeInsets.fromLTRB(side, 0, side, 96),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (!inline && !pinned) ...[
                                  selector,
                                  SizedBox(height: gap),
                                ],
                                if (_showCards) ...[
                                  const StatisticsDashboard(),
                                ] else ...[
                                  ReadingSummary(view),
                                  SizedBox(height: gap),
                                  if (large)
                                    _WideReport(view, gap)
                                  else ...[
                                    StatisticChart(view),
                                    SizedBox(height: gap),
                                    ReadingHabits(view),
                                    SizedBox(height: gap),
                                    ReadingRanking(view),
                                    SizedBox(height: gap),
                                    ReadingBreakdown(view),
                                    SizedBox(height: gap),
                                    AnnotationSummary(view),
                                    SizedBox(height: gap),
                                    ShelfSummary(view.history),
                                  ],
                                ],
                                if (!editing)
                                  Padding(
                                    padding: const EdgeInsets.only(top: 18),
                                    child: StatCaption(
                                      l.stats(
                                        '数据在本机统计。AI 分析仅使用你授权的范围。',
                                        'Calculated locally. AI analysis uses only the data you allow.',
                                      ),
                                      maxLines: 2,
                                    ),
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _WideReport extends StatelessWidget {
  const _WideReport(this.view, this.gap);
  final ReadingOverview view;
  final double gap;
  @override
  Widget build(BuildContext context) {
    Widget stack(List<Widget> items) => Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final (i, item) in items.indexed) ...[
          if (i != 0) SizedBox(height: gap),
          item,
        ],
      ],
    );
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          flex: 3,
          child: stack([
            StatisticChart(view),
            ReadingRanking(view),
            AnnotationSummary(view),
          ]),
        ),
        SizedBox(width: gap),
        Expanded(
          flex: 2,
          child: stack([
            ReadingHabits(view),
            ReadingBreakdown(view),
            ShelfSummary(view.history),
          ]),
        ),
      ],
    );
  }
}
