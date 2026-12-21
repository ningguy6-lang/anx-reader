import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/widgets/statistic/dashboard_tiles/dashboard_tile_base.dart';
import 'package:anx_reader/widgets/statistic/dashboard_tiles/dashboard_tile_metadata.dart';
import 'package:anx_reader/widgets/statistic/dashboard_tiles/dashboard_tile_registry.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

class PeriodSummaryTile extends StatisticsDashboardTileBase {
  const PeriodSummaryTile();

  @override
  StatisticsDashboardTileMetadata get metadata =>
      StatisticsDashboardTileMetadata(
        type: StatisticsDashboardTileType.periodSummary,
        title: l10nLocal.tilePeriodSummaryTitle,
        description: l10nLocal.tilePeriodSummaryDescription,
        columnSpan: 2,
        rowSpan: 1,
        icon: Icons.bar_chart_rounded,
      );

  @override
  Widget buildCorner(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final view = ref.watch(readingOverviewProvider).asData?.value;
    if (view == null) return const SizedBox.shrink();
    final label = view.chart.isSelectingDay
        ? l.stats('日', 'Day')
        : switch (view.chart.mode) {
            ChartMode.week => l.statisticWeek,
            ChartMode.month => l.statisticMonth,
            ChartMode.year => l.statisticYear,
            ChartMode.heatmap => l.statisticAll,
          };
    return cornerText(context, label);
  }

  @override
  Widget buildContent(BuildContext context, WidgetRef ref) {
    final view = ref.watch(readingOverviewProvider).asData?.value;
    if (view == null) return const SizedBox.shrink();
    final theme = Theme.of(context);
    final total = view.history.lifetimeSeconds;
    final fraction = total > 0 ? view.seconds / total : 0.0;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              L10n.of(context).duration(view.seconds),
              style: theme.textTheme.headlineSmall,
            ),
          ),
        ),
        Text(
          '${(fraction * 100).toStringAsFixed(1)}%',
          style: theme.textTheme.labelMedium,
        ),
        const SizedBox(height: 6),
        LinearProgressIndicator(value: fraction, minHeight: 6),
      ],
    );
  }
}
