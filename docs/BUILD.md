# Build and deployment

Use a fresh clone, Git, Flutter 3.47.7 with Dart 3.13.5, and the lockfile. Windows needs Visual Studio with Desktop development with C++, a Windows SDK, CMake, NuGet access and plugin symlink support. Android needs SDK and build tools compatible with this Flutter version and JDK 17. Flutter provisions the Gradle wrapper from its SDK. No local SDKs or signing files are committed.

From `app/` run `flutter pub get --enforce-lockfile`. Then choose a target.

| Target | Command | Output |
| --- | --- | --- |
| Windows x64 | `flutter build windows --release` | `build/windows/x64/runner/Release/` |
| Android development | `flutter build apk --debug --target-platform android-arm64` | `build/app/outputs/flutter-apk/` |
| Android publisher | `flutter build apk --release --split-per-abi` | Requires your own signing setup for installation |

Use a test device or separate OS profile when trying local builds. Keep the installed app and account data intact. A development signature cannot update the publisher's Android installation.

For Android publication, provide `app/android/key.properties` locally with storeFile, keyAlias, storePassword and keyPassword. Keep the keystore outside the repository. Release builds have no fallback debug signer. Optional Android push requires your matching Firebase client file at `app/android/app/google-services.json`. Service account credentials belong only in worker secrets. Microphone, camera and notification permission depend on the requested feature. Background calls depend on OS permissions, connectivity and power state.

Windows packaging must include the full runner output. Keep `scripts/Apply-WindowsUpdate.ps1` and `scripts/windows-update-public.xml` byte-for-byte intact in the updater layout expected by `app/lib/platform/windows_update.dart`. The client checks both digests. The in-app updater trusts LoopChat's existing GitHub feed and public verification key. For an independent distribution, use your own app identifiers, feed, verification key and helper pins. Sign the exact update manifest bytes offline using your own signing key. Review the Windows and Android release parsers and signature tests before shipping. This repository includes no authority to publish official updates.

## Optional relay

Use your own Cloudflare account with Workers and Durable Objects. Review account limits and costs before deployment. Inspect `relay/wrangler.jsonc` and choose an unused worker name and rate limit namespace. Keep class bindings and migrations synchronized. From `relay/`, use an authenticated Wrangler CLI to run `wrangler dev` for local evaluation or `wrangler deploy` to publish to your account. Client connections require a trusted TLS endpoint. Plaintext local endpoints are not supported.

Copy `config.example.json` to `config.local.json` in the repository root. Replace example origins with yours, omit unavailable features and pass `--dart-define-from-file=../config.local.json` to flutter run or build from app. These values are visible in the app. Use origins only, without paths, credentials, fragments or queries.

| Client setting | Purpose | Worker configuration |
| --- | --- | --- |
| LOOPCHAT_RELAY_URL | wss origin for directory, invitations and mail | Worker hostname |
| LOOPCHAT_LIVEKIT_URL | exact wss call host | LIVEKIT_URL, LIVEKIT_API_KEY, LIVEKIT_API_SECRET |
| LOOPCHAT_GIF_PROXY_URL | https origin of relay GIF proxy | KLIPY_API_KEY and GIF_LIMITER binding |

Set each worker secret via `wrangler secret put NAME` and supply the value at its private prompt. Never put credentials in a command line, Flutter define, wrangler.jsonc or pull request. Optional Android push uses FCM_SERVICE_ACCOUNT. Leave hosted features disabled until you have configured their providers. The GIF route restricts operations and query sizes, fixes the provider and content filter, limits responses, and requires a rate limiter. Rate limiting per IP does not guarantee a global budget. Monitor provider limits and review the applicable terms.

Apple builds require macOS, Xcode, appropriate platform tooling, signing and provisioning. Linux builds need the native Flutter desktop toolchain and media dependencies. Validate permissions, updates, secure storage and hardware behavior on the actual target before distribution.
