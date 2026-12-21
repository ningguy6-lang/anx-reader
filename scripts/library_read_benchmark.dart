import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:anx_reader/service/book_player/book_response.dart';
import 'package:anx_reader/service/local_library/files.dart';
import 'package:anx_reader/service/vault/vault_cipher.dart';
import 'package:crypto/crypto.dart';
import 'package:shelf/shelf.dart';

// Run separately with dart run scripts/library_read_benchmark.dart.
// The timed region is the actual Shelf handler and consumption of its body.
// This does not include transport, WebView, layout, image decoding or render.
const _mib = 1024 * 1024;
const _block = 256 * 1024;

Future<int> _consume(File file, Request request) async {
  final response = await serveBookBytes(file, request);
  return response.read().fold<int>(0, (count, chunk) => count + chunk.length);
}

Future<void> _bench(
  File plain,
  File sealed,
  int size,
  int samples, {
  bool range = false,
}) async {
  final url = Uri.parse('http://127.0.0.1/book/sample');
  final times = [<int>[], <int>[]];
  final generator = Random(733);
  final bytes = range ? _block : size;
  for (var i = -3; i < samples; i++) {
    final start = range ? generator.nextInt(size ~/ _block) * _block : 0;
    final request = Request(
      'GET',
      url,
      headers: range ? {'Range': 'bytes=$start-${start + bytes - 1}'} : null,
    );
    for (final k in i.isEven ? [0, 1] : [1, 0]) {
      final started = Stopwatch()..start();
      final count = await _consume(k == 0 ? plain : sealed, request);
      started.stop();
      if (count != bytes) throw StateError('Unexpected length');
      if (i >= 0) times[k].add(started.elapsedMicroseconds);
    }
  }
  String summary(List<int> values) {
    values.sort();
    String ms(double p) =>
        (values[(p * values.length).ceil() - 1] / 1000).toStringAsFixed(3);
    return 'p50=${ms(.50)} p95=${ms(.95)}';
  }

  stdout.writeln(
    'bytes=$bytes n=$samples plain_ms ${summary(times.first)} sealed_ms ${summary(times.last)}',
  );
}

Future<void> main() async {
  final temp = await Directory.systemTemp.createTemp('anx-read-bench-');
  try {
    final folder = await Directory('${temp.path}/file').create();
    final objects = LibraryObjects(
      temp,
      await VaultCipher.temporary(),
      await VaultCipher.temporary(),
    );
    LibraryObjects.current = objects;
    final page = Uint8List.fromList(List.generate(_mib, (i) => i % 251));
    for (final n in [10, 100]) {
      final plain = File('${temp.path}/$n.epub');
      final sink = plain.openWrite();
      for (var i = 0; i < n; i++) {
        sink.add(page);
      }
      await sink.close();
      final sealed = File('${folder.path}/$n.epub');
      await plain.copyContent(sealed);
      if (await sha256.bind(sealed.openContent()).first !=
          await sha256.bind(plain.openRead()).first) {
        throw StateError('Content mismatch');
      }
      await _bench(plain, sealed, n * _mib, n == 10 ? 21 : 9);
      if (n == 100) {
        final pdf = File('${folder.path}/book.pdf');
        await plain.copyContent(pdf);
        await _bench(plain, pdf, n * _mib, 151, range: true);
      }
    }
  } finally {
    LibraryObjects.current?.dispose();
    await temp.delete(recursive: true);
  }
}
