# realbird-cli

Command-line tool for Realbird, open source and self-hostable code push for Flutter.

> **Status: pre-alpha.** On Android the CLI builds your app with the stock Flutter, sends the
> release, then signs and publishes patches that the app applies at its next start. This was
> checked on an x64 emulator only, not yet on an arm64 phone. On iOS nothing can be built yet:
> that needs the Realbird engine, which does not exist so far. Android and iOS will ship
> together; this is not an Android-only product.

## Install

From a checkout of this repository (Dart 3.14.2 or later):

```bash
dart pub get
dart pub global activate --source path .
realbird --help
```

Without a global install: `dart run bin/realbird.dart <command>`.

**"realbird is not recognized" (Windows) or "command not found".** Dart installs the command
in its own folder, which must be on your `PATH`: `%LOCALAPPDATA%\Pub\Cache\bin` on Windows,
`~/.pub-cache/bin` on macOS and Linux. Add it, then open a new terminal.

## Step by step, on Android

1. On the server, create an account and its API token: `php artisan realbird:user you@example.com`.
2. `realbird login --server <url>`, then paste the token.
3. At the root of your Flutter app: `realbird init`. Back up the private key it mentions.
4. Add the SDK and start it (see `realbird-flutter-sdk`).
5. `realbird release android`: builds the APK and sends the release. Install that APK
   (`build/app/outputs/flutter-apk/app-release.apk`) on a device.
6. Change some Dart code, then `realbird patch android`.
7. Open the app: it downloads the patch. Close it and open it again: the patch runs.
8. `realbird patch rollback 1` withdraws it; the app goes back to the release.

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
- **iOS.** `release ios` and `patch ios` without `--artifact` answer that iOS waits for the
  Realbird engine. With `--artifact` the files are stored and distributed, but the app does
  nothing with them yet.
- **Patch size.** A patch carries the whole compiled Dart code, compressed (format 0 of the
  `RBP1` patch file). Binary diffs, much smaller, are not written yet.
- **Platform parity.** A patch is never live on Android without iOS: the server activates it
  only when every platform of the release is covered. `patch android` then `patch ios` fill the
  same patch number.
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
