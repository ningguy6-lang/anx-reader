import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/providers/dashboard_tiles_provider.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/common/anx_button.dart';
import 'package:anx_reader/widgets/common/container/filled_container.dart';
import 'package:anx_reader/widgets/statistic/dashboard_tiles/dashboard_tile_registry.dart';
import 'package:anx_reader/widgets/statistic/reading_analysis_dialog.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:anx_reader/widgets/statistic/overview_style.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:introduction_screen/introduction_screen.dart';

// Provider to track current page index in IntroductionScreen
class _CurrentPageIndex extends Notifier<int> {
  @override
  int build() => 0;
  void selectPage(int index) => state = index;
}

final _currentPageIndexProvider = NotifierProvider<_CurrentPageIndex, int>(
  _CurrentPageIndex.new,
);

class StatisticsDashboardTitle extends ConsumerWidget {
  const StatisticsDashboardTitle({
    super.key,
    this.chart,
    this.period,
    this.showCards = false,
    this.onToggle,
  });
  final StatisticDataModel? chart;
  final Widget? period;
  final bool showCards;
  final VoidCallback? onToggle;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final l = L10n.of(context);
    final data = chart ?? ref.watch(statisticDataProvider).asData?.value;
    final editing = showCards && ref.watch(dashboardTilesProvider).isEditing;
    final notifier = ref.read(dashboardTilesProvider.notifier);
    final label = showCards
        ? l.stats('返回概览', 'Overview')
        : l.stats('自选卡片', 'My cards');
    final icon = Icon(
      showCards ? Icons.arrow_back_rounded : Icons.dashboard_customize_outlined,
      size: 19,
    );
    return LayoutBuilder(
      builder: (context, c) {
        final narrow = c.maxWidth < 560;
        return Row(
          children: [
            Flexible(
              fit: period == null ? FlexFit.tight : FlexFit.loose,
              child: Align(
                alignment: AlignmentDirectional.centerStart,
                child: FittedBox(
                  fit: BoxFit.scaleDown,
                  child: Text(
                    showCards
                        ? l.stats('自选卡片', 'My cards')
                        : l.stats('阅读统计', 'Reading statistics'),
                    style: Theme.of(context).textTheme.headlineSmall
                        ?.copyWith(fontWeight: FontWeight.w700),
                  ),
                ),
              ),
            ),
            if (period != null) ...[
              const SizedBox(width: 12),
              period!,
              const Spacer(),
            ],
            if (editing) ...[
              IconButton(
                tooltip: l.commonCancel,
                onPressed: notifier.discardChanges,
                icon: const Icon(Icons.close),
              ),
              IconButton(
                tooltip: l.statisticsDashboardAddCard,
                onPressed: notifier.availableTiles.isEmpty
                    ? null
                    : () => showModalBottomSheet<void>(
                        context: context,
                        isScrollControlled: true,
                        backgroundColor: Colors.transparent,
                        builder: (_) => const AddTileSheetContent(),
                      ),
                icon: const Icon(Icons.add),
              ),
              IconButton(
                tooltip: l.commonSave,
                onPressed: notifier.saveLayout,
                icon: const Icon(Icons.save_outlined),
              ),
            ] else ...[
              if (showCards)
                IconButton(
                  key: const ValueKey('stats-edit-cards'),
                  tooltip: l.commonEdit,
                  onPressed: notifier.editLayout,
                  icon: const Icon(Icons.edit_outlined, size: 19),
                ),
              if (onToggle != null)
                narrow
                    ? IconButton(
                        icon: icon,
                        tooltip: label,
                        onPressed: onToggle,
                      )
                    : TextButton.icon(
                        icon: icon,
                        label: Text(label),
                        onPressed: onToggle,
                      ),
              if (EnvVar.enableAIFeature) ...[
                const SizedBox(width: 6),
                FilledButton.tonalIcon(
                  icon: const Icon(Icons.auto_awesome_outlined, size: 17),
                  label: Text(l.stats('AI 分析', 'AI analysis')),
                  style: narrow
                      ? FilledButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 12),
                        )
                      : null,
                  onPressed: data == null
                      ? null
                      : () => showReadingAnalysis(context, data),
                ),
              ],
            ],
          ],
        );
      },
    );
  }
}

class AddTileSheetContent extends ConsumerStatefulWidget {
  const AddTileSheetContent({super.key});

  @override
  ConsumerState<ConsumerStatefulWidget> createState() =>
      _AddTileSheetContentState();
}

class _AddTileSheetContentState extends ConsumerState<AddTileSheetContent> {
  late final List<StatisticsDashboardTileType> availableTiles;

  @override
  void initState() {
    super.initState();
    final notifier = ref.read(dashboardTilesProvider.notifier);
    availableTiles = notifier.availableTiles;
  }

  @override
  Widget build(BuildContext context) {
    final notifier = ref.read(dashboardTilesProvider.notifier);

    final currentIndex = ref.watch(_currentPageIndexProvider);

    // Bounds checking to prevent IndexError
    if (availableTiles.isEmpty) {
      return const SizedBox.shrink();
    }

    // Ensure currentIndex is within valid bounds
    final validIndex = currentIndex.clamp(0, availableTiles.length - 1);
    if (currentIndex != validIndex) {
      // Schedule index correction for next frame
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) {
          ref.read(_currentPageIndexProvider.notifier).selectPage(validIndex);
        }
      });
    }
    final l10n = L10n.of(context);

    return FilledContainer(
      color: Theme.of(context).scaffoldBackgroundColor,
      height: MediaQuery.of(context).size.height * 0.6,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: Row(
              children: [
                Text(
                  l10n.statisticsDashboardAddTileTitle,
                  style: Theme.of(context).textTheme.headlineSmall
                      ?.copyWith(fontWeight: FontWeight.bold),
                ),
                const Spacer(),
                IconButton(
                  onPressed: () => Navigator.pop(context),
                  icon: const Icon(Icons.close),
                ),
              ],
            ),
          ),
          // Introduction Screen
          Expanded(
            child: IntroductionScreen(
              showDoneButton: false,
              pages: availableTiles.map((type) {
                final dashboardTile = dashboardTileRegistry[type]!;
                final metadata = dashboardTile.metadata;
                return PageViewModel(
                  titleWidget: Text(
                    metadata.title,
                    style: Theme.of(context).textTheme.headlineMedium,
                  ),
                  bodyWidget: Column(
                    children: [
                      SizedBox(
                        height: dashboardTile.tileSize(context).height,
                        width: dashboardTile.tileSize(context).width,
                        child: dashboardTile.buildTile(context, ref),
                      ),
                      SizedBox(height: 40),
                      Text(
                        metadata.description,
                        style: Theme.of(context).textTheme.bodyLarge,
                        textAlign: TextAlign.center,
                      ),
                    ],
                  ),
                  decoration: PageDecoration(
                    bodyPadding: EdgeInsets.all(0),
                    pageMargin: EdgeInsets.all(0),
                  ),
                );
              }).toList(),
              onDone: () {
                // Navigator.pop(context);
              },
              onChange: (index) {
                ref.read(_currentPageIndexProvider.notifier).selectPage(index);
              },
              showBackButton: false,
              showNextButton: false,
              dotsDecorator: DotsDecorator(
                size: const Size.square(10.0),
                activeSize: const Size(20.0, 10.0),
                activeColor: Theme.of(context).primaryColor,
                color: Colors.black26,
                spacing: const EdgeInsets.symmetric(horizontal: 3.0),
                activeShape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(25.0),
                ),
              ),
            ),
          ),
          // Add Button
          Padding(
            padding: const EdgeInsets.all(16.0),
            child: SizedBox(
              width: double.infinity,
              child: AnxButton.icon(
                disabled: notifier.workingTiles.contains(
                  availableTiles[validIndex],
                ),
                onPressed: () {
                  notifier.addTile(availableTiles[validIndex]);
                  setState(() {});
                },
                icon: const Icon(Icons.add),
                label: Text(
                  l10n.statisticsDashboardAddTileButton(
                    dashboardTileRegistry[availableTiles[validIndex]]!
                        .metadata
                        .title,
                  ),
                  style: const TextStyle(fontSize: 16),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
