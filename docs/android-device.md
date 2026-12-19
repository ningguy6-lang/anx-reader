# Android 专机安装

在项目根目录运行以下命令。脚本会生成本地化和 Dart 代码，按设备的 CPU 架构编译，验证签名和包名，再用 ADB 覆盖安装。

```sh
./release_build.sh android -d
```

- 应用名为 Anx Reader Vault，包名为 `com.anxcye.anxReader.vaultNative`。原版 Anx Reader 可以保留在同一台设备上，两者的数据各自独立。
- 只构建 ARM64 安装包时运行 `./release_build.sh android`。产物位于 `build/app/outputs/flutter-apk/app-release.apk`。
- 连接多台设备时，先运行 `adb devices`，再用 `ANDROID_SERIAL="<目标设备编号>" ./release_build.sh android -d` 指定设备。
- 安装命令只使用 `adb install -r`。如果 Android 拒绝更新，请检查设备授权、签名和版本号。卸载会丢失本机数据。

## 环境

使用项目指定的 Flutter 版本、JDK 17、Android SDK Platform 36、Build-Tools 36.0.0、Platform-Tools、NDK 28.2.13676358 和 CMake 3.22.1。首次构建需要联网下载依赖。请在 SDK 管理器中安装所需组件并接受适用的许可。部分插件还会请求旧版 SDK。

脚本优先使用项目的 `.fvm/env.sh` 或 `.fvm/flutter_sdk`，也支持 FVM 和 PATH 中的 Flutter。可用 `JAVA_HOME` 和 `ANDROID_HOME` 指定本机工具目录。

## 固定本机签名

本地专机使用 Android Gradle 插件已有的调试密钥签署 Release APK。通常密钥库在 `~/.android/debug.keystore`。保留原始密钥库的安全备份，证书指纹无法恢复私钥。商店和 CI 的发布签名仍通过 `android/key.properties` 配置。

已配好的开发机无需重复登记。迁移开发机时，先恢复原密钥库和指纹文件。如果只有原密钥库和可信的旧版 Vault APK，可用以下命令提取公开指纹。先核对 APK 来源和包名，使用自己的 SDK 目录和 APK 路径。

```sh
set -euo pipefail
tools="$ANDROID_HOME/build-tools/36.0.0"
apk="/path/to/trusted-vault.apk"
pin="$HOME/Library/Application Support/Anx Reader Vault/Signing/android.sha256"
package=$("$tools/aapt" dump badging "$apk" | sed -n "s/^package: name='\\([^']*\\)'.*/\\1/p")
test "$package" = com.anxcye.anxReader.vaultNative
cert=$("$tools/apksigner" verify --print-certs "$apk" |
  awk '/^Signer #[0-9]+ certificate SHA-256 digest:/ {print tolower($NF)}')
test "${#cert}" = 64
mkdir -p "$(dirname "$pin")"
(umask 077; set -C; printf '%s\n' "$cert" > "$pin")
```

指纹文件也可通过 `ANX_ANDROID_CERT_FILE` 指向仓库外的其他位置。密钥库或指纹缺失、签名不匹配时，脚本停止。请勿将密钥库、指纹、凭据或设备编号提交到 Git。
