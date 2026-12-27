part of 'shared_preference_provider.dart';

mixin _AppearancePreferences on _PreferencesBase {
  Color get themeColor {
    int colorValue = prefs.getInt('themeColor') ?? Colors.blue.value;
    return Color(colorValue);
  }

  Future<void> saveThemeToPrefs(int colorValue) async {
    await prefs.setInt('themeColor', colorValue);
    notifyListeners();
  }

  Locale? get locale {
    String? localeCode = prefs.getString('locale');
    if (localeCode == null || localeCode == 'System') return null;
    if (localeCode.contains('-')) {
      List<String> codes = localeCode.split('-');
      return Locale(codes[0], codes[1]);
    }
    return Locale(localeCode);
  }

  Future<void> saveLocaleToPrefs(String localeCode) async {
    await prefs.setString('locale', localeCode);
    notifyListeners();
  }

  ThemeMode get themeMode {
    String themeMode = prefs.getString('themeMode') ?? 'system';
    switch (themeMode) {
      case 'dark':
        return ThemeMode.dark;
      case 'light':
        return ThemeMode.light;
      default:
        return ThemeMode.system;
    }
  }

  Future<void> saveThemeModeToPrefs(String themeMode) async {
    await prefs.setString('themeMode', themeMode);
    notifyListeners();
  }

  Future<void> saveBookStyleToPrefs(BookStyle bookStyle) async {
    await prefs.setString('readStyle', bookStyle.toJson());
    notifyListeners();
  }

  BookStyle get bookStyle {
    String? bookStyleJson = prefs.getString('readStyle');
    if (bookStyleJson == null) return BookStyle();
    try {
      return BookStyle.fromJson(bookStyleJson);
    } catch (_) {
      return BookStyle();
    }
  }

  void removeBookStyle() {
    prefs.remove('readStyle');
    notifyListeners();
  }

  Future<bool> saveReadThemeToPrefs(ReadTheme t) =>
      _storeText('readTheme', t.toJson());

  ReadTheme get readTheme {
    String? readThemeJson = prefs.getString('readTheme');
    if (readThemeJson == null) {
      return ReadTheme(
        backgroundColor: 'FFFBFBF3',
        textColor: 'FF343434',
        backgroundImagePath: '',
      );
    }
    try {
      return ReadTheme.fromJson(readThemeJson);
    } catch (_) {
      return ReadTheme.builtin(1);
    }
  }

  set pageTurnStyle(PageTurn style) {
    prefs.setString('pageTurnStyle', style.name);
    notifyListeners();
  }

  PageTurn get pageTurnStyle {
    final style = prefs.get('pageTurnStyle');
    return PageTurn.values.firstWhere(
      (element) => element.name == style,
      orElse: () => PageTurn.slide,
    );
  }

  final readingFontRevision = ValueNotifier(0);
  static const _bookFontPrefix = 'readingFont.book.';

  FontModel? _storedFont(String key, {bool checkFile = true}) {
    try {
      final raw = prefs.getString(key);
      if (raw == null) return null;
      final face = FontModel.fromJson(raw);
      return !checkFile || FontLibrary.available(face) ? face : null;
    } catch (_) {
      return null;
    }
  }

  FontModel get font => _storedFont('font') ?? FontModel.automatic;
  FontModel? bookFont(int bookId) => _storedFont('$_bookFontPrefix$bookId');
  FontModel readingFontFor(int? bookId) =>
      (bookId == null ? null : bookFont(bookId)) ?? font;

  FontModel? _appFont;
  FontModel? get appFont => _appFont;
  String get displayFont => _appFont?.name ?? 'SourceHanSerif';

  Future<void> restoreAppFont() async {
    final face = _storedFont('appFont');
    _appFont = null;
    if (face != null && face.isLocal) {
      try {
        await FontLibrary.load(face);
        _appFont = face;
      } catch (_) {
        // A missing or unreadable font cannot prevent application startup.
      }
    }
    notifyListeners();
  }

  Future<void> setFontFor(
    FontScope scope,
    FontModel? face, {
    int? bookId,
  }) async {
    final key = switch (scope) {
      FontScope.reading => 'font',
      FontScope.book when bookId != null && bookId > 0 =>
        '$_bookFontPrefix$bookId',
      FontScope.book => throw ArgumentError('请选择一本书'),
      FontScope.app => 'appFont',
    };
    if (face != null && !FontLibrary.available(face)) {
      throw StateError('找不到字体文件');
    }
    if (scope == FontScope.app) {
      if (face != null && face.isLocal) {
        await FontLibrary.load(face);
      } else {
        face = null;
      }
    }
    final saved = face == null
        ? await prefs.remove(key)
        : await prefs.setString(key, face.toJson());
    if (!saved) throw StateError('无法保存字体设置');
    if (scope == FontScope.app) {
      _appFont = face;
    } else {
      readingFontRevision.value++;
    }
    notifyListeners();
  }

  Future<void> forgetFont(String filename) async {
    for (final key in prefs.getKeys()) {
      if (key != 'font' &&
          key != 'appFont' &&
          key != 'excerptShareFont' &&
          !key.startsWith(_bookFontPrefix)) {
        continue;
      }
      if (_storedFont(key, checkFile: false)?.path == filename) {
        await prefs.remove(key);
      }
    }
    if (_appFont?.path == filename) _appFont = null;
    readingFontRevision.value++;
    notifyListeners();
  }

  set trueDarkMode(bool status) {
    prefs.setBool('trueDarkMode', status);
    notifyListeners();
  }

  bool get trueDarkMode {
    return prefs.getBool('trueDarkMode') ?? false;
  }

  /// Liquid Glass is the default. E-ink overrides the rendered material
  /// without overwriting the user's preference.
  bool get componentHighMaterial =>
      prefs.getBool('componentHighMaterial') ?? true;

  set componentHighMaterial(bool value) {
    prefs.setBool('componentHighMaterial', value);
    notifyListeners();
  }

  bool get componentMotion => prefs.getBool('componentMotion') ?? true;

  set componentMotion(bool value) {
    prefs.setBool('componentMotion', value);
    notifyListeners();
  }

  double get componentRadius =>
      (prefs.getDouble('componentRadius') ?? 20).clamp(0, 32).toDouble();

  set componentRadius(double value) {
    prefs.setDouble('componentRadius', value.clamp(0, 32).toDouble());
    notifyListeners();
  }

  double get componentIconStrokeWidth => AnxIconStrokeTheme.normalize(
    prefs.getDouble('componentIconStrokeWidth') ??
        AnxIconStrokeTheme.defaultWidth,
  );

  set componentIconStrokeWidth(double value) {
    final width = AnxIconStrokeTheme.normalize(value);
    if (componentIconStrokeWidth == width) return;
    prefs.setDouble('componentIconStrokeWidth', width);
    notifyListeners();
  }

  set eInkMode(bool status) {
    prefs.setBool('eInkMode', status);
    notifyListeners();
  }

  ThemeMode get effectiveThemeMode => eInkMode ? ThemeMode.light : themeMode;
  bool get animateBooks => !eInkMode && componentMotion && openBookAnimation;
  bool get tapTurnsPage => prefs.getBool('tapTurnsPage') ?? true;
  set tapTurnsPage(bool value) {
    prefs.setBool('tapTurnsPage', value);
    notifyListeners();
  }

  bool get wheelTurnsPage => prefs.getBool('wheelTurnsPage') ?? true;
  set wheelTurnsPage(bool value) {
    prefs.setBool('wheelTurnsPage', value);
    notifyListeners();
  }

  bool get eInkMode {
    return prefs.getBool('eInkMode') ?? false;
  }

  ReadTheme resolveTheme(List<ReadTheme> themes) {
    final dark = switch (effectiveThemeMode) {
      ThemeMode.light => false,
      ThemeMode.dark => true,
      _ =>
        WidgetsBinding.instance.platformDispatcher.platformBrightness ==
            Brightness.dark,
    };
    final id = autoAdjustReadingTheme ? (dark ? 2 : 1) : (readTheme.id ?? 1);
    return themes.where((t) => t.id == id).firstOrNull ??
        themes.where((t) => t.id == 1).firstOrNull ??
        ReadTheme.builtin(1);
  }

  set autoAdjustReadingTheme(bool status) {
    prefs.setBool('autoAdjustReadingTheme', status);
    notifyListeners();
  }

  bool get autoAdjustReadingTheme {
    return prefs.getBool('autoAdjustReadingTheme') ?? false;
  }

  // User prompts - simple read/write methods
  set openBookAnimation(bool status) {
    prefs.setBool('openBookAnimation', status);
    notifyListeners();
  }

  bool get openBookAnimation {
    return prefs.getBool('openBookAnimation') ?? true;
  }

  ReadingTypography get readingTypography {
    final stored = prefs.get('readingTypography');
    return ReadingTypography.values.firstWhere(
      (mode) => mode.name == stored,
      orElse: () => prefs.get('useBookStyles') == true
          ? ReadingTypography.original
          : ReadingTypography.chinese,
    );
  }

  set readingTypography(ReadingTypography mode) {
    prefs.setString('readingTypography', mode.name);
    notifyListeners();
  }

  bool get useBookStyles => readingTypography == ReadingTypography.original;
  bool get chineseTypography => readingTypography == ReadingTypography.chinese;

  set readingInfo(ReadingInfoModel info) {
    prefs.setString('readingInfo', jsonEncode(info.toJson()));
    notifyListeners();
  }

  ReadingInfoModel get readingInfo {
    String? readingInfoJson = prefs.getString('readingInfo');
    if (readingInfoJson == null) {
      return ReadingInfoModel();
    }
    final Map<String, dynamic> json = Map<String, dynamic>.from(
      jsonDecode(readingInfoJson),
    );
    if (json.containsKey('header') || json.containsKey('footer')) {
      return ReadingInfoModel.fromJson(json);
    }

    return ReadingInfoModel(
      header: ReadingInfoSectionModel(
        left: _decodeReadingInfoEnum(
          json['headerLeft'],
          ReadingInfoEnum.chapterTitle,
        ),
        center: _decodeReadingInfoEnum(
          json['headerCenter'],
          ReadingInfoEnum.none,
        ),
        right: _decodeReadingInfoEnum(
          json['headerRight'],
          ReadingInfoEnum.none,
        ),
        verticalMargin: prefs.getDouble('pageHeaderMargin') ?? 0,
        leftMargin: prefs.getDouble('pageHeaderLeftMargin') ?? 20,
        rightMargin: prefs.getDouble('pageHeaderRightMargin') ?? 20,
        fontSize: prefs.getDouble('pageHeaderFontSize') ?? 10,
      ),
      footer: ReadingInfoSectionModel(
        left: _decodeReadingInfoEnum(
          json['footerLeft'],
          ReadingInfoEnum.batteryAndTime,
        ),
        center: _decodeReadingInfoEnum(
          json['footerCenter'],
          ReadingInfoEnum.chapterProgress,
        ),
        right: _decodeReadingInfoEnum(
          json['footerRight'],
          ReadingInfoEnum.bookProgress,
        ),
        verticalMargin: prefs.getDouble('pageFooterMargin') ?? 0,
        leftMargin: prefs.getDouble('pageFooterLeftMargin') ?? 20,
        rightMargin: prefs.getDouble('pageFooterRightMargin') ?? 20,
        fontSize: prefs.getDouble('pageFooterFontSize') ?? 10,
      ),
    );
  }

  FontModel get excerptShareFont =>
      _storedFont('excerptShareFont') ??
      FontModel.local('思源宋体', FontLibrary.bundled);

  set excerptShareFont(FontModel font) {
    prefs.setString('excerptShareFont', font.toJson());
    notifyListeners();
  }
}
