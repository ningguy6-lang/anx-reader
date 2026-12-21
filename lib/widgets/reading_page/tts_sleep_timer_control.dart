import 'dart:async';

import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/service/tts/tts_sleep_timer.dart';
import 'package:flutter/material.dart';

Future<void> showTtsSleepTimer(
  BuildContext context,
  TtsSleepTimer timer,
) async {
  final l = L10n.of(context);
  final left = timer.remaining;
  var minutes = left == null ? 30 : (left.inSeconds / 60).ceil().clamp(1, 120);
  final result = await showDialog<int>(
    context: context,
    builder: (context) => StatefulBuilder(
      builder: (context, setState) => AlertDialog(
        title: Text(l.ttsSleepTimer),
        scrollable: true,
        content: SizedBox(
          width: 320,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Wrap(
                alignment: WrapAlignment.center,
                spacing: 8,
                children: [
                  for (final preset in [10, 15, 30, 45, 60, 90])
                    ChoiceChip(
                      label: Text(l.commonMinutesFull(preset)),
                      showCheckmark: false,
                      selected: preset == minutes,
                      onSelected: (_) => setState(() => minutes = preset),
                    ),
                ],
              ),
              const SizedBox(height: 16),
              Text(l.ttsStopAfter(minutes)),
              Slider(
                min: 1,
                max: 120,
                divisions: 119,
                value: minutes.toDouble(),
                label: l.commonMinutesFull(minutes),
                semanticFormatterCallback: (v) =>
                    l.commonMinutesFull(v.round()),
                onChanged: (value) => setState(() => minutes = value.round()),
              ),
            ],
          ),
        ),
        actions: [
          if (left != null)
            TextButton(
              onPressed: () => Navigator.pop(context, 0),
              child: Text(l.ttsCancelTimer),
            ),
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, minutes),
            child: Text(l.commonConfirm),
          ),
        ],
      ),
    ),
  );
  if (!context.mounted || result == null) return;
  timer.start(Duration(minutes: result));
}

class TtsSleepTimerControl extends StatelessWidget {
  const TtsSleepTimerControl({super.key, required this.timer});

  final TtsSleepTimer timer;

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    final color = Theme.of(context).colorScheme.primary;
    return ListenableBuilder(
      listenable: timer,
      builder: (context, _) {
        final active = timer.remaining != null;
        return Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12),
          child: Row(
            children: [
              Expanded(
                child: TextButton(
                  onPressed: () => showTtsSleepTimer(context, timer),
                  style: TextButton.styleFrom(
                    minimumSize: const Size(0, 48),
                    padding: const EdgeInsets.symmetric(horizontal: 8),
                  ),
                  child: Row(
                    children: [
                      Icon(active ? Icons.timer : Icons.timer_outlined),
                      const SizedBox(width: 10),
                      Expanded(child: Text(l.ttsSleepTimer)),
                      if (active)
                        _Countdown(timer: timer)
                      else ...[
                        Flexible(child: Text(l.ttsStopAfter(0))),
                        const Icon(Icons.chevron_right),
                      ],
                    ],
                  ),
                ),
              ),
              if (active)
                IconButton(
                  tooltip: l.ttsCancelTimer,
                  onPressed: timer.cancel,
                  icon: Icon(Icons.close, color: color),
                ),
            ],
          ),
        );
      },
    );
  }
}

// Only the visible label needs per-second updates. Playback has its own alarm.
class _Countdown extends StatefulWidget {
  const _Countdown({required this.timer});
  final TtsSleepTimer timer;

  @override
  State<_Countdown> createState() => _CountdownState();
}

class _CountdownState extends State<_Countdown> with WidgetsBindingObserver {
  Timer? _refresh;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _schedule();
  }

  void _schedule() {
    _refresh?.cancel();
    if (WidgetsBinding.instance.framesEnabled) {
      _refresh = Timer.periodic(
        const Duration(seconds: 1),
        (_) => setState(() {}),
      );
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _schedule();
    if (state == AppLifecycleState.resumed) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _refresh?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final left = widget.timer.remaining ?? Duration.zero;
    final seconds = (left.inMilliseconds / 1000).ceil();
    String digits(int n) => n.toString().padLeft(2, '0');
    return Text(
      [
        if (seconds >= 3600) digits(seconds ~/ 3600),
        digits(seconds ~/ 60 % 60),
        digits(seconds % 60),
      ].join(':'),
      textDirection: TextDirection.ltr,
      style: const TextStyle(fontFeatures: [FontFeature.tabularFigures()]),
    );
  }
}
