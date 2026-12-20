import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:flutter/material.dart';

class IconAndText extends StatelessWidget {
  final Widget icon;
  final String text;
  final VoidCallback? onTap;
  final double? fontSize;
  final bool compact, secondary;

  const IconAndText({
    super.key,
    required this.icon,
    required this.text,
    this.onTap,
    this.fontSize,
    this.compact = false,
    this.secondary = false,
  });

  @override
  Widget build(BuildContext context) {
    final labels = Prefs().showActionLabels;
    final content = ConstrainedBox(
      constraints: BoxConstraints(
        minHeight: 48,
        minWidth: 48,
        maxWidth: compact ? 68 : 84,
      ),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            icon,
            if (labels) ...[
              const SizedBox(height: 3),
              Text(
                text,
                style: TextStyle(fontSize: fontSize ?? 12),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
                textAlign: TextAlign.center,
              ),
            ],
          ],
        ),
      ),
    );
    return Tooltip(
      message: text,
      excludeFromSemantics: true,
      child: Semantics(
        label: text,
        button: onTap != null,
        onTap: onTap,
        excludeSemantics: true,
        child: onTap == null
            ? content
            : Material(
                color: Colors.transparent,
                child: InkWell(
                  onTap: onTap,
                  borderRadius: BorderRadius.circular(8),
                  child: content,
                ),
              ),
      ),
    );
  }
}
