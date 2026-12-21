import 'dart:async';

import 'package:flutter/foundation.dart';

/// One deadline per narration session. The controls can come and go without
/// changing it, and a delayed UI refresh never extends playback.
class TtsSleepTimer extends ChangeNotifier {
  TtsSleepTimer(this._stop, {DateTime Function()? now})
    : _now = now ?? DateTime.now;

  final Future<void> Function() _stop;
  final DateTime Function() _now;
  DateTime? _deadline;
  Timer? _alarm;

  Duration? get remaining {
    final left = _deadline?.difference(_now());
    return left != null && left.isNegative ? Duration.zero : left;
  }

  void start(Duration duration) {
    if (duration <= Duration.zero) return cancel();
    _alarm?.cancel();
    _deadline = _now().add(duration);
    _alarm = Timer(duration, _expire);
    notifyListeners();
  }

  void cancel() {
    if (_deadline == null) return;
    _alarm?.cancel();
    _alarm = null;
    _deadline = null;
    notifyListeners();
  }

  // Check before resuming or advancing in case the OS suspended timers.
  bool expireIfDue() {
    if (remaining != Duration.zero) return false;
    _expire();
    return true;
  }

  void _expire() {
    cancel();
    unawaited(_stop());
  }

  @override
  void dispose() {
    _alarm?.cancel();
    super.dispose();
  }
}
