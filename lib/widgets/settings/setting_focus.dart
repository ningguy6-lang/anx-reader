import 'package:flutter/material.dart';

/// Only present on a route opened from search. Targets are local display
/// labels, never preference keys, user input or model-generated locations.
class SettingFocus extends InheritedWidget {
  const SettingFocus({super.key, required this.label, required super.child});

  final String label;

  static String? of(BuildContext context) =>
      context.dependOnInheritedWidgetOfExactType<SettingFocus>()?.label;

  static Widget mark(BuildContext context, String? label, Widget child) {
    if (label == null || label != of(context)) return child;
    return _Match(key: ValueKey('setting-match-$label'), child: child);
  }

  @override
  bool updateShouldNotify(SettingFocus oldWidget) => oldWidget.label != label;
}

/// The ordinary pages remain lazy. For a deep link, lay out even the rows
/// below the fold so that ensureVisible can locate the actual control.
Widget settingsList(
  BuildContext context, {
  required List<Widget> children,
  EdgeInsetsGeometry? padding,
  ScrollController? controller,
}) {
  if (SettingFocus.of(context) == null) {
    return ListView(
      controller: controller,
      padding: padding,
      children: children,
    );
  }
  return SingleChildScrollView(
    controller: controller,
    padding: padding,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: children,
    ),
  );
}

class _Match extends StatefulWidget {
  const _Match({required super.key, required this.child});
  final Widget child;

  @override
  State<_Match> createState() => _MatchState();
}

class _MatchState extends State<_Match> {
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) Scrollable.ensureVisible(context, alignment: 0.15);
    });
  }

  @override
  Widget build(BuildContext context) {
    final color = Theme.of(context).colorScheme.primary;
    return Material(
      color: color.withValues(alpha: 0.08),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(color: color.withValues(alpha: 0.55)),
      ),
      child: widget.child,
    );
  }
}
