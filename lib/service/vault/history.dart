part of 'vault.dart';

enum RetentionMode { count, days }

typedef BackupRetention = ({RetentionMode mode, int value});
const defaultRetention = (mode: RetentionMode.count, value: 10);
const retentionCounts = [5, 10, 20, 50, 100];
const retentionDays = [7, 14, 30, 90, 180, 365];

enum RestoreReason { deletion, reading, change, current }

/// A vector of per-device sequence numbers identifies an exact closed subset
/// of the authenticated journal. A single global version cannot do this when
/// two devices independently commit immutable branches at the same version.
class CloudVersion {
  CloudVersion._(this.cut, this.at, this.reason, this.books, this.notes);
  final Map<String, int> cut;
  final DateTime at;
  final RestoreReason reason;
  final int books, notes;
  late final int _eventCount = cut.values.fold<int>(0, (a, b) => a + b);
  late final String id = hashOf([
    for (final d in cut.keys.toList()..sort()) [d, cut[d]],
  ]);

  factory CloudVersion._before(
    Journal events,
    Tips tips,
    DateTime at,
    RestoreReason reason,
  ) {
    final cut = <String, int>{};
    for (final e in events.values) {
      final device = e['device'] as String, seq = e['seq'] as int;
      if (seq > (cut[device] ?? 0)) cut[device] = seq;
    }
    int count(String type) => tips.entries
        .where(
          (e) =>
              e.key.startsWith(type) && e.value.any((t) => t['value'] != null),
        )
        .length;
    return CloudVersion._(
      Map.unmodifiable(cut),
      at,
      reason,
      count('book/'),
      count('note/'),
    );
  }
  factory CloudVersion._read(Json row) {
    final cut = Map<String, int>.from(row['cut']);
    check(
      cut.isNotEmpty &&
          cut.entries.every((e) => validId.hasMatch(e.key) && e.value > 0),
    );
    return CloudVersion._(
      Map.unmodifiable(cut),
      DateTime.fromMillisecondsSinceEpoch(row['at'], isUtc: true),
      RestoreReason.values.byName(row['reason']),
      row['books'],
      row['notes'],
    );
  }
  Json _json() => {
    'cut': cut,
    'at': at.millisecondsSinceEpoch,
    'reason': reason.name,
    'books': books,
    'notes': notes,
  };

  Journal _events(Journal all) {
    final result = <String, Json>{
      for (final e in all.entries)
        if (e.value['seq'] <= (cut[e.value['device']] ?? 0)) e.key: e.value,
    };
    check(result.length == _eventCount, '历史版本不完整，未恢复');
    return result;
  }
}

typedef CloudHistory = ({
  BackupRetention retention,
  List<CloudVersion> versions,
});
typedef MissingBook = ({
  String hash,
  String title,
  bool original,
  int notes,
  int records,
  int bytes,
});
typedef ConfirmRecovery = Future<Set<String>?> Function(List<MissingBook>);

class _HistoryIndex {
  BackupRetention policy = defaultRetention;
  int revision = 0, updated = 0;
  final points = <String, CloudVersion>{};

  void add(Json? data) {
    if (data == null) return;
    final rev = data['revision'] as int;
    final mode = RetentionMode.values.byName(data['mode']);
    final value = data['value'] as int;
    check(
      (mode == RetentionMode.count ? retentionCounts : retentionDays).contains(
        value,
      ),
      '历史保留规则无效',
    );
    // Equal revisions can come from two concurrent non-CAS branches.
    if (rev > revision ||
        (rev == revision &&
            '${mode.name}$value'.compareTo(
                  '${policy.mode.name}${policy.value}',
                ) >
                0)) {
      policy = (mode: mode, value: value);
      revision = rev;
    }
    if (data['updated'] > updated) updated = data['updated'];
    for (final row in data['points'] as List) {
      _add(CloudVersion._read(row));
    }
  }

  void _add(CloudVersion point) {
    final previous = points[point.id];
    if (previous == null ||
        point.at.isAfter(previous.at) ||
        (point.at == previous.at &&
            point.reason.index < previous.reason.index)) {
      points[point.id] = point;
    }
  }

  List<CloudVersion> retained(DateTime now) {
    final list = points.values.toList()
      ..sort((a, b) {
        final byTime = b.at.compareTo(a.at);
        if (byTime != 0) return byTime;
        // A later cut of the same journal includes more events, even when
        // several commits share the same millisecond. Use the digest only
        // to order independent branches with the same event count.
        final byEvents = b._eventCount.compareTo(a._eventCount);
        return byEvents != 0 ? byEvents : b.id.compareTo(a.id);
      });
    if (policy.mode == RetentionMode.count) {
      return list.take(policy.value).toList();
    }
    final start = now.subtract(Duration(days: policy.value));
    return list.where((p) => !p.at.isBefore(start)).toList();
  }

  void beforeChange(
    Journal events,
    Tips tips,
    Iterable<dynamic> pending,
    DateTime now,
    Duration readingInterval,
  ) {
    updated = now.millisecondsSinceEpoch;
    if (!tips.values.any((list) => list.any((e) => e['value'] != null))) return;
    final changes = pending.where((e) => !events.containsKey(e['id']));
    final deleted = changes.any((e) => e['value'] == null);
    final reading =
        !deleted &&
        changes.every(
          (e) =>
              e['key'].startsWith('progress/') ||
              e['key'].startsWith('report/'),
        );
    if (reading) {
      final last = retained(now).firstOrNull;
      if (last != null &&
          last.reason == RestoreReason.reading &&
          now.difference(last.at) < readingInterval) {
        return;
      }
    }
    _add(
      CloudVersion._before(
        events,
        tips,
        now,
        deleted
            ? RestoreReason.deletion
            : reading
            ? RestoreReason.reading
            : RestoreReason.change,
      ),
    );
  }

  Json write(DateTime now, BackupRetention? change) {
    if (change != null && change != policy) {
      check(
        (change.mode == RetentionMode.count ? retentionCounts : retentionDays)
            .contains(change.value),
        '保留范围无效',
      );
      policy = change;
      revision++;
    }
    return {
      'mode': policy.mode.name,
      'value': policy.value,
      'revision': revision,
      'updated': updated,
      'points': [for (final p in retained(now)) p._json()],
    };
  }

  CloudHistory view(Journal all, Tips tips, DateTime now) => (
    retention: policy,
    versions: [
      if (tips.values.any((list) => list.any((e) => e['value'] != null)))
        CloudVersion._before(
          all,
          tips,
          DateTime.fromMillisecondsSinceEpoch(updated, isUtc: true),
          RestoreReason.current,
        ),
      ...retained(now),
    ],
  );
}

extension VaultRecovery on Vault {
  Future<CloudHistory> history() async {
    check(Vault._busy.add(dir.absolute.path), '保险库正在同步');
    try {
      final history = _HistoryIndex();
      final (_, all, _, _) = await _remote(
        await _load(),
        true,
        history: history,
      );
      return history.view(all, _validate(all), clock().toUtc());
    } finally {
      Vault._busy.remove(dir.absolute.path);
    }
  }

  // Recover only records missing locally. A deletion is undone by a new
  // descendant on the next normal sync, never by overwriting an old head.
  Future<int> recover(
    String id,
    LibrarySnapshot snapshot,
    ConfirmRecovery confirm,
  ) async {
    check(Vault._busy.add(dir.absolute.path), '保险库正在同步');
    final originals = <String, File>{}, art = <String, File>{};
    try {
      await dir.create(recursive: true);
      final state = await _load();
      check((state['pending'] as Json).isEmpty, '还有未提交的变更，请先完成同步');
      final history = _HistoryIndex();
      final (_, all, sums, _) = await _remote(state, true, history: history);
      final current = _validate(all);
      final match = history
          .view(all, current, clock().toUtc())
          .versions
          .where((p) => p.id == id)
          .firstOrNull;
      check(match != null, '该版本已经变更，请刷新版本列表');
      final selected = _validate(match!._events(all));
      final local = await snapshot.project(
        state['paths'] ?? <String, dynamic>{},
      );
      final changes = <String, Json>{};
      final ranges = {
        for (final e in local.entries)
          if (e.key.startsWith('note/'))
            (e.key.split('/')[1], e.value.value['cfi']),
      };
      final byBook = <String, List<String>>{};
      for (final entry in selected.entries) {
        final key = entry.key;
        if (local.containsKey(key) || _diverged(entry.value)) continue;
        final old = entry.value.first;
        if (old['value'] == null) continue;
        final heads = current[key];
        if (heads == null || _diverged(heads)) continue;
        final parts = key.split('/');
        final owner = 'book/${parts[1]}';
        final book = selected[owner];
        if (!local.containsKey(owner) &&
            (book == null ||
                _diverged(book) ||
                book.first['value'] == null ||
                current[owner] == null ||
                _diverged(current[owner]!))) {
          continue;
        }
        // Prefer a newer live copy when the requested record still exists.
        final event = heads.first['value'] == null ? old : heads.first;
        if (parts.first == 'note') {
          final cfi = event['value']['cfi'];
          if (cfi != null && cfi != '' && !ranges.add((parts[1], cfi))) {
            continue;
          }
        }
        (byBook[parts[1]] ??= []).add(key);
        changes[key] = event;
      }
      if (changes.isEmpty) return 0;
      final preview = <MissingBook>[];
      for (final group in byBook.entries) {
        final hash = group.key;
        final owner = 'book/$hash';
        final meta = local[owner]?.value ?? changes[owner]!['value'];
        preview.add((
          hash: hash,
          title: meta['title'] ?? '无标题',
          original: changes.containsKey(owner),
          records: group.value.length,
          notes: group.value.where((key) => key.startsWith('note/')).length,
          bytes:
              (changes[owner]?['value']['size'] as int? ?? 0) +
              (changes['cover/$hash']?['value']['size'] as int? ?? 0),
        ));
      }
      final chosen = await confirm(preview);
      if (chosen == null || chosen.isEmpty) return -1;
      changes.removeWhere((key, _) => !chosen.contains(key.split('/')[1]));
      if (changes.isEmpty) return -1;
      await snapshot.ensureCurrent();
      final recovered = <String>{
        ...List<String>.from(state['recovered'] ?? []),
      };
      for (final entry in changes.entries) {
        final key = entry.key;
        final event = entry.value;
        if (key.startsWith('book/') || key.startsWith('cover/')) {
          final files = key.startsWith('book/') ? originals : art;
          if (event['object'] != null) {
            files[key] = await _books.download(BookObject.fromEvent(event));
            recovered.add(event['id']);
          } else {
            final file = files[key] = _file('recover-${token()}.anx-part');
            await file.storeContent(event['value']['size'], _legacy(event));
            check(
              await file.contentLength() == event['value']['size'] &&
                  'book/${await sha256.bind(file.openContent()).first}' == key,
              '旧版原书校验失败',
            );
          }
        }
        final heads = current[key]!;
        if (heads.first['value'] == null) {
          state['tracked'][key] = {
            'hash': hashOf(null),
            'ids': [for (final e in heads) e['id']],
          };
        }
      }
      final (_, _, latest, _) = await _remote(state, true);
      checkStable(
        latest.length == sums.length &&
            sums.entries.every((e) => latest[e.key] == e.value),
        '云端在恢复期间有变化，请刷新后重试',
      );
      state['recovered'] = recovered.toList();
      state['paths'] = snapshot.paths;
      await _save(state);
      await snapshot.apply(
        changes,
        art,
        () => _save(state),
        receivedBooks: originals,
      );
      return changes.length;
    } finally {
      Vault._busy.remove(dir.absolute.path);
      for (final file in [...originals.values, ...art.values]) {
        if (await file.exists()) await file.delete();
      }
    }
  }
}
