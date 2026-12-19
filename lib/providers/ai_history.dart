import 'package:anx_reader/providers/ai_chat.dart';
import 'package:anx_reader/service/ai/ai_history.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

final aiHistoryProvider =
    AsyncNotifierProvider<AiHistoryNotifier, List<AiChatHistoryEntry>>(
      AiHistoryNotifier.new,
    );

class AiHistoryNotifier extends AsyncNotifier<List<AiChatHistoryEntry>> {
  @override
  Future<List<AiChatHistoryEntry>> build() async {
    final generation = _readId;
    final entries = await AiHistoryStore.readHistory();
    if (generation != _readId) return state.value ?? const [];
    return entries;
  }

  int _readId = 0;
  Future<void> _load() async {
    final id = ++_readId;
    try {
      final history = await AiHistoryStore.readHistory();
      if (ref.mounted && id == _readId) state = AsyncValue.data(history);
    } catch (error, stack) {
      if (ref.mounted && id == _readId) state = AsyncValue.error(error, stack);
    }
  }

  Future<void> refresh() async {
    state = const AsyncValue.loading();
    await _load();
  }

  Future<void> upsert(AiChatHistoryEntry entry) async {
    await AiHistoryStore.upsertEntry(entry);
    if (ref.mounted && entry.isCurrent?.call() != false) await _load();
  }

  Future<void> remove(String id) async {
    final chat = ref.read(aiChatProvider.notifier);
    if (chat.currentSessionId() == id) chat.clear();
    ++_readId;
    await AiHistoryStore.removeEntry(id);
    await _load();
  }

  Future<void> clear() async {
    ref.read(aiChatProvider.notifier).clear();
    ++_readId;
    await AiHistoryStore.clear();
    if (ref.mounted) {
      ++_readId;
      state = const AsyncValue.data([]);
    }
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
