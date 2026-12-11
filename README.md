# realbird-cli

Command-line tool for Realbird, open source and self-hostable code push for Flutter.

> **Status: public test on Android.** The CLI builds your app with the stock Flutter, sends the
> release, then signs and publishes patches that the app applies at its next start. Verified
> so far on an x64 emulator; a real phone (arm64) is still to be tested. **iOS: in progress.**

## Install

<!-- To enable when the repository is public:
Without a checkout: `dart pub global activate --source git https://github.com/WeRealbird/realbird-cli`
-->
From a checkout of this repository (Dart 3.14.2 or later):

```bash
dart pub get
dart pub global activate --source path .
realbird --help
```

Without a global install: `dart run bin/realbird.dart <command>`.

**"realbird is not recognized" (Windows) or "command not found".** Dart installs the command
in its own folder, which must be on your `PATH`: `%LOCALAPPDATA%\Pub\Cache\bin` on Windows,
`~/.pub-cache/bin` on macOS and Linux. On Windows, `$env:Path += …` only lasts for the open
terminal; to add it to your account for good, in PowerShell:

```powershell
[Environment]::SetEnvironmentVariable('Path', [Environment]::GetEnvironmentVariable('Path', 'User') + ";$env:LOCALAPPDATA\Pub\Cache\bin", 'User')
```

Then open a new terminal.

## Accounts

- **Your own server:** its administrator creates your token (`php artisan realbird:user`), then
  `realbird login --server <url>`.
- **A server that accepts sign-ups:** `realbird signup --server <url>`. The CLI asks for your
  email address, the server emails a 6-digit code, you type it and the token is saved. No
  password, no web page. The code lasts 15 minutes, works once, and five wrong tries cancel
  it. `--email` and `--code` finish a sign-up started earlier. Run it again on another machine
  to sign in there.

## Step by step, on Android

1. On the server, create an account and its API token: `php artisan realbird:user you@example.com`.
2. `realbird login --server <url>`, then paste the token.
3. At the root of your Flutter app: `realbird init`. Back up the private key it mentions.
4. Add the SDK and start it (see `realbird-flutter-sdk`).
5. `realbird release android`: builds the APK and sends the release. **Install that APK now**
   (`adb install -r build/app/outputs/flutter-apk/app-release.apk`), before changing any code.
6. Change some Dart code, then `realbird patch android`.
7. Open the app: it downloads the patch. Close it completely (swipe it out of the recent
   apps) and open it again: the patch runs. It always takes two launches.
8. `realbird patch rollback 1` withdraws it. Two launches again: the app goes back to the
   release.

### Troubleshooting

- **The app shows the new code without any patch.** `flutter install` installs the latest
  build. Run after `realbird patch`, it installs the modified code directly. Reinstall the
  release APK.
- **The patch does not show up.** Two launches, with a complete close in between.
- **Nothing happens at all.** Something is wrong in the installed release: no
  `Realbird.initialize()` in `main()`, a `base_url` the device cannot reach (`127.0.0.1` on
  the emulator instead of `10.0.2.2`), or plain HTTP without `usesCleartextTraffic`. These
  are part of the release: fix them, raise `version` in `pubspec.yaml`, release again. A patch
  cannot fix them.
- **The patch does not contain my change.** A patch only changes Dart code. A new asset, a
  plugin, or Android or iOS code need a new release.

## Commands

```bash
realbird login --server https://realbird.example.com   # token from --token, REALBIRD_TOKEN or stdin
realbird init                      # registers the app, creates its signing key, writes realbird.yaml
realbird apps
realbird release android           # builds the APK, sends every architecture of the build
realbird release android --arch x64   # one architecture only, e.g. for the emulator
realbird patch android             # builds again, signs and sends the patch
realbird patch activate 1          # only after --no-activate
realbird patch rollback 1
```

`init`, `release` and `patch` run at the root of the Flutter project. The release is identified
by the `version` of its `pubspec.yaml`.

| Command | Options |
|---|---|
| `login` | `--server <url>` (required), `--token <token>` |
| `init` | `--name <name>` (defaults to the project folder name) |
| `release <android\|ios>` | `--arch <arm64\|arm\|x64>`, `--artifact <file>`, `--flutter-version <v>` |
| `patch <android\|ios>` | `--arch`, `--artifact <file>`, `--diff <file>`, `--[no-]activate`, `--flutter-version <v>` |
| `patch activate <number>` | |
| `patch rollback <number>` | |

- **Building.** `release android` and `patch android` run `flutter build apk --release`, read
  the compiled Dart code (`libapp.so`) out of the APK and send every architecture of the build
  (arm64, arm, x64). `--arch` keeps one. Only APKs are handled, not app bundles (AAB) yet.
- **Manual mode.** `--artifact <file>` sends a compiled file you built yourself instead of
  building here, for one architecture (`arm64` unless `--arch` says otherwise). `--diff <file>`
  sends a ready-made patch file instead of packing it; it needs `--arch` when building here.
- **iOS.** In progress. `release ios` and `patch ios` without `--artifact` stop with a message.
- **Patch size.** A patch carries the whole compiled Dart code, compressed (format 0 of the
  `RBP1` patch file). Binary diffs, much smaller, are not written yet.
- **Platforms of a release.** When a release covers several platforms, the server activates a
  patch only once each of them has it.
- **Signing.** `realbird init` creates an Ed25519 key pair. The public key goes into
  `realbird.yaml`, which is safe to commit. The private key stays in your user config directory
  (`%APPDATA%\realbird\keys` on Windows, `~/.config/realbird/keys` elsewhere) and is never sent
  to the server. Back it up: without it, published apps refuse every future patch.
- **Same Flutter.** Both platforms of a release, and every patch of it, must be built with the
  same Flutter version.

## Environment variables

| Variable | Effect |
|---|---|
| `REALBIRD_SERVER`, `REALBIRD_TOKEN` | Set together, they replace the saved login (for CI). |
| `REALBIRD_PRIVATE_KEY` | Base64 private signing key. Replaces the key file (for CI). |
| `REALBIRD_CONFIG_DIR` | User config directory to use. |

Exit codes: `0` success, `1` error (message on stderr), `64` wrong usage.

## Develop

```bash
dart pub get
dart test
dart run bin/realbird.dart --help
```

Everything a command touches outside its arguments (network, user directory, Flutter version,
the build, patch packing) goes through `Environment` in `lib/src/commands.dart`, which the tests replace.

## Stack

Dart.

## License

MIT, see [LICENSE](LICENSE).
