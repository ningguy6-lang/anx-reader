import 'package:anx_reader/widgets/reading_page/close_book_shortcut.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_smart_dialog/flutter_smart_dialog.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const desktop = TargetPlatformVariant({
    TargetPlatform.macOS,
    TargetPlatform.windows,
    TargetPlatform.linux,
  });
  const mac = TargetPlatformVariant({TargetPlatform.macOS});
  const windows = TargetPlatformVariant({TargetPlatform.windows});
  const ctrl = LogicalKeyboardKey.controlLeft;
  const cmd = LogicalKeyboardKey.metaLeft;
  const w = LogicalKeyboardKey.keyW;
  late GlobalKey<NavigatorState> navigator;
  MockStreamHandlerEventSink? native;
  int closed = 0;

  Future<void> openBook(WidgetTester tester) async {
    closed = 0;
    native = null;
    navigator = GlobalKey<NavigatorState>();
    tester.binding.defaultBinaryMessenger.setMockStreamHandler(
      const EventChannel('anx/reader/close'),
      MockStreamHandler.inline(
        onListen: (_, sink) {
          native = sink;
        },
        onCancel: (_) {
          native = null;
        },
      ),
    );
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        builder: FlutterSmartDialog.init(),
        home: const Scaffold(body: Text('书架')),
      ),
    );
    navigator.currentState!.push(
      CupertinoPageRoute<void>(
        builder: (_) => const Scaffold(body: Text('详情')),
      ),
    );
    await tester.pumpAndSettle();
    navigator.currentState!
        .push(
          CupertinoPageRoute<void>(
            builder: (_) => const CloseBookShortcut(
              child: Scaffold(
                body: Column(children: [Text('阅读'), TextField()]),
              ),
            ),
          ),
        )
        .then((_) => closed++);
    await tester.pumpAndSettle();
  }

  Future<void> press(
    WidgetTester tester,
    LogicalKeyboardKey modifier, [
    LogicalKeyboardKey key = w,
  ]) async {
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyEvent(key);
    await tester.sendKeyUpEvent(modifier);
    await tester.pumpAndSettle();
  }

  testWidgets('only the platform close chord pops the reading route once', (
    tester,
  ) async {
    await openBook(tester);
    final apple = defaultTargetPlatform == TargetPlatform.macOS;
    final modifier = apple ? cmd : ctrl;
    expect(native != null, apple);
    await tester.sendKeyEvent(w);
    await press(tester, apple ? ctrl : cmd);
    await tester.sendKeyDownEvent(LogicalKeyboardKey.shiftLeft);
    await press(tester, modifier);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.shiftLeft);
    expect(closed, 0);
    await tester.sendKeyDownEvent(modifier);
    await tester.sendKeyDownEvent(w);
    await tester.sendKeyRepeatEvent(w);
    await tester.sendKeyUpEvent(w);
    await tester.sendKeyUpEvent(modifier);
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(native, isNull);
    await press(tester, modifier);
    expect(find.text('详情'), findsOneWidget);
  }, variant: desktop);

  testWidgets('Ctrl+F4 closes the Windows document, leaving Alt+F4 alone', (
    tester,
  ) async {
    await openBook(tester);
    await press(tester, LogicalKeyboardKey.altLeft, LogicalKeyboardKey.f4);
    expect(closed, 0);
    await press(tester, ctrl, LogicalKeyboardKey.f4);
    expect(find.text('详情'), findsOneWidget);
  }, variant: windows);

  testWidgets('Mac window events respect modal routes and stop on book close', (
    tester,
  ) async {
    await openBook(tester);
    showDialog<void>(
      context: navigator.currentContext!,
      builder: (_) => const AlertDialog(title: Text('弹窗')),
    );
    await tester.pumpAndSettle();
    native!.success(true);
    await tester.pumpAndSettle();
    expect(find.text('弹窗'), findsOneWidget);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    native!.success(true);
    native!.success(true);
    await tester.pumpAndSettle();
    expect(closed, 1);
    expect(find.text('详情'), findsOneWidget);
    expect(native, isNull);
  }, variant: mac);

  testWidgets('editing a note protects the draft from the shortcut', (
    tester,
  ) async {
    await openBook(tester);
    await tester.enterText(find.byType(TextField), '未保存的想法');
    await tester.pump();
    await press(
      tester,
      defaultTargetPlatform == TargetPlatform.macOS ? cmd : ctrl,
    );
    expect(closed, 0);
    expect(find.text('未保存的想法'), findsOneWidget);
    FocusManager.instance.primaryFocus?.unfocus();
    await tester.pump();
    await press(
      tester,
      defaultTargetPlatform == TargetPlatform.macOS ? cmd : ctrl,
    );
    expect(closed, 1);
  }, variant: desktop);
}
