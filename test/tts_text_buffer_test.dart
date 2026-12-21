import 'dart:async';

import 'package:anx_reader/service/tts/models/tts_sentence.dart';
import 'package:anx_reader/service/tts/tts_text_buffer.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const batch = (
    sentences: [
      TtsSentence(text: '乙', cfi: '1.2'),
      TtsSentence(text: '丙', cfi: '3.1', startsSection: true),
      TtsSentence(text: '丙', cfi: '3.2'),
    ],
    complete: true,
  );
  var hidden = false;
  var autoNext = true;
  late TtsTextBuffer buffer;
  final positions = <String>[];
  Future<String> suspended() async =>
      fail('asked a suspended renderer for text');

  setUp(() async {
    hidden = false;
    autoNext = true;
    positions.clear();
    buffer = TtsTextBuffer(
      background: () => hidden,
      autoNext: () => autoNext,
      load: (auto) async => batch,
      restore: (cfi) async {
        positions.add(cfi);
        return true;
      },
    );
    expect(await buffer.move(() async => '甲'), '甲');
    await Future<void>.delayed(Duration.zero);
  });

  test(
    'hidden playback does not wait on the web view, including at EOF',
    () async {
      expect(buffer.preview, '乙');
      expect(buffer.rolePositions('1.1'), ['1.1', '1.2']);
      hidden = true;
      expect(await buffer.next(suspended), '乙');
      expect(buffer.rolePositions('1.1'), ['1.2']);
      expect(
        buffer.preview,
        isEmpty,
        reason: 'no online preview across chapters',
      );
      expect(await buffer.next(suspended), '丙');
      expect(buffer.preview, '丙');
      expect(buffer.rolePositions('1.1'), ['3.1', '3.2']);
      expect(await buffer.next(suspended), '丙');
      expect(buffer.rolePositions('1.1'), ['3.2']);
      expect(await buffer.next(suspended), isEmpty);
      expect(positions, isEmpty);
      await buffer.stop(() async => positions.add('stop'));
      expect(positions, ['3.2', 'stop']);
      expect(buffer.preview, isNull);
    },
  );

  test('foreground progress and cached duplicates share one cursor', () async {
    expect(await buffer.next(() async => '乙'), '乙');
    hidden = true;
    expect(await buffer.next(suspended), '丙');
    hidden = false;
    await Future.wait([buffer.synchronize(), buffer.synchronize()]);
    expect(positions, ['3.1']);
    expect(await buffer.next(() async => '丙'), '丙');
    hidden = true;
    expect(await buffer.next(suspended), isEmpty);
  });

  test(
    'turning autoplay off disallows even an already cached chapter',
    () async {
      hidden = true;
      autoNext = false;
      expect(await buffer.next(suspended), '乙');
      expect(await buffer.next(suspended), isEmpty);
      await buffer.synchronize();
      expect(positions, ['1.2']);
    },
  );

  test(
    'an exhausted partial batch restores the cursor before advancing',
    () async {
      final partial = TtsTextBuffer(
        background: () => true,
        autoNext: () => true,
        load: (_) async =>
            (sentences: batch.sentences.take(1).toList(), complete: false),
        restore: (cfi) async {
          positions.add(cfi);
          return true;
        },
      );
      await partial.move(() async => '甲');
      expect(await partial.next(suspended), '乙');
      expect(
        await partial.next(() async {
          expect(positions, ['1.2']);
          return '丙';
        }),
        '丙',
      );
    },
  );

  test(
    'a late batch cannot replace a jump or repopulate a stopped reader',
    () async {
      final requests = <Completer<TtsTextBatch>>[];
      final delayed = TtsTextBuffer(
        background: () => hidden,
        autoNext: () => autoNext,
        load: (_) {
          final request = Completer<TtsTextBatch>();
          requests.add(request);
          return request.future;
        },
        restore: (_) async => true,
      );
      await delayed.move(() async => 'one');
      await delayed.move(() async => 'two');
      requests.first.complete(batch);
      await Future<void>.delayed(Duration.zero);
      expect(delayed.preview, isNull);
      await delayed.stop(() async {});
      requests.last.complete(batch);
      await Future<void>.delayed(Duration.zero);
      expect(delayed.preview, isNull);
    },
  );
}
