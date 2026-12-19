import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Ephemeral loopback only. Nothing is added to the system trust store.
Future<(HttpServer, SecurityContext)> vaultTls(Directory temp) async {
  final cert = '${temp.path}/cert.pem', key = '${temp.path}/key.pem';
  Future<void> openssl(List<String> args) async {
    final proc = await Process.run(
      'openssl',
      args,
      workingDirectory: temp.path,
    );
    expect(proc.exitCode, 0, reason: proc.stderr.toString());
  }

  await openssl([
    'req',
    '-x509',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-days',
    '1',
    '-subj',
    '/CN=Anx test root',
    '-addext',
    'basicConstraints=critical,CA:TRUE',
    '-addext',
    'keyUsage=critical,keyCertSign,cRLSign',
    '-keyout',
    'ca.key',
    '-out',
    'ca.pem',
  ]);
  await openssl([
    'req',
    '-new',
    '-newkey',
    'rsa:2048',
    '-nodes',
    '-subj',
    '/CN=localhost',
    '-keyout',
    key,
    '-out',
    'server.csr',
  ]);
  await File('${temp.path}/ext').writeAsString(
    'basicConstraints=CA:FALSE\nsubjectAltName=IP:127.0.0.1,DNS:localhost\nextendedKeyUsage=serverAuth\nkeyUsage=digitalSignature,keyEncipherment\n',
  );
  await openssl([
    'x509',
    '-req',
    '-days',
    '1',
    '-in',
    'server.csr',
    '-CA',
    'ca.pem',
    '-CAkey',
    'ca.key',
    '-CAcreateserial',
    '-extfile',
    'ext',
    '-out',
    cert,
  ]);
  final ctx = SecurityContext()
    ..useCertificateChain(cert)
    ..usePrivateKey(key);
  final server = await HttpServer.bindSecure(
    InternetAddress.loopbackIPv4,
    0,
    ctx,
  );
  addTearDown(() => server.close(force: true));
  final client = SecurityContext()
    ..setTrustedCertificates('${temp.path}/ca.pem');
  return (server, client);
}
