import 'package:anx_reader_ui/anx_ui.dart' as ui;
import 'package:anx_reader/widgets/common/reader_slider.dart';

import 'dart:async';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/book_player/epub_player.dart';
import 'package:flutter/material.dart';

class ProgressWidget extends StatefulWidget {
  final GlobalKey<EpubPlayerState> epubPlayerKey;
  final Function(bool) showOrHideAppBarAndBottomBar;

  const ProgressWidget({
    super.key,
    required this.epubPlayerKey,
    required this.showOrHideAppBarAndBottomBar,
  });

  @override
  State<ProgressWidget> createState() => _ProgressWidgetState();
}

class _ProgressWidgetState extends State<ProgressWidget> {
  Timer? _sliderTimer;
  double _readProgress = 0.0;

  @override
  void initState() {
    super.initState();
    _readProgress = widget.epubPlayerKey.currentState?.percentage ?? 0;
  }

  @override
  void dispose() {
    _sliderTimer?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final player = widget.epubPlayerKey.currentState;
    if (player == null) return const SizedBox.shrink();
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 16.0),
      child: Column(
        children: [
          const SizedBox(height: 10),
          Text(
            player.chapterTitle,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontFamily: Prefs().displayFont,
              fontWeight: FontWeight.bold,
            ),
          ),
          const Divider(),
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceAround,
            children: [
              IconButton(
                tooltip: L10n.of(context).pageTurnActionPrev,
                icon: const ui.AnxLineIcon(ui.AnxGlyph.back),
                onPressed: () {
                  setState(() {
                    player.prevChapter();
                  });
                },
              ),
              Expanded(
                child: ReaderSlider(
                  label: L10n.of(context).readingPageReadingInfoBookProgress,
                  format: (value) => '${(value * 100).toStringAsFixed(1)}%',
                  value: _readProgress,
                  onChanged: (value) {
                    setState(() {
                      _readProgress = value;
                    });
                    _sliderTimer?.cancel();
                    _sliderTimer = Timer(
                      const Duration(milliseconds: 100),
                      () async {
                        if (!mounted || !player.mounted) return;
                        await player.goToPercentage(value);
                        if (!mounted || !player.mounted) return;
                        _sliderTimer = Timer(
                          const Duration(milliseconds: 300),
                          () {
                            if (mounted) setState(() {});
                          },
                        );
                      },
                    );
                  },
                ),
              ),
              IconButton(
                tooltip: L10n.of(context).pageTurnActionNext,
                icon: const ui.AnxLineIcon(ui.AnxGlyph.forward),
                onPressed: () {
                  setState(() {
                    player.nextChapter();
                  });
                },
              ),
            ],
          ),
          Row(
            children: [
              ProgressDisplay(
                mainText: player.chapterCurrentPage.toString(),
                subText: L10n.of(context).readingPageCurrentPage,
              ),
              ProgressDisplay(
                mainText: player.chapterTotalPages.toString(),
                subText: L10n.of(context).readingPageChapterPages,
              ),
              ProgressDisplay(
                mainText: (player.percentage * 100).toStringAsFixed(2),
                subText: '%',
              ),
            ],
          ),
          const SizedBox(height: 10),
        ],
      ),
    );
  }
}

class ProgressDisplay extends StatelessWidget {
  const ProgressDisplay({
    super.key,
    required this.mainText,
    required this.subText,
  });

  final String mainText;
  final String subText;

  @override
  Widget build(BuildContext context) {
    return Expanded(
      child: Column(
        children: [
          Text(
            mainText,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 20,
              fontFamily: Prefs().displayFont,
              fontWeight: FontWeight.bold,
            ),
          ),
          Text(
            subText,
            textAlign: TextAlign.center,
            style: TextStyle(
              fontSize: 10,
              fontFamily: Prefs().displayFont,
              fontWeight: FontWeight.w300,
            ),
          ),
        ],
      ),
    );
  }
}
