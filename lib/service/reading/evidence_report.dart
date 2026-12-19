import 'dart:convert';

import 'package:crypto/crypto.dart';
import 'package:sqflite/sqflite.dart';

import 'reading_session.dart';

enum EvidenceKind {
  claim('作者主张'),
  evidence('证据'),
  counterexample('反例'),
  inference('AI 推断'),
  note('私人注释');

  const EvidenceKind(this.label);
  final String label;
}

class Evidence {
  final EvidenceKind kind;
  final String summary;
  final SourceRange quote;
  const Evidence(this.kind, this.summary, this.quote);
  Map<String, dynamic> toJson() => {
    'kind': kind.name,
    'summary': summary,
    'quote': quote.toJson(),
  };
  factory Evidence.fromJson(Map m) => Evidence(
    EvidenceKind.values.byName(m['kind']),
    m['summary'],
    SourceRange.fromJson(m['quote']),
  );
}

/// Entries account for contiguous UTF-16 source offsets, independent of
/// the current font size, number of columns, or visual pagination.
class Coverage {
  const Coverage(
    this.index,
    this.start,
    this.end,
    this.total,
    this.reason, {
    this.page,
  });
  final int index, start, end;
  final int? total, page;
  final String? reason;
  Map<String, dynamic> toJson() => {
    'index': index,
    'start': start,
    'end': end,
    'total': total,
    'reason': reason,
    'page': page,
  };
  factory Coverage.fromJson(Map m) => Coverage(
    m['index'],
    m['start'],
    m['end'],
    m['total'],
    m['reason'],
    page: m['page'],
  );
  String get description => switch (reason) {
    'noTextLayer' => '无文字层',
    'budget' => '达到预算',
    'empty' => '未提取到文字',
    'unverified' => '未能核对引文',
    'truncated' => '取材截断',
    'model' => '模型请求失败',
    'orderMismatch' => '本机阅读顺序与报告不一致',
    null => '已核对',
    _ => '无法读取',
  };
}

class EvidenceReport {
  EvidenceReport({
    required this.version,
    required this.scope,
    required this.order,
    required this.recipient,
    required this.created,
    required this.ledger,
    required this.items,
    this.notesAllowed = false,
  });
  final String version, scope, recipient;
  final int created;
  final List<int> order;
  final List<Coverage> ledger;
  final List<Evidence> items;
  final bool notesAllowed;

  // Local display/export must not promote a partial remote book ledger
  // merely because its own declared order omits unavailable sections.
  EvidenceReport forOrder(List<int> actual) {
    if (scope != 'book' ||
        (actual.length == order.length &&
            actual.indexed.every((p) => p.$2 == order[p.$1]))) {
      return this;
    }
    final missing = actual.where((i) => !order.contains(i));
    return EvidenceReport(
      version: version,
      scope: scope,
      order: order,
      created: created,
      recipient: recipient,
      notesAllowed: notesAllowed,
      items: items,
      ledger: [
        ...ledger,
        for (final i in missing) Coverage(i, 0, 0, null, 'orderMismatch'),
        if (missing.isEmpty) Coverage(order.first, 0, 0, null, 'orderMismatch'),
      ],
    );
  }

  bool get complete {
    if (order.isEmpty ||
        order.toSet().length != order.length ||
        (scope == 'chapter' && order.length != 1) ||
        items.any((e) => e.quote.version != version || !e.quote.readable)) {
      return false;
    }
    if (scope == 'selection') {
      return ledger.isNotEmpty &&
          ledger.every(
            (r) =>
                r.reason == null &&
                items.any(
                  (e) =>
                      e.quote.reason == null &&
                      e.quote.index == r.index &&
                      e.quote.start == r.start &&
                      e.quote.end == r.end,
                ),
          );
    }
    var cursor = 0;
    for (final index in order) {
      int from = 0;
      int? total;
      while (cursor < ledger.length && ledger[cursor].index == index) {
        final r = ledger[cursor++];
        total ??= r.total;
        if (r.reason != null ||
            r.total != total ||
            r.start != from ||
            r.end <= from ||
            !items.any(
              (e) =>
                  e.kind != EvidenceKind.note &&
                  e.quote.index == index &&
                  e.quote.total == r.total &&
                  e.quote.page == r.page &&
                  e.quote.start == from &&
                  e.quote.end == r.end,
            )) {
          return false;
        }
        from = r.end;
      }
      if (from == 0 || total != from) return false;
    }
    return cursor == ledger.length;
  }

  String get label => scope == 'book'
      ? '全书报告'
      : scope == 'selection'
      ? '选区问答'
      : '章节报告';
  String get status => complete ? '所选范围已核对' : '覆盖不完整';
  Map<String, dynamic> toJson() => {
    'version': version,
    'scope': scope,
    'order': order,
    'created': created,
    'recipient': recipient,
    'notesAllowed': notesAllowed,
    'ledger': [for (final r in ledger) r.toJson()],
    'items': [for (final e in items) e.toJson()],
  };
  String get id => sha256.convert(utf8.encode(jsonEncode(toJson()))).toString();
  String get key => 'evidence/$version/$id';
  String get locations => const JsonEncoder.withIndent('  ').convert(toJson());

  factory EvidenceReport.fromJson(Map m) {
    final report = EvidenceReport(
      version: m['version'],
      scope: m['scope'],
      order: List<int>.from(m['order']),
      created: m['created'],
      recipient: m['recipient'],
      notesAllowed: m['notesAllowed'] == true,
      ledger: [for (final r in m['ledger']) Coverage.fromJson(r)],
      items: [for (final e in m['items']) Evidence.fromJson(e)],
    );
    if (!RegExp(r'^[0-9a-f]{64}$').hasMatch(report.version) ||
        !const {'book', 'chapter', 'selection'}.contains(report.scope) ||
        report.order.isEmpty ||
        report.order.any((i) => i < 0) ||
        report.items.any(
          (e) =>
              e.quote.version != report.version ||
              !e.quote.readable ||
              !report.order.contains(e.quote.index) ||
              (e.kind == EvidenceKind.note && !report.notesAllowed),
        )) {
      throw const FormatException('报告和原书不匹配');
    }
    return report;
  }

  String get markdown {
    final out = StringBuffer(
      '# $label · $status\n\n原书 SHA-256 `$version`\n\n模型 $recipient\n\n',
    );
    for (final (i, item) in items.indexed) {
      out.writeln(
        '## ${i + 1}. ${item.kind.label} · ${item.quote.label}\n\n${item.summary}\n',
      );
      out.writeln(
        '> ${item.quote.text}\n\n定位 `${item.quote.focusCfi ?? item.quote.cfi}`\n',
      );
    }
    out.writeln('## 覆盖记录\n');
    for (final row in ledger) {
      out.writeln(
        '- ${row.page == null ? "节 ${row.index + 1}" : "PDF 页 ${row.page}"} · ${row.start}–${row.end} / ${row.total ?? "?"} · ${row.description}',
      );
    }
    return out.toString();
  }
}

class EvidenceStore {
  static Future<void> ensure(DatabaseExecutor db) => db.execute(
    'CREATE TABLE IF NOT EXISTS reading_evidence(id TEXT PRIMARY KEY, version TEXT NOT NULL, payload TEXT NOT NULL)',
  );
  static Future<void> save(DatabaseExecutor db, EvidenceReport report) async {
    await ensure(db);
    final data = EvidenceReport.fromJson(report.toJson());
    await db.insert('reading_evidence', {
      'id': data.id,
      'version': data.version,
      'payload': jsonEncode(data.toJson()),
    }, conflictAlgorithm: ConflictAlgorithm.ignore);
  }

  static Future<List<EvidenceReport>> list(
    DatabaseExecutor db,
    String version,
  ) async {
    await ensure(db);
    final rows = await db.query(
      'reading_evidence',
      where: 'version=?',
      whereArgs: [version],
      orderBy: 'rowid DESC',
    );
    return [
      for (final row in rows)
        EvidenceReport.fromJson(jsonDecode(row['payload'] as String)),
    ];
  }
}
