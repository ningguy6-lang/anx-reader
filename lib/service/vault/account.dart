import 'dart:convert';

import 'transport.dart';

enum VaultBackend {
  webdav('WebDAV'),
  s3('Amazon S3'),
  compatible('兼容 S3 的存储（含 MinIO）'),
  r2('Cloudflare R2'),
  b2('Backblaze B2'),
  azure('Azure Blob Storage');

  const VaultBackend(this.label);
  final String label;
  bool get usesS3 => this != webdav && this != azure;
}

/// Non-secret routing information. The exact destination, including the
/// prefix and signing region, is authenticated with the device credential.
final class VaultAccount {
  const VaultAccount.webdav({required this.address, required this.user})
    : backend = VaultBackend.webdav,
      region = '',
      prefix = '';

  const VaultAccount._(this.backend, this.address, this.region, this.prefix)
    : user = '';

  final VaultBackend backend;
  final String address;
  final String user;
  final String region;
  final String prefix;

  factory VaultAccount.cloud({
    required VaultBackend backend,
    required String bucket,
    String endpoint = '',
    String region = '',
    String prefix = '',
    bool pathStyle = true,
  }) {
    check(backend != VaultBackend.webdav);
    bucket = bucket.trim();
    prefix = prefix.trim().replaceAll(RegExp(r'^/+|/+$'), '');
    endpoint = endpoint.trim();
    region = switch (backend) {
      VaultBackend.azure => '',
      VaultBackend.r2 => 'auto',
      _ => region.trim(),
    };
    final azure = backend == VaultBackend.azure;
    check(
      RegExp(r'^[a-z0-9][a-z0-9.-]{1,61}[a-z0-9]$').hasMatch(bucket) &&
          !bucket.contains('..') &&
          (!azure || (!bucket.contains('.') && !bucket.contains('--'))),
      azure ? '请填写有效的容器名' : '请填写有效的存储桶名称（不含地址和路径）',
    );
    check(
      !backend.usesS3 || RegExp(r'^[a-z0-9][a-z0-9-]{0,62}$').hasMatch(region),
      '请填写签名区域，例如 us-east-1',
    );
    check(
      prefix.isEmpty ||
          (utf8.encode(prefix).length <= 800 &&
              prefix
                  .split('/')
                  .every(
                    (s) =>
                        s != '.' &&
                        s != '..' &&
                        RegExp(
                          r'^[\p{L}\p{N}_.~-]+$',
                          unicode: true,
                        ).hasMatch(s),
                  )),
      '目录可用文字、数字、点、下划线、短横线和 / 分层，不能包含空格或相对路径',
    );

    var virtualHost = false;
    switch (backend) {
      case VaultBackend.s3:
        final suffix = region.startsWith('cn-')
            ? 'amazonaws.com.cn'
            : 'amazonaws.com';
        endpoint = 'https://s3.$region.$suffix';
        virtualHost = !bucket.contains('.');
      case VaultBackend.compatible:
        virtualHost = !pathStyle;
      case VaultBackend.r2:
        check(
          RegExp(r'^[a-fA-F0-9]{32}$').hasMatch(endpoint),
          '请填写 32 位 Cloudflare 账户 ID',
        );
        endpoint = 'https://$endpoint.r2.cloudflarestorage.com';
      case VaultBackend.b2:
        endpoint = 'https://s3.$region.backblazeb2.com';
      case VaultBackend.azure:
        if (RegExp(r'^[a-z0-9]{3,24}$').hasMatch(endpoint)) {
          endpoint = 'https://$endpoint.blob.core.windows.net';
        }
      case VaultBackend.webdav:
        throw ArgumentError.value(backend);
    }
    final service = Uri.tryParse(endpoint);
    check(
      service != null &&
          service.isScheme('https') &&
          service.host.isNotEmpty &&
          service.userInfo.isEmpty &&
          (!service.hasPort || (service.port > 0 && service.port <= 65535)) &&
          !service.hasQuery &&
          !service.hasFragment &&
          (service.path.isEmpty || service.path == '/') &&
          !endpoint.contains('@') &&
          !endpoint.contains('%') &&
          !endpoint.contains('\\') &&
          !RegExp(r'\s').hasMatch(endpoint),
      '请填写 HTTPS 服务端点，不要附带存储桶、路径或凭据',
    );
    check(!virtualHost || !service!.host.contains(':'), '请为 IP 地址选择路径样式');
    final base = virtualHost
        ? service!.replace(host: '$bucket.${service.host}', path: '/')
        : service!.replace(path: '/$bucket');
    return VaultAccount._(backend, base.toString(), region, prefix);
  }

  factory VaultAccount.restore(Map<String, dynamic> data) {
    final address = data['address'] as String;
    if (data['backend'] == null) {
      return VaultAccount.webdav(
        address: address,
        user: data['user'] as String,
      );
    }
    final backend = VaultBackend.values.byName(data['backend']);
    check(backend != VaultBackend.webdav);
    return VaultAccount._(backend, address, data['region'], data['prefix']);
  }

  Map<String, String> toJson() => {
    'address': address,
    if (backend == VaultBackend.webdav)
      'user': user
    else ...{
      'backend': backend.name,
      'region': region,
      'prefix': prefix,
    },
  };

  // Keep existing WebDAV records and journals readable. Rotating access
  // keys for the same object store must not reset its rollback protection.
  List<String> get binding => backend == VaultBackend.webdav
      ? ['anx-device/dav/v1', address, user]
      : ['anx-device/cloud/v1', backend.name, address, region, prefix];

  List<String> get journalKey => backend == VaultBackend.webdav
      ? [address.replaceFirst(RegExp(r'/$'), ''), user]
      : ['anx-object/v1', address, prefix];

  String get location => prefix.isEmpty
      ? address
      : '${address.replaceFirst(RegExp(r'/$'), '')}/$prefix';

  @override
  bool operator ==(Object other) =>
      other is VaultAccount &&
      backend == other.backend &&
      address == other.address &&
      user == other.user &&
      region == other.region &&
      prefix == other.prefix;

  @override
  int get hashCode => Object.hash(backend, address, user, region, prefix);
}
