import 'package:anx_reader/models/reading_info.dart';
import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/models/book_style.dart';
import 'package:anx_reader/models/read_theme.dart';
import 'package:anx_reader/utils/js/convert_dart_color_to_js.dart';
import 'package:anx_reader/utils/webView/epub_webview_controller.dart';

Future<void> webviewInitialVariable(
  EpubWebViewController controller,
  String url,
  String cfi, {
  BookStyle? bookStyle,
  int? bookId,
  int? textIndent,
  String? textColor,
  String? fontName,
  String? fontPath,
  String? backgroundColor,
  bool? importing,
}) async {
  ReadTheme readTheme = Prefs().readTheme;
  bookStyle ??= Prefs().bookStyle;
  textColor ??= readTheme.textColor;
  final face = Prefs().readingFontFor(bookId);
  fontName ??= face.name;
  fontPath ??= face.readerPath;
  backgroundColor ??= readTheme.backgroundColor;
  importing ??= false;

  textColor = convertDartColorToJs(textColor);
  backgroundColor = convertDartColorToJs(backgroundColor);

  String replaceSingleQuote(String value) {
    return value.replaceAll("'", "\\'");
  }

  final script =
      '''
      const importing = $importing
      const url = '${replaceSingleQuote(url)}'
      let initialCfi = '${replaceSingleQuote(cfi)}'
      let style = {
          fontSize: ${bookStyle.fontSize},
          fontName: '${replaceSingleQuote(fontName)}',
          fontPath: '${replaceSingleQuote(fontPath)}',
          fontWeight: ${bookStyle.fontWeight},
          letterSpacing: ${bookStyle.letterSpacing},
          spacing: ${bookStyle.lineHeight},
          paragraphSpacing: ${bookStyle.paragraphSpacing},
          textIndent: ${bookStyle.indent},
          autoIndent: ${bookStyle.autoIndent},
          chineseTypography: ${Prefs().chineseTypography},
          useBookStyles: ${Prefs().useBookStyles},
          fontColor: '#$textColor',
          backgroundColor: '#$backgroundColor',
          topMargin: ${Prefs().readingInfo.header.reserve(bookStyle.topMargin)},
          bottomMargin: ${Prefs().readingInfo.footer.reserve(bookStyle.bottomMargin)},
          sideMargin: ${bookStyle.sideMargin},
          justify: true,
          hyphenate: true,
          pageTurnStyle: '${Prefs().pageTurnStyle.name}',
          maxColumnCount: ${bookStyle.maxColumnCount},
      }
      let readingRules = {
        convertChineseMode: '${Prefs().readingRules.convertChineseMode.name}',
      }

      window.loadBook()
  ''';

  await controller.execute(script);
}
