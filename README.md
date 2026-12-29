# LoopChat

A Flutter messenger for nearby conversations over Bluetooth Low Energy or local Wi-Fi. An optional relay adds online messaging, groups, servers, calls and account sync. The client includes chat attachments, voice notes, reactions, polls, mentions, moderation and notification controls.

[Downloads](https://github.com/definatlynotrayyan-byte/loopchat-releases/releases) · [Architecture](docs/ARCHITECTURE.md) · [Build and configure](docs/BUILD.md) · [Security](SECURITY.md) · [Contributing](CONTRIBUTING.md)

## Install

On Windows x64, download the Windows archive from Releases, extract the entire folder and launch `loopchat.exe`. Keep the DLLs and data directory together. On Android 7 or later, choose the APK matching your Android system ABI, usually arm64-v8a or armeabi-v7a. Install updates over the existing app with the same publisher signature. Avoid uninstalling if you depend on local data.

For an existing installation, use **Check for updates**. Check the version after restarting. Older releases predate this source cleanup. The version in the development tree may be ahead of the downloadable binaries.

## Build from source

Use Flutter 3.47.7 and its bundled Dart SDK. Install the [Flutter toolchain](https://docs.flutter.dev/install) for the target and resolve the corresponding checks in `flutter doctor -v`. Run from the repository root.

```sh
cd app
flutter pub get --enforce-lockfile
flutter run -d windows
```

For Android, use `flutter devices` and `flutter run -d DEVICE_ID` instead. A source build defaults to a local account. To try nearby messaging, open LoopChat on two devices, enable the same nearby transport, approve the connection and compare verification codes over a trusted channel. Grant Bluetooth or local network access only as needed. A local account stays on that device. Removing app data can permanently lose the account and chat history.

## What's here

| Directory | Contents |
| --- | --- |
| [app](app) | Flutter app, native runners, public verification key and tests |
| [relay](relay) | Optional Cloudflare Worker and Durable Objects, with tests |
| [scripts](scripts) | Windows updater, original asset generators and security checks |
| [docs](docs) | Build, deployment, data flow and trust boundaries |

Windows and Android are the primary targets. The Apple and Linux runners are development targets. No signed packages for those platforms are promised here. Read the [build guide](docs/BUILD.md) before configuring hosted features or distributing your own builds.

## License

LoopChat's original source is licensed under [Apache-2.0](LICENSE). See [third-party notices](THIRD_PARTY_NOTICES.md) for dependencies and Flutter templates.
