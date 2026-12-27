**English** | [简体中文](README_zh.md) | [Türkçe](README_tr.md) | [Русский](README_RU.md)

# Anx Reader Vault

Anx Reader Vault is a fork of [Anx Reader](https://github.com/Anxcye/anx-reader) for EPUB, MOBI, AZW3, FB2, TXT and PDF books. Read and annotate locally, or sync an encrypted library to your own storage. AI and speech services are optional.

## [Download test build 6360](https://github.com/ningguy6-lang/anx-reader/releases/tag/vault-1.15.0-6360)

**1.15.0+6360** adds Chinese typography, compact footnote markers, Page Curl and Cover transitions, and simpler AI and privacy settings.

| Platform | Packages |
| --- | --- |
| Android | [Signed universal APK](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Android.apk) |
| Windows x64 | [EXE installer](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Windows-x64-Setup.exe) · [Portable ZIP](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Windows-x64.zip) (unsigned) |
| macOS (Apple silicon and Intel) | [DMG](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-macOS.dmg) (not notarized by Apple) |
| Linux x86_64 | [AppImage](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Linux-x86_64.AppImage) · [tar.gz](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-Linux-x86_64.tar.gz) |
| iOS 15.2+ | [Unsigned IPA](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/Anx-Reader-Vault-iOS-unsigned.ipa) (requires your own signing) |

[Installation and upgrade notes](https://github.com/ningguy6-lang/anx-reader/releases/tag/vault-1.15.0-6360) · [SHA-256 checksums](https://github.com/ningguy6-lang/anx-reader/releases/download/vault-1.15.0-6360/SHA256SUMS.txt) · [Change history](assets/CHANGELOG.md) · [MIT license](LICENSE)

> **Upgrading a Mac test build?** Keep your original library password. Recovery points using the current Keychain item can be linked to it. For earlier test builds with a separate Keychain item, restore and export the backups you need before upgrading. [Mac upgrade notes](docs/troubleshooting.md#upgrading-on-macos)

## Get started

1. Use **+** on the bookshelf to import books. Organize them into nested folders with cover previews.
2. Search for books, notes and settings in the same field. Try `S3` to find cloud storage settings. Local search works without an AI account.
3. On a second device, open **Settings → More Settings → Sync** and enter the same remote location and vault password. The shelf, covers, notes and progress arrive first. Opening a book downloads its original file.

## Features

| Task | How it works |
| --- | --- |
| [Library password](docs/vault-storage.md#一个密码管理书库) | Use one password for local library encryption, cloud sync and encrypted backups. Local encryption and remembering the password are separate options in Sync. Both are off by default. |
| [Encrypted sync](docs/vault-storage.md) | Use WebDAV, Amazon S3, an S3-compatible service, Cloudflare R2, Backblaze B2 or Azure Blob. Remove the local file to free space while keeping its cloud copy. |
| [Local backups](docs/vault-storage.md#本地导出和导入) | Export downloaded books as a ZIP or an encrypted backup. Merge an import or confirm before replacing the local library. |
| [Import from Anx Reader](docs/vault-storage.md#导入原版-anx-reader-云端数据) | Preview an original WebDAV library and merge selected books, annotations and reading progress. The source stays unchanged. |
| [Automatic backups](docs/vault-storage.md#备份时间) | Schedule cloud sync and encrypted local backups independently. Save changes immediately, after a delay, at intervals or when opening and closing a book. |
| [Cloud history](docs/vault-storage.md#云端版本历史) | Retain versions by age or count. Preview missing books and notes and choose which books to restore. |
| Reading and organization | Import fonts for the interface, all books or a single book. Use horizontal scrolling for vertical text. Edit tags, select a cover image or generate one with AI. |
| [AI privacy](docs/ai-and-voice.md#ai-隐私) | Choose data types, uses and per-book allowlists or blocklists in **Settings → AI privacy**. Permissions start off and stay on this device. Before adding a feature, read the [privacy integration guide](docs/ai-privacy.md). |
| [Translation and Q&A](docs/ai-and-voice.md) | Translate a selection or add it to a question. Translate as you read with optional lookahead, chapter context and examples from the book. |
| [Citations and reports](docs/reading-evidence.md) | Jump back to a quote in the same file version. Review coverage for a section, PDF page or entire book. Export Markdown and JSON. |
| [Read aloud](docs/ai-and-voice.md) | Listen with the screen off, use character voices, set a sleep timer for 1–120 minutes, and choose whether to continue into the next section. Choose system TTS, Aliyun, Azure, OpenAI, Doubao 2.0, MiniMax or ElevenLabs. |
| Dictation | Choose Doubao or DeepSeek. Doubao supports recorded speech, live transcription and existing audio files. |
| [AI model settings](docs/ai-and-voice.md) | Set reasoning effort and tool approvals per model. Turn on web search separately. Choose a default image model and adjust size, quality and format before generating a cover. |
| Reading time | Review the book and date range before deleting time entries. Recover them from Recently Deleted for seven days. |
| [Reading statistics](docs/reading-statistics.md) | Track daily goals, time and annotation trends. Compare periods and break down time by book, author, group or weekday. Saved layouts are available in **My cards**. |
| AI reading analysis | Customize the analysis prompt, decide whether to include titles and progress, and review the data before sending. |
| PDF conversion | Configure Marker or Datalab, then use the PDF’s **More** menu. The service receives the full PDF. The reflowable EPUB appears as a separate book. |

Sync data is always encrypted. Local encryption also covers the app’s book files, covers and library database. AI, online narration, transcription and conversion services receive the content needed for those requests and may charge for it. Detailed feature guides are in Chinese.

## Build and install

Use [Flutter 3.50.3](.fvmrc) with Dart 3.14.3. For development, run these commands from the repository root.

```sh
flutter pub get --enforce-lockfile
flutter gen-l10n
dart run build_runner build
flutter run
```

Signed local updates use the application ID `com.anxcye.anxReader.vaultNative` with separate signing identities for each platform.

| Platform | Update command | Prerequisites |
| --- | --- | --- |
| Android | `./release_build.sh android -d` | [Pin the existing Android signer](docs/android-device.md) and authorize USB debugging. The script generates code. Omit `-d` for an ARM64 APK only. |
| macOS | `./release_build.sh macos -d` | [Configure Xcode and the local signer](docs/local-builds.md), generate code and quit the running app first. |

[Build verification](docs/local-builds.md) · [Contributing](CONTRIBUTING.md) · [Troubleshooting](docs/troubleshooting.md#english) · [Issues](https://github.com/ningguy6-lang/anx-reader/issues)

<details>
<summary>Earlier interface screenshots</summary>

| ![](./docs/images/wide1.png) | ![](./docs/images/wide2.png) |
| :------------------------------: | :----------------------------: |
|   ![](./docs/images/wide3.png)   |  ![](./docs/images/wide4.png)  |
|   ![](./docs/images/wide5.png)   |  ![](./docs/images/wide6.png)  |
|   ![](./docs/images/wide7.png)   |  ![](./docs/images/wide8.png)  |


| ![](./docs/images/mobile1.png) | ![](./docs/images/mobile2.png) | ![](./docs/images/mobile3.png) |
| :----------------------------: | :----------------------------: | :----------------------------: |
| ![](./docs/images/mobile4.png) | ![](./docs/images/mobile5.png) | ![](./docs/images/mobile6.png) |
| ![](./docs/images/mobile7.png) | ![](./docs/images/mobile8.png) | ![](./docs/images/mobile9.png) |

</details>

## Acknowledgements

The reader uses [foliate-js](https://github.com/johnfactotum/foliate-js). [Foliate](https://github.com/johnfactotum/foliate) inspired the selection and highlighting experience. See [pubspec.yaml](pubspec.yaml) for additional dependencies.

## License

This project is licensed under the [MIT License](./LICENSE).

Starting from version 1.1.4, the open source license for the Anx Reader project has been changed from the MIT License to the GNU General Public License version 3 (GPLv3).

After version 1.2.6, the selection and highlight feature has been rewritten, and the open source license has been changed from the GPL-3.0 License to the MIT License. All contributors agree to this change(#116).
