import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

class ShelfMenu extends StatelessWidget {
  const ShelfMenu({
    super.key,
    required this.onMenu,
    required this.open,
    required this.child,
    this.onHold,
  });
  final ValueChanged<Offset> onMenu;
  final VoidCallback open;
  final VoidCallback? onHold;
  final Widget child;

  @override
  Widget build(BuildContext context) {
    void menu() {
      final box = context.findRenderObject() as RenderBox;
      onMenu(box.localToGlobal(box.size.center(Offset.zero)));
    }

    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.contextMenu): menu,
        const SingleActivator(LogicalKeyboardKey.f10, shift: true): menu,
      },
      child: Material(
        type: MaterialType.transparency,
        child: InkWell(
          borderRadius: BorderRadius.circular(8),
          onTap: open,
          onLongPress: onHold ?? menu,
          onSecondaryTapDown: (d) => onMenu(d.globalPosition),
          child: child,
        ),
      ),
    );
  }
}

RelativeRect shelfMenuPosition(BuildContext context, Offset point) {
  final overlay = Overlay.of(context).context.findRenderObject()! as RenderBox;
  return RelativeRect.fromSize(
    overlay.globalToLocal(point) & Size.zero,
    overlay.size,
  );
}
