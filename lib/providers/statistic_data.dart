import 'package:anx_reader/dao/reading_time.dart';
import 'package:anx_reader/dao/reading_time_edits.dart';
import 'package:anx_reader/enums/chart_mode.dart';
import 'package:anx_reader/models/statistic_data_model.dart';
import 'package:anx_reader/service/reading/local_reading_stats.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'statistic_data.g.dart';

final readingTrashProvider = FutureProvider.autoDispose<List<TimeRow>>(
  (ref) async => ReadingTrash.list(await readingTimeDao.database),
);

final readingOverviewProvider =
    AsyncNotifierProvider.autoDispose<
      ReadingOverviewController,
      ReadingOverview
    >(ReadingOverviewController.new);

class ReadingOverviewController extends AsyncNotifier<ReadingOverview> {
  Future<LocalReadingHistory> load() async =>
      LocalReadingHistory.load(await readingTimeDao.database);

  @override
  Future<ReadingOverview> build() async {
    ++_generation;
    final history = await load();
    return history.view(history.initialMode, history.today);
  }

  // Navigation is synchronous within a single snapshot. A late database
  // refresh must use the latest selection, not the one at refresh start.
  int _generation = 0;
  Future<void> reload() async {
    final generation = ++_generation;
    final result = await AsyncValue.guard(() async {
      final history = await load();
      final chart = state.value?.chart;
      return history.view(
        chart?.mode ?? history.initialMode,
        chart?.date ?? history.today,
        single: chart?.isSelectingDay ?? false,
      );
    });
    if (ref.mounted && generation == _generation) state = result;
  }

  void select({ChartMode? mode, DateTime? date, bool single = false}) {
    final view = state.asData?.value;
    if (view == null) return;
    final history = view.history;
    final day = readingDay(date ?? view.chart.date);
    if (day.isAfter(history.today)) return;
    state = AsyncData(
      history.view(mode ?? view.chart.mode, day, single: single),
    );
  }

  void shift(int by) {
    final view = state.asData?.value;
    if (view == null) return;
    final start = view.frameStart;
    final day = switch (view.chart.mode) {
      ChartMode.week => start.add(Duration(days: 7 * by)),
      ChartMode.month => DateTime.utc(start.year, start.month + by),
      ChartMode.year => DateTime.utc(start.year + by),
      ChartMode.heatmap => null,
    };
    if (day == null || day.isAfter(view.history.today)) return;
    select(date: day);
  }

  void openBucket(int index) {
    final view = state.asData?.value;
    if (view == null) return;
    if (view.chart.mode == ChartMode.year) {
      select(
        mode: ChartMode.month,
        date: DateTime.utc(view.chart.date.year, index + 1),
      );
    } else {
      final day = view.frameStart.add(Duration(days: index));
      select(
        date: day,
        single: !view.chart.isSelectingDay || view.chart.date != day,
      );
    }
  }
}

/// Compatibility for the existing custom cards and AI period picker. No
/// additional local metrics, note details or goal settings are attached.
@riverpod
class StatisticData extends _$StatisticData {
  @override
  FutureOr<StatisticDataModel> build() {
    final overview = ref.watch(readingOverviewProvider);
    if (overview.hasValue) return overview.requireValue.chart;
    return ref
        .watch(readingOverviewProvider.future)
        .then((value) => value.chart);
  }
}
