import 'package:anx_reader/service/local_library/files.dart';

import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:anx_reader/config/shared_preference_provider.dart';
import 'package:anx_reader/service/ai/privacy.dart';
import 'package:anx_reader/service/local_library/scratch.dart';
import 'package:dio/dio.dart';

import 'config.dart';
import 'epub_check.dart';
import 'marker_epub.dart';

typedef ConversionProgress = void Function(String status, double? progress);
typedef _Reply = ({String? poll, String? download, bool pending});

/// Decode the potentially large JSON and build chapters off the UI isolate.
Future<_Reply?> _render(
  File response,
  File epub,
  String title,
  String author,
  DateTime modified,
  bool cloud,
) async {
  final data = jsonDecode(
    utf8.decode(await response.contentBytes()),
  ) as Map<String, dynamic>;
  if (data['success'] == false || data['status'] == 'failed') {
    throw const ConversionFailure('服务无法转换这本书，请检查 PDF 是否加密或超出限制。');
  }
  if (cloud) {
    if (data['status'] == 'complete' && data['result_url'] is String) {
      return (
        poll: null,
        download: data['result_url'] as String,
        pending: false,
      );
    }
    if (data['status'] != 'complete' && data['html'] == null) {
      return (
        poll: data['request_check_url'] as String?,
        download: null,
        pending: data['status'] is String,
      );
    }
  }
  final scratch = epub.protectedContent
      ? await SealedScratch.create(epub.parent)
      : null;
  try {
    MarkerEpub(title, author).write(data, epub, modified, stream: scratch);
    if (scratch != null) {
      await epub.storeContent(scratch.length, scratch.asStream());
    }
  } finally {
    scratch?.dispose();
  }
  return null;
}

Future<_Reply?> _renderAsync(
  File response,
  File epub,
  String title,
  String author,
  DateTime modified,
  bool cloud,
) => LibraryObjects.isolated(
  null,
  (_) => _render(response, epub, title, author, modified, cloud),
);

Future<void> _validateAsync(File epub) =>
    LibraryObjects.isolated(null, (_) async {
      if (!epub.protectedContent) {
        checkEpub(epub);
        return;
      }
      final scratch = await SealedScratch.create(epub.parent);
      try {
        await for (final data in epub.openContent()) {
          scratch.writeFromSync(data);
        }
        scratch.closeSync();
        checkEpub(epub, stream: scratch..open());
      } finally {
        scratch.dispose();
      }
    });

class ConversionClient {
  ConversionClient(
    this.config,
    this.cancel,
    this.progress, {
    Dio? client,
    this.bookKey,
  }) : _dio =
           client ??
           Dio(
             BaseOptions(
               connectTimeout: const Duration(seconds: 20),
               sendTimeout: const Duration(minutes: 10),
               receiveTimeout: const Duration(minutes: 30),
             ),
           );

  final ConversionConfig config;
  final String? bookKey;
  final CancelToken cancel;
  final ConversionProgress progress;
  final Dio _dio;
  bool get _cloud => config.service == ConversionService.datalab;
  bool get _direct => config.service == ConversionService.epub;

  void _check() {
    if (cancel.isCancelled) throw cancel.cancelError!;
  }

  Future<void> _request(
    Uri uri,
    File destination, {
    File? pdf,
    bool signedDownload = false,
  }) async {
    _check();
    if (pdf != null) {
      Prefs().aiPrivacy.require(
        AiData.bookText,
        bookKey: bookKey,
        extra: AiExtra.pdf,
      );
    }
    final form = pdf == null
        ? null
        : FormData.fromMap({
            'file': MultipartFile.fromStream(
              () => pdf.openContent(),
              await pdf.contentLength(),
              filename: 'document.pdf',
              contentType: DioMediaType('application', 'pdf'),
            ),
            'output_format': _direct ? 'epub' : 'html',
            if (_cloud) 'mode': 'balanced',
          });
    _check();
    if (pdf != null) {
      Prefs().aiPrivacy.require(
        AiData.bookText,
        bookKey: bookKey,
        extra: AiExtra.pdf,
      );
    }
    final response = await _dio.requestUri<ResponseBody>(
      uri,
      data: form,
      cancelToken: cancel,
      options: Options(
        method: form == null ? 'GET' : 'POST',
        followRedirects: false,
        validateStatus: (_) => true,
        responseType: ResponseType.stream,
        headers: {
          if (!signedDownload && config.key.isNotEmpty)
            if (_cloud)
              'X-API-Key': config.key
            else
              'Authorization': 'Bearer ${config.key}',
        },
      ),
      onSendProgress: form == null
          ? null
          : (sent, total) {
              if (cancel.isCancelled) return;
              if (total > 0 && sent >= total) {
                progress('等待转换服务处理', null);
              } else {
                progress('正在上传 PDF', total > 0 ? sent / total : null);
              }
            },
    );
    final status = response.statusCode ?? 0;
    if (status < 200 ||
        status >= 300 ||
        status == 206 ||
        response.data == null) {
      await response.data?.stream.listen(null).cancel();
      throw ConversionFailure(switch (status) {
        >= 300 && < 400 => '接口要求跳转，请直接配置最终地址。未向跳转地址发送文件。',
        401 || 403 => '转换服务拒绝访问，请检查 API Key 或账号权限。',
        413 => 'PDF 超过服务的上传限制，请调整服务端限制或更换接口。',
        429 => '转换服务请求过多或额度不足，请稍后再试。',
        _ => '转换服务未返回完整结果（HTTP $status），请检查接口。',
      });
    }
    // The ZIP is streamed to disk. JSON must fit the worker's parsing budget.
    final limit = (_direct ? 1024 : 96) * 1024 * 1024;
    final length = int.tryParse(response.headers.value('content-length') ?? '');
    var received = 0;
    await destination.storeStream(
      response.data!.stream.map((bytes) {
        _check();
        received += bytes.length;
        if (received > limit) {
          throw ConversionFailure(
            _direct ? '返回的 EPUB 超过 1 GB。' : '返回的排版数据超过 96 MB，请改用直接返回 EPUB 的接口。',
          );
        }
        if (_direct || received > 65536) {
          progress(
            '正在接收排版结果',
            length != null && length >= received && length > 0
                ? received / length
                : null,
          );
        }
        return bytes;
      }),
    );
    _check();
  }

  Future<File> run(
    File pdf,
    Directory work,
    String title,
    String author,
    DateTime modified,
  ) async {
    final epub = File('${work.path}/result.epub');
    final json = File('${work.path}/response.json');
    // A large PDF can still be streaming long after the initial POST.
    final prefs = Prefs();
    void stopUploadIfRevoked() {
      if (!prefs.aiPrivacy.permits(AiData.bookText, bookKey, AiExtra.pdf) &&
          !cancel.isCancelled) {
        cancel.cancel(const AiPrivacyDenied(AiData.bookText));
      }
    }

    try {
      progress('正在上传 PDF', 0);
      prefs.addListener(stopUploadIfRevoked);
      try {
        await _request(config.endpoint, _direct ? epub : json, pdf: pdf);
      } finally {
        prefs.removeListener(stopUploadIfRevoked);
      }
      if (!_direct) {
        Uri? poll;
        var signed = false;
        final timer = Stopwatch()..start();
        while (true) {
          _check();
          progress(_cloud && !signed ? '正在处理云端排版结果' : '正在生成 EPUB', null);
          final next = await _renderAsync(
            json,
            epub,
            title,
            author,
            modified,
            _cloud && !signed,
          );
          _check();
          if (next == null) break;
          if (next.download != null) {
            // Datalab can offload large results to a signed URL. Only fetch
            // the result, without the API key, request body or any redirects.
            final url = Uri.tryParse(next.download!);
            if (url == null ||
                url.scheme != 'https' ||
                url.host.isEmpty ||
                url.userInfo.isNotEmpty) {
              throw const ConversionFailure('云端返回的下载地址无效。');
            }
            signed = true;
            await _request(url, json, signedDownload: true);
            continue;
          }
          if (poll == null) {
            final url = Uri.tryParse(next.poll ?? '');
            if (url == null ||
                url.scheme != 'https' ||
                url.userInfo.isNotEmpty ||
                url.origin != config.endpoint.origin ||
                !url.path.startsWith('${config.endpoint.path}/')) {
              throw const ConversionFailure('Datalab 未返回有效的任务地址。');
            }
            poll = url;
          } else if (!next.pending) {
            throw const ConversionFailure('Datalab 未返回有效的任务状态。');
          }
          if (timer.elapsed > const Duration(minutes: 30)) {
            throw const ConversionFailure('等待云端转换超时。');
          }
          progress('等待云端转换', null);
          await Future.any([
            cancel.whenCancel,
            Future<void>.delayed(const Duration(seconds: 3)),
          ]);
          await _request(poll, json);
        }
      }
      _check();
      progress('正在校验 EPUB', null);
      await _validateAsync(epub);
      _check();
      return epub;
    } on DioException catch (error) {
      if (error.error case final AiPrivacyDenied denied) throw denied;
      if (CancelToken.isCancel(error)) rethrow;
      throw const ConversionFailure('无法连接转换服务或传输超时，请检查地址和网络。');
    } on FormatException {
      throw const ConversionFailure('服务返回的排版数据格式有误，请检查接口类型。');
    } finally {
      _dio.close(force: true);
    }
  }
}
