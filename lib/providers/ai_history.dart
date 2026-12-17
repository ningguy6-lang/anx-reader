import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final aiHistoryProvider = AsyncNotifierProvider<AiHistoryNotifier,
    List<AiChatHistoryEntry>>(AiHistoryNotifier.new);

class AiHistoryNotifier extends AsyncNotifier<List<AiChatHistoryEntry>> {
  @override
  Future<List<AiChatHistoryEntry>> build() => AiHistoryStore.readHistory();

  Future<void> _load() async {
    try {
      final history = await AiHistoryStore.readHistory();
      state = AsyncValue.data(history);
    } catch (error, stack) {
      state = AsyncValue.error(error, stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _load();
  }

  Future<void> upsert(AiChatHistoryEntry entry) async {
    await AiHistoryStore.upsertEntry(entry);
    await _load();
  }

  Future<void> remove(String id) async {
    await AiHistoryStore.removeEntry(id);
    await _load();
  }

  Future<void> clear() async {
    await AiHistoryStore.clear();
    state = const AsyncValue.data([]);
  }

  AiChatHistoryEntry? findById(String id) {
    return state.maybeWhen(
      data: (entries) {
        for (final entry in entries) {
          if (entry.id == id) {
            return entry;
          }
        }
        return null;
      },
      orElse: () => null,
    );
  }
}
