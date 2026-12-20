import 'dart:convert';
import 'dart:io';

import 'package:aws_common/aws_common.dart';
import 'package:aws_signature_v4/aws_signature_v4.dart';
import 'package:xml/xml.dart';

import 'account.dart';
import 'transport.dart';

HttpStore openVaultStore(
  VaultAccount account,
  String credential, {
  SecurityContext? context,
}) => account.backend == VaultBackend.webdav
    ? DavStore(account.address, account.user, credential, context: context)
    : CloudStore(account, credential, context: context);

String s3Credential(String id, String secret, [String sessionToken = '']) {
  check(
    RegExp(r'^[A-Za-z0-9_.-]+$').hasMatch(id) &&
        secret.isNotEmpty &&
        !RegExp(r'\s').hasMatch(secret) &&
        !RegExp(r'[^\x21-\x7e]').hasMatch(sessionToken),
    '请填写有效的访问密钥 ID 和访问密钥',
  );
  return jsonEncode([id, secret, sessionToken]);
}

AWSSigV4Signer _signer(String credential) {
  final [String id, String secret, String sessionToken] =
      jsonDecode(credential) as List;
  s3Credential(id, secret, sessionToken);
  return AWSSigV4Signer(
    credentialsProvider: AWSCredentialsProvider(
      AWSCredentials(id, secret, sessionToken.isEmpty ? null : sessionToken),
    ),
  );
}

// Accept only authorization fields, never a URL or an operation parameter
// (e.g. comp, snapshot, or versionid) supplied through the credential.
Map<String, String> _azureToken(String credential) {
  const allowed = {
    'sv',
    'ss',
    'srt',
    'sp',
    'se',
    'st',
    'spr',
    'sip',
    'si',
    'sr',
    'sig',
    'skoid',
    'sktid',
    'skt',
    'ske',
    'sks',
    'skv',
    'saoid',
    'suoid',
    'scid',
    'sdd',
    'ses',
    'sduoid',
    'skdutid',
    'sdupc',
    'saoidtid',
    'suoidtid',
  };
  const error = '请粘贴容器的 SAS 令牌（仅问号后的参数，不含地址）';
  final values = <String, String>{};
  try {
    for (final pair in credential.replaceFirst(RegExp(r'^\?'), '').split('&')) {
      final pos = pair.indexOf('=');
      check(pos > 0, error);
      final name = pair.substring(0, pos);
      check(allowed.contains(name) && !values.containsKey(name), error);
      values[name] = Uri.decodeComponent(pair.substring(pos + 1));
    }
  } on FormatException {
    throw VaultFailure(error);
  }
  check(
    values['sig']?.isNotEmpty == true &&
        values['sv']?.isNotEmpty == true &&
        (!values.containsKey('sr') || values['sr'] == 'c'),
    error,
  );
  return values;
}

/// The same vault object layout on an existing S3 bucket or Blob container.
/// No bucket provisioning, ACLs, public URLs, or deletion of library objects.
final class CloudStore extends ObjectHttpStore {
  CloudStore(
    VaultAccount account,
    String credential, {
    SecurityContext? context,
  }) : _base = Uri.parse(account.address),
       _region = account.region,
       _root = account.prefix.isEmpty
           ? vaultRoot
           : '${account.prefix}/$vaultRoot',
       _signerV4 = account.backend.usesS3 ? _signer(credential) : null,
       _sas = account.backend == VaultBackend.azure
           ? _azureToken(credential)
           : null,
       super(account.backend.label, context) {
    check(
      account.backend != VaultBackend.webdav &&
          _base.isScheme('https') &&
          _base.host.isNotEmpty &&
          _base.userInfo.isEmpty &&
          !_base.hasQuery &&
          !_base.hasFragment,
      '请检查云存储端点',
    );
  }
  final Uri _base;
  final String _region;
  final String _root;
  final AWSSigV4Signer? _signerV4;
  final Map<String, String>? _sas;
  bool get _azure => _sas != null;
  bool _conditionalCreation = true;
  bool _conditionalHead = false;

  @override
  StorageAuthorizationFailure get authorizationFailure =>
      StorageAuthorizationFailure(
        _azure
            ? 'Azure Blob 授权失败，请检查 SAS 有效期和容器权限。'
            : '$backendName 授权失败，请检查密钥、区域、设备时间和存储桶权限。',
      );

  Future<HttpClientRequest> _open(
    String method,
    String? key, {
    Map<String, String> query = const {},
    String? match,
    int offset = 0,
    List<int>? data,
    bool streamFile = false,
  }) async {
    final params = {...?_sas, ...query};
    final uri = _base.replace(
      pathSegments: key == null
          ? null
          : [
              ..._base.pathSegments.where((s) => s.isNotEmpty),
              ...key.split('/'),
            ],
      queryParameters: params.isEmpty ? null : params,
    );
    if (match != null) check(strong(match));
    final put = method == 'PUT';
    final headers = <String, String>{
      'host': uri.authority,
      if (method == 'GET') 'accept-encoding': 'identity',
      if (offset > 0) 'range': 'bytes=$offset-',
      if (match != null)
        'if-match': match
      else if (put && _conditionalCreation)
        'if-none-match': '*',
      if (put) 'content-type': 'application/octet-stream',
      if (_azure) ...{
        'x-ms-version': '2023-11-03',
        'x-ms-date': HttpDate.format(DateTime.now().toUtc()),
        if (put) 'x-ms-blob-type': 'BlockBlob',
      },
    };
    if (_signerV4 case final signer?) {
      // SigV4 UNSIGNED-PAYLOAD for HTTPS file streams avoids the SDK's
      // in-memory body collection. Vault authenticates the sealed readback.
      final config = S3ServiceConfiguration(signPayload: !streamFile);
      final signed = signer.signSync(
        AWSHttpRequest(
          method: AWSHttpMethod.fromString(method),
          uri: uri,
          headers: headers,
          body: data,
        ),
        credentialScope: AWSCredentialScope(
          region: _region,
          service: AWSService.s3,
        ),
        serviceConfiguration: config,
      );
      headers.addAll(signed.headers);
    }
    final req = await openRequest(method, uri);
    headers.forEach(req.headers.set);
    if (data != null) {
      req.contentLength = data.length;
      req.add(data);
    }
    return req;
  }

  Future<(int, Blob)> _request(
    String method,
    String? key, {
    Map<String, String> query = const {},
    List<int>? data,
    String? match,
  }) async => sendSmall(
    await _open(method, key, query: query, data: data, match: match),
  );

  Future<List<String>> _list(String prefix) async {
    final names = <String>{};
    final markers = <String>{};
    String? marker;
    do {
      final (code, blob) = await _request(
        'GET',
        null,
        query: {
          if (_azure) ...{
            'restype': 'container',
            'comp': 'list',
          } else
            'list-type': '2',
          'prefix': prefix,
          if (marker != null)
            (_azure ? 'marker' : 'continuation-token'): marker,
        },
      );
      check(code == 200, '$backendName 无法列出对象 ($code)，请检查区域、存储桶和列举权限');
      final text = utf8.decode(blob.bytes);
      check(!text.contains('<!DOCTYPE'));
      final root = XmlDocument.parse(text).rootElement;
      check(
        root.name.local == (_azure ? 'EnumerationResults' : 'ListBucketResult'),
        '云存储返回的目录格式无效',
      );
      final entries = _azure ? root.getElement('Blobs') : root;
      check(entries != null);
      for (final item in entries!.findElements(_azure ? 'Blob' : 'Contents')) {
        final key = item.getElement(_azure ? 'Name' : 'Key')?.innerText;
        check(key != null && key.startsWith(prefix), '云存储返回了目录以外的对象');
        names.add(key!);
      }
      if (_azure) {
        marker = root.getElement('NextMarker')?.innerText;
        if (marker == '') marker = null;
      } else {
        final truncated = root.getElement('IsTruncated')?.innerText;
        check(truncated == 'true' || truncated == 'false', '无法确认云端列表是否完整');
        marker = root.getElement('NextContinuationToken')?.innerText;
        check(
          truncated == 'true' ? marker != null : marker == null,
          '云端列表分页不完整',
        );
      }
      check(
        marker == null ||
            (marker.isNotEmpty &&
                markers.add(marker) &&
                markers.length <= 10000),
        '云端列表分页无效，已停止同步',
      );
    } while (marker != null);
    return names.toList();
  }

  @override
  Future<List<String>> branches() async =>
      (await _list('${_root}branch-')).map((key) {
        final name = key.substring(_root.length);
        check(validId.hasMatch(name.substring(7)), '云端分支名称无效');
        return name;
      }).toList();

  static bool _ok(int code) => const [200, 201, 204].contains(code);
  static bool _conflict(int code) => code == 412 || code == 409;

  @override
  Future<bool> probe() async {
    _conditionalHead = false;
    _conditionalCreation = true;
    final dir = '${_root}probe-${token()}/';
    final path = '${dir}test';
    final a = randomBytes(32), b = randomBytes(32);
    Future<int> write(List<int> bytes, [String? tag]) async =>
        (await _request('PUT', path, data: bytes, match: tag)).$1;
    Future<Blob> read() async {
      final (code, blob) = await _request('GET', path);
      check(code == 200, '隔离测试对象读取失败 ($code)');
      return blob;
    }

    var code = await write(a);
    if ([400, 405, 501].contains(code)) {
      _conditionalCreation = false;
      code = await write(a);
    }
    check(_ok(code), '$backendName 无法写入测试对象 ($code)，请检查端点、权限和区域');
    try {
      final first = await read();
      check(
        same(first.bytes, a) && (await _list(dir)).contains(path),
        '云端读回校验失败',
      );
      _conditionalCreation = _conditionalCreation && _conflict(await write(b));
      final tag = first.tag;
      if (!_conditionalCreation || !strong(tag)) return false;
      if (await write(b, '"00000000000000000000000000000000"') != 412 ||
          !same((await read()).bytes, a) ||
          !_ok(await write(b, tag))) {
        return false;
      }
      final after = await read();
      _conditionalHead =
          strong(after.tag) &&
          after.tag != tag &&
          same(after.bytes, b) &&
          await write(a, tag) == 412 &&
          same((await read()).bytes, b);
      return _conditionalHead;
    } finally {
      final (deleted, _) = await _request('DELETE', path);
      check([200, 202, 204, 404].contains(deleted), '无法清理隔离测试对象，请检查删除权限');
    }
  }

  String _key(String name) {
    check(
      name == 'head' ||
          validId.hasMatch(name) ||
          (name.startsWith('branch-') && validId.hasMatch(name.substring(7))),
    );
    return '$_root$name';
  }

  @override
  Future<Blob?> get(String name) async {
    final (code, blob) = await _request('GET', _key(name));
    if (code == 404) return null;
    check(code == 200, '云端读取失败 ($code)');
    return blob;
  }

  @override
  Future<bool> put(String name, List<int> bytes, {String? match}) async {
    check(match == null || name == 'head');
    check(name != 'head' || _conditionalHead);
    final key = _key(name);
    if (!_conditionalCreation) check(await get(name) == null, '随机对象名已存在');
    final (code, _) = await _request('PUT', key, data: bytes, match: match);
    if (_conflict(code)) return false;
    check(_ok(code), '云端写入失败 ($code)');
    return true;
  }

  @override
  Future<HttpClientRequest> requestBook(String name, int offset, String? tag) =>
      _open('GET', _key(name), offset: offset, match: offset > 0 ? tag : null);

  @override
  Future<void> putBook(String name, File source) async {
    check(validId.hasMatch(name));
    final key = _key(name);
    if (!_conditionalCreation) {
      final found = await sendRequest(await _open('HEAD', key));
      await found.listen(null).cancel();
      if (found.statusCode == 200) return; // Authenticated readback follows.
      check(found.statusCode == 404, '无法检查云端原书');
    }
    await sendFile(await _open('PUT', key, streamFile: true), source);
  }
}
