# 从源码构建 Anx Reader Vault

当前开发分支为 `develop`。应用版本见 [pubspec.yaml](../pubspec.yaml)，Flutter 版本见 [.fvmrc](../.fvmrc)。本地签名的构建用于开发和设备验证，[公开发布页](https://github.com/ningguy6-lang/anx-reader/releases)另行发布安装包。

## 准备环境

在项目根目录使用 Flutter 3.50.3 和随附的 Dart 3.14.3。第一次构建需要联网获取依赖。

```sh
flutter --version
flutter pub get --enforce-lockfile
flutter gen-l10n
dart run build_runner build
```

开发调试可以运行 `flutter run`。更新已安装的专机版本时请使用下面的固定签名流程。应用标识为 `com.anxcye.anxReader.vaultNative`，两个平台各自保留原有签名。

## Android

```sh
./release_build.sh android -d
```

脚本会生成代码、选择设备架构、编译 Release APK、校验包名和签名并覆盖安装。去掉 `-d` 只构建 ARM64 APK。使用 JDK 17、Android SDK 36、Build-Tools 36.0.0、NDK 28.2.13676358 和 CMake 3.22.1。部分插件还需要旧版平台。仓库固定了 Gradle 9.4.1、Android Gradle 插件 9.2.1 和 Kotlin 插件 2.4.21。

签名恢复、多设备选择和产物位置见 [Android 专机安装](android-device.md)。遇到签名不匹配时先核对原密钥库，卸载会丢失应用数据。

## macOS

退出已安装的应用，确认登录钥匙串中保留了本机长期签名身份和对应私钥。脚本从 `~/Library/Application Support/Anx Reader Vault/Signing/identity.sha1` 读取公开证书指纹。缺少原身份或指纹时先恢复备份。

```sh
./release_build.sh macos -d
```

目标为 `/Applications/Anx Reader Vault.app`。签名材料、凭据和本机环境文件均保留在仓库外。

Mac 版先显示书架，再在后台尝试解锁独立的 `credentials.v3` 条目。每次启动只尝试一次，取消授权后仍可本地阅读。首次保存凭据时才创建条目。退出应用后会话结束，修改或删除凭据时只更新统一条目中的相应记录。

本版不读取、迁移或删除旧钥匙串条目。升级后需重新配置先前保存到钥匙串的服务和同步账户。连接已有云端书库时请使用原来的加密密码。本机自动备份从新目录开始，旧的加密恢复点留在原处，新版不再列出。书架、原书、笔记和手动导出的备份不受影响。

## 自动化验证

```sh
flutter test --no-pub
node --test test/*.test.mjs
```

macOS 原生凭据测试使用模拟存储，可独立检查首次保存、拒绝授权、会话读取次数和分项清除。

```sh
mkdir -p build
xcrun swiftc macos/Runner/CredentialSession.swift test/macos/CredentialSessionTests.swift -o build/credential-session-tests
build/credential-session-tests
```

需要一并验证打包后的阅读器和合成 EPUB 时，按顺序运行以下命令。

```sh
ANX_TEST_CONVERT_EPUB=1 flutter test --no-pub test/pdf_conversion_test.dart
ANX_TEST_BUNDLE=1 ANX_TEST_CONVERT_EPUB=1 node --test test/tts_chapters.test.mjs
```

浏览器测试需要 Chrome，可用 `CHROME_PATH` 指定可执行文件。检查测试输出中的跳过项。更新 Foliate 源码后，在 `assets/foliate-js` 下运行 `npm ci` 和 `npm run build`，一并检查实际打包的 `dist/bundle.js`。

- [朗读测试](../test/tts_playback_test.dart)用模拟语音通道和 HTTP 响应检查播放顺序、暂停、停止、音频解码与设置保存。
- [章节测试](../test/tts_chapters.test.mjs)在无头浏览器中加载合成书，检查短节、重复句、空白节、关闭续播和书末停止。启用上述 EPUB 样本后还会检查从图文内容跨章到标题和表格的朗读顺序。
- [安装脚本测试](../test/android_device_build.test.mjs)用模拟设备检查安装边界。Android 13 ARM64 专机已验证过同签名升级、应用启动、朗读服务菜单和续播设置入口。上述测试不验证真实云服务的权限、音质或计费。
