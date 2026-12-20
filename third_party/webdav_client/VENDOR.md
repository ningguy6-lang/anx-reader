# Vendored webdav_client

Source: https://github.com/Anxcye/webdav_client.git @ 3c6d0eb

Local patch on top of that commit:
- Follow HTTP 301/307/308 redirects in `lib/src/webdav_dio.dart` in addition to 302
  (needed for AList WebDAV redirect strategies, upstream issue #345).
- Expose single-hop responses and optional anonymous requests to the shared
  streaming client. This allows conditional PUTs without replaying the body
  and prevents forwarding login credentials to a download host.
- Single-hop streaming GETs pass through the configured Dio adapter's response
  stream so paused decryption and cancellation propagate to the socket. The
  regression test is in `test/dav_directories_test.dart`.

This tree is vendored because the release token could not push to
Anxcye/webdav_client. Prefer replacing with a git `ref` once the fork
commit is published.
