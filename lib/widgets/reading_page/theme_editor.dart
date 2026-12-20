import 'package:flutter/material.dart';
import 'package:flutter_colorpicker/flutter_colorpicker.dart';

import '../../dao/theme.dart';
import '../../models/read_theme.dart';
import '../../l10n/generated/L10n.dart';

typedef ThemeResult = ({ReadTheme theme, bool deleted});

class ThemeEditor extends StatefulWidget {
  const ThemeEditor(this.initial, {super.key, this.dao});
  final ReadTheme? initial;
  final ThemeDao? dao;
  @override
  State<ThemeEditor> createState() => _ThemeEditorState();
}

class _ThemeEditorState extends State<ThemeEditor> {
  late final draft = widget.initial == null
      ? ReadTheme(
          backgroundColor: 'ff121212',
          textColor: 'ffcccccc',
          backgroundImagePath: '',
        )
      : ReadTheme.fromJson(widget.initial!.toJson());
  bool busy = false, failed = false;
  Color color(String value) => Color(int.parse(value, radix: 16));

  Future<void> pick(bool background) async {
    final l = L10n.of(context);
    var selected = color(background ? draft.backgroundColor : draft.textColor);
    final value = await showDialog<String>(
      context: context,
      builder: (c) => AlertDialog(
        scrollable: true,
        content: ColorPicker(
          pickerColor: selected,
          hexInputBar: true,
          pickerAreaHeightPercent: .8,
          onColorChanged: (color) => selected = color,
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(
              c,
              selected.toARGB32().toRadixString(16).padLeft(8, '0'),
            ),
            child: Text(l.commonConfirm),
          ),
        ],
      ),
    );
    if (!mounted || value == null) return;
    setState(() {
      if (background) {
        draft.backgroundColor = value;
      } else {
        draft.textColor = value;
      }
    });
  }

  Future<void> commit(bool remove) async {
    if (busy) return;
    final l = L10n.of(context);
    if (remove) {
      final confirmed = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: Text(l.themeRemove),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: Text(l.commonCancel),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: Text(l.commonDelete),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    setState(() {
      busy = true;
      failed = false;
    });
    final dao = widget.dao ?? themeDao;
    try {
      if (remove) {
        await dao.deleteTheme(draft.id!);
      } else if (draft.id == null) {
        draft.id = await dao.insertTheme(draft);
      } else {
        await dao.updateTheme(draft);
      }
      if (mounted) {
        Navigator.pop<ThemeResult>(context, (theme: draft, deleted: remove));
      }
    } catch (_) {
      if (mounted) {
        setState(() {
          failed = true;
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final l = L10n.of(context);
    return PopScope(
      canPop: !busy,
      child: AlertDialog(
        scrollable: true,
        title: Text(
          widget.initial == null ? l.themeNew : l.settingsAppearanceTheme,
        ),
        content: SizedBox(
          width: 360,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Container(
                alignment: Alignment.center,
                padding: const EdgeInsets.all(20),
                decoration: BoxDecoration(
                  color: color(draft.backgroundColor),
                  borderRadius: BorderRadius.circular(14),
                ),
                child: Text(
                  'Aa · ${l.readingPageReading}',
                  style: TextStyle(color: color(draft.textColor), fontSize: 23),
                ),
              ),
              for (final background in [true, false])
                ListTile(
                  contentPadding: EdgeInsets.zero,
                  leading: CircleAvatar(
                    backgroundColor: color(
                      background ? draft.backgroundColor : draft.textColor,
                    ),
                  ),
                  title: Text(background ? l.themeBackground : l.themeText),
                  trailing: const Icon(Icons.colorize),
                  onTap: busy ? null : () => pick(background),
                ),
              if (failed)
                Text(
                  l.commonError,
                  style: TextStyle(color: Theme.of(context).colorScheme.error),
                ),
            ],
          ),
        ),
        actions: [
          if ((draft.id ?? 0) > 2)
            TextButton(
              onPressed: busy ? null : () => commit(true),
              child: Text(
                l.commonDelete,
                style: TextStyle(color: Theme.of(context).colorScheme.error),
              ),
            ),
          TextButton(
            onPressed: busy ? null : () => Navigator.pop(context),
            child: Text(l.commonCancel),
          ),
          FilledButton(
            onPressed: busy ? null : () => commit(false),
            child: Text(l.commonSave),
          ),
        ],
      ),
    );
  }
}
