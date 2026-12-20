import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/widgets/common/axis_flex.dart';
import 'package:anx_reader/widgets/voice/recording.dart';
import 'package:flutter/material.dart';
import 'package:iconsx_plus/iconsx_plus.dart';

class ReaderNoteMenu extends StatefulWidget {
  const ReaderNoteMenu({
    super.key,
    required this.initialText,
    required this.busy,
    required this.styleChanged,
    required this.decoration,
    required this.axis,
    required this.onChanged,
    required this.onSizeChanged,
    required this.onSave,
  });

  final String initialText;
  final bool busy, styleChanged;
  final BoxDecoration decoration;
  final Axis axis;
  final VoidCallback onChanged;
  final VoidCallback onSizeChanged;
  final Future<void> Function(String) onSave;

  @override
  State<ReaderNoteMenu> createState() => ReaderNoteMenuState();
}

class ReaderNoteMenuState extends State<ReaderNoteMenu> {
  late final textFieldController = TextEditingController(
    text: widget.initialText,
  );
  final FocusNode _noteFocusNode = FocusNode(debugLabel: 'reader_note');
  bool showSaveButton = false;

  @override
  void initState() {
    super.initState();
    _focusNoteField();
  }

  @override
  void didUpdateWidget(covariant ReaderNoteMenu oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!showSaveButton && oldWidget.initialText != widget.initialText) {
      textFieldController.text = widget.initialText;
    }
  }

  @override
  void dispose() {
    textFieldController.dispose();
    _noteFocusNode.dispose();
    super.dispose();
  }

  void _focusNoteField() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      // Hand keyboard to Flutter; CEF otherwise keeps GTK/CEF focus.
      ReaderScope.of(context)?.page?.releaseReaderFocusForChrome();
      _noteFocusNode.requestFocus();
    });
  }

  void _notifySizeChange() {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) {
        widget.onSizeChanged();
      }
    });
  }

  void _changed(String text) {
    widget.onChanged();
    setState(() => showSaveButton = text.trim() != widget.initialText);
    _notifySizeChange();
  }

  Future<void> saveNote() async {
    if (widget.busy || (!widget.styleChanged && !showSaveButton)) return;
    await widget.onSave(
      showSaveButton ? textFieldController.text.trim() : widget.initialText,
    );
  }

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: AnimatedSize(
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOut,
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: widget.axis == Axis.vertical ? double.infinity : 200,
            maxWidth: widget.axis == Axis.vertical ? 100 : double.infinity,
          ),
          child: Container(
            decoration: widget.decoration,
            padding: const EdgeInsets.all(8),
            child: AxisFlex(
              reverse: false,
              axis: widget.axis,
              children: [
                Expanded(
                  child: SingleChildScrollView(
                    // scrollDirection: widget.axis,
                    child: TextField(
                      controller: textFieldController,
                      focusNode: _noteFocusNode,
                      autofocus: true,
                      readOnly: widget.busy,
                      decoration: InputDecoration(
                        border: InputBorder.none,
                        hintText: L10n.of(context).contextMenuAddNoteTips,
                      ),
                      maxLines: widget.axis == Axis.vertical
                          ? double.maxFinite.toInt()
                          : 5,
                      minLines: 1,
                      onSubmitted: (String value) {
                        saveNote();
                      },
                      onChanged: _changed,
                    ),
                  ),
                ),
                if (!widget.busy)
                  DictationButton(
                    controller: textFieldController,
                    onChanged: (_) => _changed(textFieldController.text),
                  ),
                if (showSaveButton || widget.styleChanged)
                  IconButton(
                    icon: const Icon(EvaIcons.checkmark_circle_2_outline),
                    onPressed: widget.busy ? null : saveNote,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
