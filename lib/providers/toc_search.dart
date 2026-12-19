import 'package:anx_reader/models/search_result_model.dart';
import 'package:flutter/foundation.dart';
import 'package:riverpod_annotation/riverpod_annotation.dart';

part 'toc_search.g.dart';

@immutable
class TocSearchState {
  const TocSearchState({
    this.query,
    this.warning,
    this.progress = 0.0,
    this.results = const [],
    this.isSearching = false,
    this.scrollOffset = 0.0,
  });

  final String? query;
  final String? warning;
  final double progress;
  final List<SearchResultModel> results;
  final bool isSearching;
  final double scrollOffset;

  bool get isActive => query != null && query!.isNotEmpty;

  TocSearchState copyWith({
    Object? query = _noValue,
    String? warning,
    double? progress,
    List<SearchResultModel>? results,
    bool? isSearching,
    double? scrollOffset,
  }) {
    return TocSearchState(
      query: identical(query, _noValue) ? this.query : query as String?,
      warning: warning ?? this.warning,
      progress: progress ?? this.progress,
      results: results ?? this.results,
      isSearching: isSearching ?? this.isSearching,
      scrollOffset: scrollOffset ?? this.scrollOffset,
    );
  }
}

const _noValue = Object();

@Riverpod(keepAlive: true)
class TocSearch extends _$TocSearch {
  @override
  TocSearchState build() => const TocSearchState();

  int _generation = 0;
  bool isCurrent(int id) => id == _generation && state.isSearching;

  int start(String query) {
    state = TocSearchState(query: query.trim(), isSearching: true);
    return ++_generation;
  }

  void append(List<Map<String, dynamic>> batch, double progress) {
    if (!state.isSearching) return;
    state = state.copyWith(
      progress: progress,
      results: batch.isEmpty
          ? state.results
          : List.unmodifiable([
              ...state.results,
              ...batch.map(SearchResultModel.fromJson),
            ]),
    );
  }

  void finish(String? warning) {
    state = state.copyWith(isSearching: false, warning: warning);
  }

  void updateScrollOffset(double offset) {
    state = state.copyWith(scrollOffset: offset);
  }

  void clear() {
    ++_generation;
    state = const TocSearchState();
  }
}
