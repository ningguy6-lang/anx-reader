import 'package:anx_reader/utils/toast/common.dart';

import 'dart:math' as math;

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/constants/note_annotations.dart';
import 'package:anx_reader/widgets/context_menu/annotation_color_picker_dialog.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/widgets/common/axis_flex.dart';
import 'package:anx_reader/widgets/context_menu/excerpt_menu.dart';
import 'package:anx_reader/widgets/context_menu/reader_note_menu.dart';
import 'package:anx_reader/widgets/context_menu/search_menu.dart';
import 'package:anx_reader/widgets/context_menu/translation_menu.dart';
import 'package:flutter/material.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

import 'package:anx_reader/dao/book_note.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/models/book_note.dart';

Future<void> showContextMenu(
  BuildContext context,
  double left,
  double top,
  double right,
  double bottom,
  String annoContent,
  String annoCfi,
  int? annoId,
  bool footnote,
  Axis axis, {
  String? contextText,
  bool pdf = false,
  bool canAnnotate = true,
}) async {
  footnote = footnote || pdf || !canAnnotate;
  final handle = ReaderScope.of(context);
  if (handle == null) return;
  final stillHere = handle.capture();
  final playerKey = handle.player;
  if (playerKey == null) return;
  final generation = ++playerKey.selectionGeneration;
  bool active() =>
      context.mounted &&
      playerKey.mounted &&
      playerKey.selectionGeneration == generation &&
      stillHere() &&
      identical(handle.player, playerKey);
  final target = BookNote(
    id: annoId,
    bookId: playerKey.book.id,
    cfi: annoCfi,
    content: annoContent,
    chapter: playerKey.chapterTitle,
    type: Prefs().annotationType,
    color: Prefs().annotationColor,
    updateTime: DateTime.now(),
  );
  BookNote? existing;
  var isNewNote = false;
  if (!footnote) {
    try {
      existing = await bookNoteDao.resolve(target);
      if (!active()) return;
      if (existing == null && Prefs().autoMarkSelection) {
        existing = await bookNoteDao.commit(target, onlyIfMissing: true);
        VaultSession.device.schedule();
        if (!active()) return;
        playerKey.addAnnotation(existing);
        isNewNote = true;
      }
    } catch (_) {
      if (active()) AnxToast.show('批注读取或自动标注失败，请重新选择');
      return;
    }
  }
  if (!context.mounted || !active()) return;
  final renderBox =
      handle.playerKey.currentContext?.findRenderObject() as RenderBox?;
  final renderBoxSize = renderBox?.size;

  final mediaQuery = MediaQuery.of(context);
  final double screenHeight = renderBoxSize?.height ?? mediaQuery.size.height;
  final double screenWidth = renderBoxSize?.width ?? mediaQuery.size.width;
  final double keyboardInset = mediaQuery.viewInsets.bottom;

  final Offset localToGlobal =
      renderBox?.localToGlobal(Offset.zero) ?? Offset.zero;

  final viewportRect = Rect.fromLTWH(
    localToGlobal.dx,
    localToGlobal.dy,
    screenWidth,
    screenHeight,
  );

  final selectionRect = Rect.fromLTRB(
    localToGlobal.dx + left * screenWidth,
    localToGlobal.dy + top * screenHeight,
    localToGlobal.dx + right * screenWidth,
    localToGlobal.dy + bottom * screenHeight,
  );

  const double horizontalMargin = 16;
  const double verticalMargin = 16;
  const double gap = 12;

  final double maxMenuWidth = math.min(
    350,
    math.max(120, screenWidth - horizontalMargin * 2),
  );
  final double effectiveHeight = math.max(0, screenHeight - keyboardInset);
  final double maxHeightCandidate = effectiveHeight - verticalMargin * 2;
  final double rawMaxHeight = math.min(
    footnote ? 350 : 550,
    math.max(200, maxHeightCandidate),
  );
  final double maxMenuHeight = math.max(
    0,
    math.min(rawMaxHeight, maxHeightCandidate),
  );

  final menuConstraints = BoxConstraints(
    maxWidth: maxMenuWidth,
    maxHeight: maxMenuHeight,
  );

  playerKey.removeOverlay();
  playerKey.selectedExcerpt = annoContent;

  void onClose() {
    playerKey.webViewController.execute('clearSelection()');
    playerKey.removeOverlay();
    playerKey.restoreReaderFocus();
  }

  final decoration = BoxDecoration(
    color: Prefs().eInkMode
        ? Colors.white
        : Theme.of(context).colorScheme.secondaryContainer,
    borderRadius: BorderRadius.circular(10),
    boxShadow: [
      if (!Prefs().eInkMode)
        BoxShadow(
          color: Colors.black.withOpacity(0.1),
          spreadRadius: 5,
          blurRadius: 7,
          offset: const Offset(0, 3),
        ),
      if (Prefs().eInkMode)
        const BoxShadow(color: Colors.black, spreadRadius: 1, blurRadius: 0),
    ],
  );

  playerKey.contextMenuEntry = OverlayEntry(
    builder: (context) {
      return ReaderScope(
        handle: handle,
        child: ReaderSelectionMenu(
          axis: axis,
          selectionRect: selectionRect,
          viewportRect: viewportRect,
          annoContent: annoContent,
          annoCfi: annoCfi,
          note: existing ?? target,
          footnote: footnote,
          pdf: pdf,
          contextText: contextText,
          decoration: decoration,
          onClose: onClose,
          menuConstraints: menuConstraints,
          notes: bookNoteDao,
          showTranslationDefault: !isNewNote && Prefs().autoTranslateSelection,
          horizontalMargin: horizontalMargin,
          verticalMargin: verticalMargin,
          gap: gap,
          initialBottomInset: keyboardInset,
        ),
      );
    },
  );

  Overlay.of(context).insert(playerKey.contextMenuEntry!);
}

class _MenuPlacement {
  const _MenuPlacement({required this.offset, required this.shouldReverse});

  final Offset offset;
  final bool shouldReverse;
}

double _clampWithin(double value, double min, double max) {
  if (min > max) {
    return min;
  }
  return value.clamp(min, max);
}

_MenuPlacement _resolveMenuPlacement({
  required Axis axis,
  required Rect selectionRect,
  required Rect viewportRect,
  required Size menuSize,
  required double horizontalMargin,
  required double verticalMargin,
  required double gap,
  required double bottomInset,
}) {
  final double menuWidth = menuSize.width;
  final double menuHeight = menuSize.height;

  final double clampedViewportBottom = math.max(
    viewportRect.top,
    viewportRect.bottom - bottomInset,
  );

  if (axis == Axis.horizontal) {
    final double spaceAbove = selectionRect.top - viewportRect.top;
    final double spaceBelow = clampedViewportBottom - selectionRect.bottom;
    final bool placeBelow =
        (spaceBelow >= menuHeight + gap) || (spaceBelow >= spaceAbove);

    final double minTop = viewportRect.top + verticalMargin;
    final double maxTop = clampedViewportBottom - menuHeight - verticalMargin;
    double desiredTop = placeBelow
        ? selectionRect.bottom + gap
        : selectionRect.top - menuHeight - gap;
    desiredTop = _clampWithin(desiredTop, minTop, maxTop);

    final double minLeft = viewportRect.left + horizontalMargin;
    final double maxLeft = viewportRect.right - menuWidth - horizontalMargin;
    double desiredLeft = selectionRect.center.dx - menuWidth / 2;
    desiredLeft = _clampWithin(desiredLeft, minLeft, maxLeft);

    return _MenuPlacement(
      offset: Offset(desiredLeft, desiredTop),
      shouldReverse: !placeBelow,
    );
  }

  final double spaceLeft = selectionRect.left - viewportRect.left;
  final double spaceRight = viewportRect.right - selectionRect.right;
  final bool placeRight =
      (spaceRight >= menuWidth + gap) || (spaceRight >= spaceLeft);

  final double minLeft = viewportRect.left + horizontalMargin;
  final double maxLeft = viewportRect.right - menuWidth - horizontalMargin;
  double desiredLeft = placeRight
      ? selectionRect.right + gap
      : selectionRect.left - menuWidth - gap;
  desiredLeft = _clampWithin(desiredLeft, minLeft, maxLeft);

  final double minTop = viewportRect.top + verticalMargin;
  final double maxTop = clampedViewportBottom - menuHeight - verticalMargin;
  double desiredTop = selectionRect.center.dy - menuHeight / 2;
  desiredTop = _clampWithin(desiredTop, minTop, maxTop);

  return _MenuPlacement(
    offset: Offset(desiredLeft, desiredTop),
    shouldReverse: !placeRight,
  );
}

class ReaderSelectionMenu extends StatefulWidget {
  const ReaderSelectionMenu({
    super.key,
    required this.axis,
    required this.selectionRect,
    required this.viewportRect,
    required this.annoContent,
    required this.annoCfi,
    required this.note,
    required this.footnote,
    this.pdf = false,
    this.contextText,
    required this.decoration,
    required this.onClose,
    required this.menuConstraints,
    required this.notes,
    required this.showTranslationDefault,
    required this.horizontalMargin,
    required this.verticalMargin,
    required this.gap,
    required this.initialBottomInset,
  });

  final Axis axis;
  final Rect selectionRect;
  final Rect viewportRect;
  final String annoContent;
  final String annoCfi;
  final BookNote note;
  final bool footnote, pdf;
  final String? contextText;
  final BoxDecoration decoration;
  final VoidCallback onClose;
  final BoxConstraints menuConstraints;
  final BookNoteDao notes;
  final bool showTranslationDefault;
  final double horizontalMargin;
  final double verticalMargin;
  final double gap;
  final double initialBottomInset;

  @override
  State<ReaderSelectionMenu> createState() => _ReaderSelectionMenuState();
}

class _ReaderSelectionMenuState extends State<ReaderSelectionMenu>
    with WidgetsBindingObserver {
  final GlobalKey _menuKey = GlobalKey();

  late Offset _position;
  late bool _reverse;
  late bool _showTranslationMenu;
  bool _showReaderNoteMenu = false;
  bool _showSearchMenu = false;
  String _searchQuery = '';
  bool _waitingForFirstMeasurement = true;
  late BoxConstraints _menuConstraints;
  late double _bottomInset;
  late BookNote _note;
  String? _color, _type;
  bool _editing = false;
  bool _busy = false;
  bool _failed = false;

  ReaderHandle? _reader;
  bool _pickingColor = false;
  late final bool Function() _currentSelection;

  @override
  void initState() {
    super.initState();
    _reader = ReaderScope.of(context);
    final active = _reader?.capture();
    final player = _reader?.player;
    final generation = player?.selectionGeneration;
    final selected = widget.note;
    _currentSelection = () =>
        mounted &&
        (active?.call() ?? true) &&
        identical(_reader?.player, player) &&
        generation == player?.selectionGeneration &&
        selected.bookId == widget.note.bookId &&
        selected.cfi == widget.note.cfi &&
        selected.id == widget.note.id;
    WidgetsBinding.instance.addObserver(this);
    final initial = _resolveMenuPlacement(
      axis: widget.axis,
      selectionRect: widget.selectionRect,
      viewportRect: widget.viewportRect,
      menuSize: widget.menuConstraints.biggest,
      horizontalMargin: widget.horizontalMargin,
      verticalMargin: widget.verticalMargin,
      gap: widget.gap,
      bottomInset: widget.initialBottomInset,
    );
    _position = initial.offset;
    _reverse = initial.shouldReverse;
    _showTranslationMenu = widget.showTranslationDefault;
    _note = widget.note;
    _showReaderNoteMenu =
        !widget.footnote && (_note.readerNote?.isNotEmpty ?? false);
    if (_showReaderNoteMenu) {
      _reader?.player?.setSelectionClearLocked(true);
    }
    _bottomInset = widget.initialBottomInset;
    _menuConstraints = _buildConstraints(widget.initialBottomInset);
    _scheduleRecalculate();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    if (_currentSelection()) _reader?.player?.setSelectionClearLocked(false);
    super.dispose();
  }

  BoxConstraints _buildConstraints(double bottomInset) {
    final original = widget.menuConstraints;
    final double availableHeight = math.max(
      0,
      widget.viewportRect.height - bottomInset - widget.verticalMargin * 2,
    );

    double maxHeight;
    if (original.hasBoundedHeight) {
      maxHeight = math.min(original.maxHeight, availableHeight);
    } else {
      maxHeight = availableHeight;
    }
    maxHeight = math.max(0, maxHeight);

    final double minHeight = math.min(original.minHeight, maxHeight);

    return BoxConstraints(
      minWidth: original.minWidth,
      maxWidth: original.maxWidth,
      minHeight: minHeight,
      maxHeight: maxHeight,
    );
  }

  void _scheduleRecalculate({Duration delay = Duration.zero}) {
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      if (delay == Duration.zero) {
        _updatePlacement();
      } else {
        Future.delayed(delay, () {
          if (!mounted) return;
          _updatePlacement();
        });
      }
    });
  }

  @override
  void didChangeMetrics() {
    if (!mounted) return;
    _scheduleRecalculate();
  }

  void _updatePlacement() {
    final renderBox = _menuKey.currentContext?.findRenderObject() as RenderBox?;
    final double currentBottomInset = MediaQuery.of(context).viewInsets.bottom;
    final newConstraints = _buildConstraints(currentBottomInset);

    if (renderBox == null) {
      final bool needsStateUpdate =
          (_bottomInset - currentBottomInset).abs() > 0.5 ||
          _menuConstraints.maxHeight != newConstraints.maxHeight;

      if (needsStateUpdate) {
        setState(() {
          _bottomInset = currentBottomInset;
          _menuConstraints = newConstraints;
        });
      }
      return;
    }

    final size = renderBox.size;
    final placement = _resolveMenuPlacement(
      axis: widget.axis,
      selectionRect: widget.selectionRect,
      viewportRect: widget.viewportRect,
      menuSize: size,
      horizontalMargin: widget.horizontalMargin,
      verticalMargin: widget.verticalMargin,
      gap: widget.gap,
      bottomInset: currentBottomInset,
    );

    final bool positionChanged =
        (_position.dx - placement.offset.dx).abs() > 0.5 ||
        (_position.dy - placement.offset.dy).abs() > 0.5;

    final bool bottomInsetChanged =
        (_bottomInset - currentBottomInset).abs() > 0.5;

    final bool constraintsChanged =
        _menuConstraints.maxHeight != newConstraints.maxHeight;

    final bool shouldUpdate =
        _waitingForFirstMeasurement ||
        positionChanged ||
        _reverse != placement.shouldReverse ||
        bottomInsetChanged ||
        constraintsChanged;

    if (shouldUpdate) {
      setState(() {
        _position = placement.offset;
        _reverse = placement.shouldReverse;
        _bottomInset = currentBottomInset;
        _menuConstraints = newConstraints;
        _waitingForFirstMeasurement = false;
      });
    }
  }

  void _toggleTranslationMenu() {
    setState(() {
      _showTranslationMenu = !_showTranslationMenu;
      if (_showTranslationMenu && _showSearchMenu) {
        _showSearchMenu = false;
        _reader?.player?.setSelectionClearLocked(_showReaderNoteMenu);
      }
    });
    _scheduleRecalculate();
  }

  void _toggleReaderNoteMenu({bool? show}) {
    final target = show ?? !_showReaderNoteMenu;
    _reader?.player?.setSelectionClearLocked(target);
    setState(() {
      _showReaderNoteMenu = target;
    });
    _scheduleRecalculate(
      delay: _showReaderNoteMenu
          ? const Duration(milliseconds: 300)
          : Duration.zero,
    );
  }

  void _toggleSearchMenu({bool? show, String? query}) {
    final target = show ?? !_showSearchMenu;
    _reader?.player?.setSelectionClearLocked(target);
    setState(() {
      _showSearchMenu = target;
      if (target) _showTranslationMenu = false;
      if (query != null) _searchQuery = query;
    });
    _scheduleRecalculate(
      delay: _showSearchMenu
          ? const Duration(milliseconds: 300)
          : Duration.zero,
    );
  }

  Future<void> _pickColor() async {
    if (_pickingColor || _busy || !_currentSelection()) return;
    final player = _reader?.player;
    final generation = player?.selectionGeneration;
    player?.setSelectionClearLocked(true);
    setState(() => _pickingColor = true);
    try {
      final result = await showAnnotationColorPickerDialog(
        context: context,
        initialColor: annotationHexToColor(_color ?? _note.color),
      );
      if (result == null || !_currentSelection()) return;
      if (result.saveAsPreset) Prefs().addAnnotationColor(result.hexColor);
      await _commit(color: result.hexColor);
    } finally {
      if (_currentSelection()) {
        player?.setSelectionClearLocked(
          _showReaderNoteMenu || _showSearchMenu,
          keepOverlay: true,
        );
        setState(() => _pickingColor = false);
        _scheduleRecalculate();
      } else if (player != null &&
          player.mounted &&
          player.selectionGeneration == generation) {
        // A nested reader may have deactivated this selection without
        // replacing its overlay. Never clear a newer selection.
        player.removeOverlay();
      }
    }
  }

  Future<void> _commit({
    String? color,
    String? type,
    String? thought,
    bool delete = false,
  }) async {
    if (_busy || !_currentSelection()) return;
    if (_editing && thought == null && !delete) {
      setState(() {
        _color = color ?? _color;
        _type = type ?? _type;
      });
      return;
    }
    setState(() {
      _busy = true;
      _failed = false;
    });
    final player = _reader?.player;
    try {
      if (delete) {
        await widget.notes.deleteBookNoteById(_note.id!, expected: _note);
        VaultSession.device.schedule();
        if (!_currentSelection()) return;
        player?.removeAnnotation(_note.cfi);
      } else {
        final saved = await widget.notes.commit(
          _note,
          color: color ?? _color,
          type: type ?? _type,
          thought: thought == _note.readerNote ? null : thought,
        );
        VaultSession.device.schedule();
        if (!_currentSelection()) return;
        _note = saved;
        if (color != null || _color != null) {
          Prefs().annotationColor = saved.color;
        }
        if (type != null || _type != null) Prefs().annotationType = saved.type;
        player?.addAnnotation(saved);
      }
      if (delete || thought != null || color != null) widget.onClose();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _handleReaderNoteSizeChanged() {
    _scheduleRecalculate();
  }

  @override
  Widget build(BuildContext context) {
    return Positioned(
      left: _position.dx,
      top: _position.dy,
      child: Offstage(
        offstage: _pickingColor,
        child: PointerInterceptor(
          child: Stack(
            children: [
              GestureDetector(
                onTap: _busy ? null : widget.onClose,
                child: IgnorePointer(
                  ignoring: _waitingForFirstMeasurement || _busy,
                  child: Opacity(
                    opacity: _waitingForFirstMeasurement ? 0 : 1,
                    child: Container(
                      key: _menuKey,
                      color: Colors.transparent,
                      constraints: _menuConstraints,
                      child: AxisFlex(
                        axis: flipAxis(widget.axis),
                        reverse: _reverse,
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          AxisFlex(
                            key: const ValueKey('selection-actions'),
                            axis: flipAxis(widget.axis),
                            reverse: _reverse,
                            children: [
                              AxisFlex(
                                axis: widget.axis,
                                children: [
                                  ExcerptMenu(
                                    annoCfi: widget.annoCfi,
                                    annoContent: widget.annoContent,
                                    type: _type ?? _note.type,
                                    color: _color ?? _note.color,
                                    onDelete: _note.id == null
                                        ? null
                                        : () => _commit(delete: true),
                                    onType: (type) => _commit(type: type),
                                    onColor: (color) => _commit(color: color),
                                    onPickColor: _pickColor,
                                    onClose: widget.onClose,
                                    footnote: widget.footnote,
                                    pdf: widget.pdf,
                                    decoration: widget.decoration,
                                    toggleTranslationMenu:
                                        _toggleTranslationMenu,

                                    toggleSearchMenu: _toggleSearchMenu,
                                    onEdit: () {
                                      _editing = true;
                                      _toggleReaderNoteMenu(show: true);
                                    },
                                    axis: widget.axis,
                                    reverse: _reverse,
                                  ),
                                ],
                              ),
                            ],
                          ),
                          if (_failed)
                            Material(
                              color: Theme.of(context)
                                  .colorScheme
                                  .errorContainer,
                              child: const Padding(
                                padding: EdgeInsets.all(6),
                                child: Text('批注未保存，请检查存储空间或重新加载最新笔记。'),
                              ),
                            ),
                          if (_showReaderNoteMenu) ...[
                            const SizedBox.square(dimension: 10),
                            AxisFlex(
                              axis: widget.axis,
                              children: [
                                ReaderNoteMenu(
                                  initialText: _note.readerNote ?? '',
                                  busy: _busy,
                                  styleChanged: _type != null || _color != null,
                                  onChanged: () => _editing = true,
                                  decoration: widget.decoration,
                                  axis: widget.axis,

                                  onSizeChanged: _handleReaderNoteSizeChanged,
                                  onSave: (text) => _commit(thought: text),
                                ),
                              ],
                            ),
                          ],
                          if (_showTranslationMenu) ...[
                            const SizedBox.square(dimension: 10),
                            Flexible(
                              key: const ValueKey(
                                'selection-translation-panel',
                              ),
                              child: TranslationMenu(
                                content: widget.annoContent,
                                decoration: widget.decoration,
                                axis: widget.axis,
                                contextText: widget.contextText,
                                onModalChanged: (open) {
                                  _reader?.player?.setSelectionClearLocked(
                                    open || _showReaderNoteMenu,
                                    keepOverlay: true,
                                  );
                                },
                              ),
                            ),
                          ],
                          if (_showSearchMenu) ...[
                            const SizedBox.square(dimension: 10),
                            AxisFlex(
                              axis: widget.axis,
                              children: [
                                SearchMenu(
                                  query: _searchQuery,
                                  decoration: widget.decoration,
                                  axis: widget.axis,
                                ),
                              ],
                            ),
                          ],
                        ],
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
