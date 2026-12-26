import 'dart:io';

import 'package:anx_reader/utils/platform_utils.dart';
import 'package:anx_reader/utils/env_var.dart';
import 'package:anx_reader/widgets/voice/voice_overlay.dart';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/custom_ai_keys.dart';
import 'package:anx_reader/dao/database.dart';
import 'package:anx_reader/l10n/generated/L10n.dart';
import 'package:anx_reader/models/window_info.dart';
import 'package:anx_reader/page/home_page.dart';
import 'package:anx_reader/page/mac_credentials.dart';
import 'package:anx_reader/page/library_gate.dart';
import 'package:anx_reader/page/migration_page.dart';
import 'package:anx_reader/service/book_player/book_player_server.dart';
import 'package:anx_reader/service/network/http_proxy_overrides.dart';
import 'package:anx_reader/service/local_library/protection.dart';
import 'package:anx_reader/service/tts/tts_handler.dart';
import 'package:anx_reader/utils/get_path/macos_migration.dart';
import 'package:anx_reader/utils/get_path/storage_migration.dart';
import 'package:anx_reader/utils/color_scheme.dart';
import 'package:anx_reader/utils/toast/common.dart';
import 'package:anx_reader/widgets/common/reader_component_theme.dart';
import 'package:anx_reader/utils/error/common.dart';
import 'package:anx_reader/utils/get_path/get_base_path.dart';
import 'package:anx_reader/utils/log/common.dart';
import 'package:anx_reader/utils/window_position_validator.dart';
import 'package:anx_reader/utils/windows_close_handoff.dart';
import 'package:anx_reader/service/vault/session.dart';
import 'package:anx_reader/providers/book_list.dart';
import 'package:anx_reader/providers/book_notes.dart';
import 'package:anx_reader/providers/bookmark.dart';
import 'package:anx_reader/providers/statistic_data.dart';
import 'package:anx_reader/providers/tb_groups.dart';
import 'package:anx_reader/providers/tags.dart';
import 'package:audio_service/audio_service.dart';
import 'package:flutter/foundation.dart'
    show LicenseEntryWithLineBreaks, LicenseRegistry;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:heroine/heroine.dart';
import 'package:provider/provider.dart' as provider;
import 'package:window_manager/window_manager.dart';
import 'package:webview_cef/webview_cef.dart' as cef;

final navigatorKey = GlobalKey<NavigatorState>();
late AudioHandler audioHandler;
final heroineController = HeroineController();

/// Whether macOS data migration is needed (checked at startup)
bool _needsMigration = false;
MigrationCheckResult? _migrationCheckResult;

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LicenseRegistry.addLicense(() async* {
    yield LicenseEntryWithLineBreaks(const [
      'SQLCipher',
    ], await rootBundle.loadString('assets/licenses/sqlcipher.txt'));
    yield LicenseEntryWithLineBreaks(
      const ['AnxSans'],
      await rootBundle.loadString(
        'packages/anx_reader_ui/assets/licenses/Sans-OFL.txt',
      ),
    );
    if (Platform.isAndroid || Platform.isLinux || Platform.isWindows) {
      yield LicenseEntryWithLineBreaks(const [
        'OpenSSL',
      ], await rootBundle.loadString('assets/licenses/openssl.txt'));
    }
  });
  await Prefs().initPrefs();
  if (!Platform.isMacOS) {
    await CustomAiKeys.device.restoreIfNeeded(Prefs().getAiProviders());
  }
  HttpOverrides.global = AnxHttpProxyOverrides();

  // Initialize desktop window with validated position
  if (AnxPlatform.isDesktop) {
    await initializeDesktopWindow();
  }

  if (AnxPlatform.isLinux) {
    await cef.WebviewManager().initialize();
  }

  await _prepareLibrary();
}

Future<void> _prepareLibrary() async {
  try {
    if (AnxPlatform.isWindows) await initialiseWindowsStorageSession();
    final library = await LibraryProtection.prepare();
    VaultSession.device.library = library;
    if (library.requiresUnlock) {
      if (AnxPlatform.isDesktop) await windowManager.setPreventClose(false);
      runApp(
        ProviderScope(
          child: LibraryGateApp(
            session: VaultSession.device,
            onReady: _startReader,
          ),
        ),
      );
      return;
    }
    await library.checkPlainDatabase();
  } catch (_) {
    if (AnxPlatform.isDesktop) await windowManager.setPreventClose(false);
    runApp(ProviderScope(child: LibraryOpenError(retry: _prepareLibrary)));
    return;
  }
  await _startReader();
}

Future<void> _startReader() async {
  if (AnxPlatform.isWindows) {
    final original = LibraryProtection.device!;
    try {
      if (await finishWindowsStorageMigration(original.databaseKey)) {
        final library = await LibraryProtection.prepare();
        if (library.requiresUnlock) {
          await library.open(VaultSession.device.master);
        } else {
          await library.checkPlainDatabase();
        }
        VaultSession.device.library = library;
        original.close();
      }
    } catch (_) {
      original.close();
      await windowManager.setPreventClose(false);
      runApp(ProviderScope(child: LibraryOpenError(retry: _prepareLibrary)));
      return;
    }
  }
  // A protected library already lives at the current location. Do not
  // create any of its directories while a staged rename is in progress.
  if (AnxPlatform.isMacOS && LibraryProtection.device?.configured != true) {
    _migrationCheckResult = await checkMigrationNeeded();
    _needsMigration = _migrationCheckResult?.needsMigration ?? false;
  }

  // If no migration needed, initialize paths normally
  if (!_needsMigration) {
    await initBasePath();
    await Prefs().restoreAppFont();
    AnxLog.init();
    AnxError.init();
    await DBHelper().initDB();
  }

  await Server().start();

  audioHandler = await AudioService.init(
    builder: () => TtsHandler(),
    config: const AudioServiceConfig(
      androidNotificationChannelId: 'com.anx.reader.tts.channel.audio',
      androidNotificationChannelName: 'ANX Reader TTS',
      androidNotificationOngoing: true,
      androidStopForegroundOnPause: true,
    ),
  );

  void configureAnimations() {
    SmartDialog.config.custom = SmartConfigCustom(
      maskColor: Colors.black.withAlpha(35),
      useAnimation: !Prefs().eInkMode && Prefs().componentMotion,
      animationType: SmartAnimationType.centerFade_otherSlide,
    );
  }

  configureAnimations();
  var motion = !Prefs().eInkMode && Prefs().componentMotion;
  Prefs().addListener(() {
    final enabled = !Prefs().eInkMode && Prefs().componentMotion;
    if (enabled != motion) {
      motion = enabled;
      configureAnimations();
    }
  });

  if (AnxPlatform.isDesktop) await windowManager.setPreventClose(true);
  runApp(const ProviderScope(child: MyApp()));
}

class MyApp extends ConsumerStatefulWidget {
  const MyApp({super.key});

  @override
  ConsumerState<ConsumerStatefulWidget> createState() => _MyAppState();
}

class _MyAppState extends ConsumerState<MyApp>
    with WidgetsBindingObserver, WindowListener {
  static const Locale _englishFallbackLocale = Locale('en');
  final _windowsClose = WindowsCloseHandoff();
  final _voiceObserver = VoiceRouteObserver();

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    windowManager.addListener(this);
    VaultSession.device.onSynced = () {
      if (!mounted) return;
      ref.invalidate(bookListProvider);
      ref.invalidate(bookNotesControllerProvider);
      ref.invalidate(bookmarkProvider);
      ref.invalidate(readingOverviewProvider);
      ref.invalidate(statisticDataProvider);
      ref.invalidate(readingTrashProvider);
      ref.invalidate(groupDaoProvider);
      ref.invalidate(tagListProvider);
    };
    VaultSession.device.onPaused = (message) {
      final context = navigatorKey.currentContext;
      if (context == null) return;
      ScaffoldMessenger.maybeOf(context)?.showSnackBar(
        SnackBar(content: Text(message), duration: const Duration(seconds: 8)),
      );
    };
  }

  @override
  void dispose() {
    VaultSession.device.dispose();
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  Future<void> onWindowClose() async {
    if (AnxPlatform.isWindows) {
      await _windowsClose.run(
        prepare: _releaseWindowResources,
        handOff: () async {
          AnxLog.info('onWindowClose: handing over to default close path');
          await _shutdownStep('hand over to default close path', () async {
            await windowManager.setPreventClose(false);
            await windowManager.close();
          }, const Duration(seconds: 2));
        },
        forceExit: () {
          AnxLog.warning(
            'onWindowClose: graceful exit timed out, forcing exit',
          );
          exit(0);
        },
      );
      return;
    }

    await _releaseWindowResources();
    final destroyed = await _shutdownStep(
      'destroy window',
      () => windowManager.destroy(),
      const Duration(seconds: 3),
    );
    if (!destroyed) {
      // 兜底：连窗口销毁都超时的话，直接结束进程，避免应用关不掉
      AnxLog.warning('onWindowClose: forcing exit');
      exit(0);
    }
  }

  Future<void> _releaseWindowResources() async {
    // 关闭窗口时先立即隐藏窗口：原先要等 Server/WebView2/数据库全部释放完
    // 才真正关闭窗口，期间窗口会长时间「无响应」（实测十几秒）。
    // 现在每一步都带超时兜底，任何一步卡住都不再拖住关闭流程。
    await _shutdownStep(
      'hide window',
      () => windowManager.hide(),
      const Duration(seconds: 2),
    );

    await _shutdownStep(
      'stop local server',
      () => Server().stop(),
      const Duration(seconds: 3),
    );

    final environment = webViewEnvironment;
    webViewEnvironment = null;
    if (environment != null) {
      await _shutdownStep(
        'dispose webview environment',
        () => environment.dispose(),
        const Duration(seconds: 5),
      );
    }

    if (AnxPlatform.isLinux) {
      await _shutdownStep(
        'quit CEF webview manager',
        () => cef.WebviewManager().quit(),
        const Duration(seconds: 5),
      );
    }

    await _shutdownStep(
      'close database',
      () => DBHelper.close(),
      const Duration(seconds: 3),
    );
    LibraryProtection.device?.close();
  }

  /// 执行一步关闭清理：记录耗时、设置超时；返回是否在超时内完成。
  Future<bool> _shutdownStep(
    String name,
    Future<void> Function() action,
    Duration timeout,
  ) async {
    final stopwatch = Stopwatch()..start();
    try {
      await action().timeout(timeout);
      AnxLog.info(
        'onWindowClose: $name done in ${stopwatch.elapsedMilliseconds}ms',
      );
      return true;
    } catch (e) {
      AnxLog.warning(
        'onWindowClose: $name failed or timed out after '
        '${stopwatch.elapsedMilliseconds}ms: $e',
      );
      return false;
    }
  }

  @override
  Future<void> onWindowMoved() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowMaximize() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowUnmaximize() async {
    await _updateWindowInfo();
  }

  @override
  Future<void> onWindowResized() async {
    await _updateWindowInfo();
  }

  Future<void> _updateWindowInfo() async {
    if (!AnxPlatform.isDesktop) {
      return;
    }
    final windowOffset = await windowManager.getPosition();
    final windowSize = await windowManager.getSize();
    final isMaximized = await windowManager.isMaximized();

    Prefs().windowInfo = WindowInfo(
      x: windowOffset.dx,
      y: windowOffset.dy,
      width: windowSize.width,
      height: windowSize.height,
      isMaximized: isMaximized,
    );
    AnxLog.info('onWindowClose: Offset: $windowOffset, Size: $windowSize');
  }

  @override
  Future<void> didChangeAppLifecycleState(AppLifecycleState state) async {
    if (state == AppLifecycleState.resumed) {
      VaultSession.device.event(BackupTrigger.foreground);
      if (AnxPlatform.isIOS) {
        Server().start();
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return provider.MultiProvider(
      providers: [provider.ChangeNotifierProvider.value(value: Prefs())],
      child: provider.Consumer<Prefs>(
        builder: (context, prefsNotifier, child) {
          final home = _needsMigration
              ? _MigrationWrapper(migrationCheckResult: _migrationCheckResult!)
              : const HomePage();
          return MaterialApp(
            debugShowCheckedModeBanner: false,
            scrollBehavior: ScrollConfiguration.of(context).copyWith(
              physics: const BouncingScrollPhysics(),
              // dragDevices: {
              //   PointerDeviceKind.touch,
              //   PointerDeviceKind.mouse,
              // },
            ),
            navigatorObservers: [
              FlutterSmartDialog.observer,
              heroineController,
              if (EnvVar.enableAIFeature) _voiceObserver,
            ],
            builder: (context, child) => ReaderComponentTheme(
              ink: prefsNotifier.eInkMode,
              highMaterial: prefsNotifier.componentHighMaterial,
              motion: prefsNotifier.componentMotion,
              radius: prefsNotifier.componentRadius,
              iconStrokeWidth: prefsNotifier.componentIconStrokeWidth,
              seed: prefsNotifier.themeColor,
              child: AnxToast.wrap(
                context,
                FlutterSmartDialog.init(
                  builder: (context, navigator) => EnvVar.enableAIFeature
                      ? VoiceOverlay(
                          observer: _voiceObserver,
                          child: navigator!,
                        )
                      : navigator!,
                )(context, child),
              ),
            ),
            navigatorKey: navigatorKey,
            locale: prefsNotifier.locale,
            localeListResolutionCallback: _resolveLocale,
            localizationsDelegates: L10n.localizationsDelegates,
            supportedLocales: L10n.supportedLocales,
            title: 'Anx Reader',
            themeMode: prefsNotifier.effectiveThemeMode,
            theme: colorSchema(prefsNotifier, context, Brightness.light),
            darkTheme: colorSchema(prefsNotifier, context, Brightness.dark),
            home: Platform.isMacOS ? MacCredentials(child: home) : home,
          );
        },
      ),
    );
  }

  Locale _resolveLocale(
    List<Locale>? preferredLocales,
    Iterable<Locale> supportedLocales,
  ) {
    if (preferredLocales == null || preferredLocales.isEmpty) {
      return _englishFallbackLocale;
    }

    final Locale resolvedLocale = basicLocaleListResolution(
      preferredLocales,
      supportedLocales,
    );

    final bool hasMatch = preferredLocales.any((Locale preferredLocale) {
      return supportedLocales.any((Locale supportedLocale) {
        if (preferredLocale.languageCode != supportedLocale.languageCode) {
          return false;
        }

        final String? preferredCountryCode = preferredLocale.countryCode;
        final String? supportedCountryCode = supportedLocale.countryCode;

        return preferredCountryCode == null ||
            supportedCountryCode == null ||
            preferredCountryCode == supportedCountryCode;
      });
    });

    return hasMatch ? resolvedLocale : _englishFallbackLocale;
  }
}

/// Widget that wraps the migration flow on macOS.
/// Shows MigrationPage during migration, then navigates to HomePage.
class _MigrationWrapper extends StatefulWidget {
  final MigrationCheckResult migrationCheckResult;

  const _MigrationWrapper({required this.migrationCheckResult});

  @override
  State<_MigrationWrapper> createState() => _MigrationWrapperState();
}

class _MigrationWrapperState extends State<_MigrationWrapper> {
  bool _migrationComplete = false;

  Future<void> _onMigrationComplete() async {
    // Initialize paths and DB after migration
    await initBasePath();
    await Prefs().restoreAppFont();
    AnxLog.init();
    AnxError.init();
    await DBHelper().initDB();

    if (mounted) {
      setState(() {
        _migrationComplete = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    if (_migrationComplete) {
      return const HomePage();
    }
    return MigrationPage(onMigrationComplete: _onMigrationComplete);
  }
}
