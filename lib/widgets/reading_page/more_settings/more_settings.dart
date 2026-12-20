import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/page/reader_handle.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/other_settings.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/reading_settings.dart';
import 'package:anx_reader/widgets/reading_page/more_settings/style_settings.dart';
import 'package:contentsize_tabbarview/contentsize_tabbarview.dart';
import 'package:flutter/material.dart';
import 'package:pointer_interceptor/pointer_interceptor.dart';

enum ReadingSettings { theme, style }

void showMoreSettings(BuildContext context, ReadingSettings settings) {
  ReaderScope.of(context)?.page?.showOrHideAppBarAndBottomBar(false);

  List<Tab> tabs = [
    Tab(text: L10n.of(context).readingPageReading),
    Tab(text: L10n.of(context).readingPageStyle),
    Tab(text: L10n.of(context).readingPageOther),
  ];

  List<Widget> children = [
    const ReadingMoreSettings(),
    const StyleSettings(),
    const OtherSettings(),
  ];

  TabController? tabController = TabController(
    length: tabs.length,
    vsync: Navigator.of(context),
    initialIndex: settings == ReadingSettings.theme ? 0 : 1,
  );

  showDialog<void>(
    context: context,
    builder: (context) {
      return Dialog(
        child: PointerInterceptor(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 600),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  controller: tabController,
                  tabs: tabs,
                ),
                const Divider(height: 0),
                Flexible(
                  child: ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: MediaQuery.sizeOf(context).height * 0.72,
                      maxWidth: MediaQuery.sizeOf(context).width * 0.94,
                    ),
                    child: SingleChildScrollView(
                      child: ContentSizeTabBarView(
                        animationDuration: const Duration(milliseconds: 600),
                        controller: tabController,
                        children: children,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      );
    },
  ).whenComplete(tabController.dispose);
}
