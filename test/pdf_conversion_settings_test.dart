import 'package:anx_reader/page/settings_page/conversion.dart';
import 'package:anx_reader/service/convert_to_epub/pdf/config.dart';
import 'package:anx_reader/service/vault/device_store.dart';
import 'package:anx_reader/widgets/bookshelf/pdf_conversion.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

class _Store implements DeviceStore {
  String? value;
  @override
  Future<void> delete() async => value = null;
  @override
  Future<String?> read() async => value;
  @override
  Future<void> write(String input) async => value = input;
}

void main() {
  final config = ConversionConfig(
    service: ConversionService.marker,
    address: 'https://one.example.org',
    apiKey: 'hidden-key',
  );

  test('warning resets on any destination or credential change and invalid destinations fail closed', () {
    final remembered = config.withWarning(false);
    ConversionConfig update({
      String url = 'https://one.example.org/marker/upload',
      String key = 'hidden-key',
      ConversionService service = ConversionService.marker,
    }) => ConversionConfig(
      service: service,
      address: url,
      apiKey: key,
      previous: remembered,
    );
    expect(update().ask, isFalse);
    expect(update(url: 'https://two.example.org').ask, isTrue);
    expect(update(key: 'next-key').ask, isTrue);
    expect(update(service: ConversionService.epub).ask, isTrue);
    expect(
      update(service: ConversionService.datalab).endpoint.toString(),
      ConversionConfig.cloudUrl,
    );
    expect(
      update(url: 'http://127.0.0.1:8000').endpoint.toString(),
      ConversionConfig.localUrl,
    );
    for (final url in [
      'http://thirdparty.com',
      'file:///dev/null',
      'https://foo@bar.com',
      'https://example.org/?key=k',
      'http://localhost.example.org',
    ]) {
      expect(() => update(url: url), throwsA(isA<ConversionFailure>()));
    }
  });

  testWidgets(
    'upload requires confirmation, cancel does not remember, permanent skip can be reset from settings',
    (tester) async {
      final store = _Store();
      await config.save(store);
      int uploads = 0;
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: Builder(
              builder: (context) => TextButton(
                onPressed: () async {
                  final service = await ConversionConfig.load(store);
                  if (context.mounted &&
                      await confirmConversion(
                        context,
                        service!,
                        '测试文件',
                        1048576,
                        store: store,
                      )) {
                    uploads++;
                  }
                },
                child: const Text('转换'),
              ),
            ),
          ),
        ),
      );
      Future<void> press(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await press('转换');
      expect(find.textContaining('测试文件'), findsOneWidget);
      expect(find.textContaining('1.0 MB'), findsOneWidget);
      expect(find.byType(SelectableText), findsOneWidget);
      expect(
        tester.widget<SelectableText>(find.byType(SelectableText)).data,
        config.endpoint.toString(),
      );
      expect(find.textContaining('hidden-key'), findsNothing);
      await press('永久关闭此接口的上传提醒');
      await press('取消');
      expect(uploads, 0);
      expect((await ConversionConfig.load(store))!.ask, isTrue);
      await press('转换');
      await press('上传并转换');
      expect(uploads, 1);
      expect((await ConversionConfig.load(store))!.ask, isTrue);
      await press('转换');
      await press('永久关闭此接口的上传提醒');
      await press('上传并转换');
      expect((await ConversionConfig.load(store))!.ask, isFalse);
      expect(uploads, 2);
      await press('转换');
      expect(uploads, 3);
      expect(find.byType(AlertDialog), findsNothing);

      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(body: ConversionSettings(store: store)),
        ),
      );
      await tester.pumpAndSettle();
      await tester.ensureVisible(find.text('上传前再次提醒'));
      await press('上传前再次提醒');
      await tester.ensureVisible(find.text('保存设置'));
      await press('保存设置');
      final restored = await ConversionConfig.load(store);
      expect(restored!.ask, isTrue);
      expect(restored.key, config.key);
      expect(restored.endpoint, config.endpoint);
      await tester.enterText(
        find.byType(TextField).first,
        'https://second.example.org/',
      );
      await tester.pumpAndSettle();
      expect(
        tester.widget<TextField>(find.byType(TextField).last).controller!.text,
        isEmpty,
      );
      await tester.ensureVisible(find.text('保存设置'));
      await press('保存设置');
      final changed = await ConversionConfig.load(store);
      expect(changed!.ask, isTrue);
      expect(changed.key, isEmpty);
      expect(changed.endpoint.host, 'second.example.org');
      await tester.ensureVisible(find.text('清除本机转换设置和密钥'));
      await press('清除本机转换设置和密钥');
      expect(await store.read(), isNull);
    },
  );
}
