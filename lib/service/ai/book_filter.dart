import 'package:anx_reader/service/ai/privacy.dart';
import 'package:sqflite/sqflite.dart';

/// Resolve local identities before SQL aggregates, date ranges and limits.
/// Unrestricted queries need no extra reads. An empty set matches nothing.
class AiBookFilter {
  AiBookFilter(this.db, this.privacy);
  final DatabaseExecutor db;
  final AiPrivacy privacy;
  Future<Map<int, String>>? _keys;

  Future<Map<int, String>> _read() async {
    final rows = await db.query('tb_books', columns: ['id', 'create_time']);
    final keys = <int, String>{};
    for (final row in rows) {
      final created = DateTime.tryParse(row['create_time']?.toString() ?? '');
      if (created == null) continue;
      final id = row['id'] as int;
      keys[id] = privacyBookKey(id, created);
    }
    return keys;
  }

  Future<Set<int>?> ids(AiData data) async {
    final rule = privacy.rule(data);
    if (!rule.filtered) return null;
    if (rule.empty) return const {};
    final keys = await (_keys ??= _read());
    return {
      for (final entry in keys.entries)
        if (rule.accepts(entry.value)) entry.key,
    };
  }
}
