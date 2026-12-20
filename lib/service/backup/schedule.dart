import 'dart:async';
import 'dart:convert';

import 'package:shared_preferences/shared_preferences.dart';

enum BackupTrigger { startup, foreground, openBook, closeBook }

const changeDelays = [-1, 0, 1, 5, 10, 15, 30, 60];
const checkIntervals = [0, 5, 15, 30, 60, 180, 360, 720, 1440];
const localVersionCounts = [3, 5, 10, 20];
const readingIntervals = [0, 5, 15, 30, 60, 180, 360, 1440];

class BackupTiming {
  const BackupTiming({
    required this.enabled,
    this.delay = 5,
    this.interval = 0,
    this.keep = 5,
    this.readingMinutes = 60,
    this.triggers = const {BackupTrigger.startup, BackupTrigger.closeBook},
  });

  static const local = BackupTiming(enabled: false);
  static const cloud = BackupTiming(
    enabled: true,
    triggers: {
      BackupTrigger.startup,
      BackupTrigger.foreground,
      BackupTrigger.closeBook,
    },
  );
  final bool enabled;
  // Minutes from the FIRST committed edit. -1 disables this trigger.
  final int delay;
  final int interval;
  final int keep;
  final int readingMinutes;
  final Set<BackupTrigger> triggers;
  bool get hasTrigger => delay >= 0 || interval > 0 || triggers.isNotEmpty;

  BackupTiming copyWith({
    bool? enabled,
    int? delay,
    int? interval,
    int? keep,
    int? readingMinutes,
    Set<BackupTrigger>? triggers,
  }) => BackupTiming(
    enabled: enabled ?? this.enabled,
    delay: delay ?? this.delay,
    interval: interval ?? this.interval,
    keep: keep ?? this.keep,
    readingMinutes: readingMinutes ?? this.readingMinutes,
    triggers: triggers == null ? this.triggers : Set.unmodifiable(triggers),
  );

  Map<String, dynamic> toJson() => {
    'enabled': enabled,
    'delay': delay,
    'interval': interval,
    'keep': keep,
    'readingMinutes': readingMinutes,
    'triggers': triggers.map((v) => v.name).toList(),
  };

  factory BackupTiming.read(Map<String, dynamic> data, BackupTiming fallback) {
    final names = data['triggers'];
    return fallback.copyWith(
      enabled: data['enabled'] as bool?,
      readingMinutes: readingIntervals.contains(data['readingMinutes'])
          ? data['readingMinutes'] as int
          : null,
      delay: changeDelays.contains(data['delay']) ? data['delay'] as int : null,
      interval: checkIntervals.contains(data['interval'])
          ? data['interval'] as int
          : null,
      keep: localVersionCounts.contains(data['keep'])
          ? data['keep'] as int
          : null,
      triggers: names is List
          ? BackupTrigger.values.where((v) => names.contains(v.name)).toSet()
          : null,
    );
  }
}

typedef TimingPreferences = SharedPreferences Function();

/// One clock per destination. Timers signal work to the session, which owns
/// the single writer. A tick while busy stays queued, never starts a second job.
class BackupSchedule {
  BackupSchedule(
    this._key,
    this.timing,
    this.wake, {
    this.preferences,
    this.clock = DateTime.now,
  });
  final String _key;
  final void Function() wake;
  final TimingPreferences? preferences;
  final DateTime Function() clock;
  BackupTiming timing;
  DateTime? lastSuccess, _dirty, _intervalBase, _consumed;
  Timer? _timer;
  bool _active = false, _running = false, _failed = false;
  bool _ready = false;
  bool get ready => _ready && _active && !_running;
  bool get active => _active;
  bool get pending => _dirty != null;

  void restore() {
    try {
      final text = preferences?.call().getString(_key);
      if (text == null) return;
      final data = jsonDecode(text) as Map<String, dynamic>;
      timing = BackupTiming.read(data, timing);
      DateTime? read(String key) {
        if (data[key] == null) return null;
        final value = DateTime.fromMillisecondsSinceEpoch(data[key]);
        return value.isAfter(clock()) ? clock() : value;
      }

      _dirty = read('changed');
      lastSuccess = read('success');
      _intervalBase = read('checked') ?? lastSuccess;
    } catch (_) {
      // Invalid timing preferences must never invalidate vault credentials.
    }
  }

  Future<void> _write() async {
    if (preferences == null) return;
    final first = _consumed ?? _dirty;
    final saved = await preferences!().setString(
      _key,
      jsonEncode({
        ...timing.toJson(),
        if (first != null) 'changed': first.millisecondsSinceEpoch,
        if (lastSuccess != null) 'success': lastSuccess!.millisecondsSinceEpoch,
        if (_intervalBase != null && timing.interval > 0)
          'checked': _intervalBase!.millisecondsSinceEpoch,
      }),
    );
    if (!saved) throw StateError('Cannot persist schedule');
  }

  void _checkpoint() {
    // Timing persistence is advisory. The actual library is already committed.
    unawaited(_write().catchError((Object _) {}));
  }

  Future<void> configure(BackupTiming value) async {
    final old = timing;
    final base = _intervalBase;
    timing = value;
    if (value.interval != old.interval || value.enabled != old.enabled) {
      _intervalBase = clock();
    }
    try {
      await _write();
    } catch (_) {
      timing = old;
      _intervalBase = base;
      rethrow;
    }
    _ready = false;
    _failed = false;
    _arm();
  }

  void activate(bool value) {
    value = value && timing.enabled;
    if (value == _active) return;
    _active = value;
    _ready = false;
    _failed = false;
    _intervalBase ??= lastSuccess ?? clock();
    _arm();
  }

  void changed() {
    if (!timing.enabled || timing.delay < 0 || !_active) return;
    if (_dirty != null && !_failed) return;
    _dirty ??= clock();
    _failed = false;
    _checkpoint();
    _arm();
  }

  void trigger(BackupTrigger event) {
    if (!_active) return;
    if (_running && _dirty == null && event == BackupTrigger.foreground) return;
    if (timing.triggers.contains(event)) {
      request();
    } else if (event == BackupTrigger.foreground) {
      // Re-evaluate wall time if the OS suspended the process.
      _arm();
    }
  }

  void request() {
    if (!_active || _ready) return;
    _timer?.cancel();
    _ready = true;
    scheduleMicrotask(wake);
  }

  DateTime? get next {
    if (!_active || _running) return null;
    if (_ready) return clock();
    DateTime? due;
    if (!_failed && timing.delay >= 0 && _dirty != null) {
      due = _dirty!.add(Duration(minutes: timing.delay));
    }
    if (timing.interval > 0) {
      final periodic = (_intervalBase ?? clock()).add(
        Duration(minutes: timing.interval),
      );
      if (due == null || periodic.isBefore(due)) due = periodic;
    }
    return due;
  }

  void _arm() {
    _timer?.cancel();
    if (_ready) return;
    final deadline = next;
    if (deadline != null) {
      final remaining = deadline.difference(clock());
      if (remaining > Duration.zero) {
        _timer = Timer(remaining, request);
      } else {
        request();
      }
    }
  }

  // Keep the old timestamp durable until success, even when a new turn comes
  // in while an earlier snapshot is being encrypted.
  void begin() {
    _timer?.cancel();
    _running = true;
    _ready = false;
    _consumed = _dirty;
    _dirty = null;
  }

  void finish(bool success) {
    _running = false;
    _intervalBase = clock();
    _failed = !success && _dirty == null;
    if (success) {
      lastSuccess = _intervalBase;
    } else {
      _dirty ??= _consumed;
    }
    _consumed = null;
    _checkpoint();
    _arm();
  }

  void dispose() {
    _active = _ready = false;
    _timer?.cancel();
  }
}
