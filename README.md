# realbird-cli

Command-line tool for [Realbird](https://realbird.dev), code push for Flutter.

> **Available on Android.** One command builds your app with the Flutter you already use and
> records the release; another signs and publishes a fix that your users get at their next
> launch. **iOS: in progress.**

## Install

```bash
dart pub global activate --source git https://github.com/WeRealbird/realbird-cli
```

Or from a checkout of this repository (Dart 3.14.2 or later):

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

## Step by step, on Android

1. `realbird signup`: the CLI asks for your email address, you receive a 6-digit code, you
   type it. No password, no web page. The code lasts 15 minutes and works once. Run the same
   command on another machine to sign in there.
2. At the root of your Flutter app: `realbird init`. Back up the private key it mentions.
3. Add the SDK (`flutter pub add realbird`) and start it: see
   [pub.dev/packages/realbird](https://pub.dev/packages/realbird). One line in `main` lets
   patches update your images too:
   `runApp(DefaultAssetBundle(bundle: Realbird.assets, child: const MyApp()));`.
4. `realbird release android`: builds the APK and sends the release. **Install that APK now**
   (`adb install -r build/app/outputs/flutter-apk/app-release.apk`), before changing any code.
5. Change some Dart code or an image, then `realbird patch android`. Add `--dry-run` to see
   what the patch would contain, without sending it.
6. Open the app: it downloads the patch. Close it completely (swipe it out of the recent
   apps) and open it again: the patch runs. It always takes two launches.
7. `realbird patch rollback 1` withdraws it. Two launches again: the app goes back to the
   release.

`realbird signup` and `realbird login` talk to `https://api.realbird.dev`. `--server <url>` is
only for a server you host yourself (self-hosting is available on request, see realbird.dev).

### Troubleshooting

- **The app shows the new code without any patch.** `flutter install` installs the latest
  build. Run after `realbird patch`, it installs the modified code directly. Reinstall the
  release APK.
- **The patch does not show up.** Two launches, with a complete close in between.
- **Nothing happens at all.** Something is wrong in the installed release: no
  `Realbird.initialize()` in `main()`, or `realbird.yaml` missing from the assets. These are
  part of the release: fix them, raise `version` in `pubspec.yaml`, release again. A patch
  cannot fix them.
- **The patch does not contain my change.** A plugin, or Android or iOS code, need a new
  release. So do fonts, shaders, the app icon, the splash screen, and a Material or Cupertino
  icon your release did not use yet.
- **An image did not change.** Check the `DefaultAssetBundle` line of step 3, and that the
  release was built with the `realbird` package 0.0.3 or later.

## Commands

```bash
realbird signup                    # creates your account, or signs you in again, by email
realbird login                     # signs in with an API token instead (--token, REALBIRD_TOKEN or stdin)
realbird init                      # registers the app, creates its signing key, writes realbird.yaml
realbird apps
realbird release android           # builds the APK, sends every architecture of the build
realbird release android --arch x64   # one architecture only
realbird patch android             # builds again, signs and sends the patch
realbird patch android --dry-run   # shows the content and size, sends nothing
realbird patch activate 1          # only after --no-activate
realbird patch rollback 1
```

`init`, `release` and `patch` run at the root of the Flutter project. The release is identified
by the `version` of its `pubspec.yaml`.

| Command | Options |
|---|---|
| `signup` | `--email <address>`, `--code <code>`, `--server <url>` (self-hosted only) |
| `login` | `--token <token>`, `--server <url>` (self-hosted only) |
| `init` | `--name <name>` (defaults to the project folder name), `--app-id <id>` (links to an app that already exists) |
| `release <android\|ios\|all>` | `--arch <arm64\|arm\|x64>`, `--artifact <file>`, `--flutter-version <v>` |
| `patch <android\|ios\|all>` | `--arch`, `--artifact <file>`, `--diff <file>`, `--dry-run`, `--skip-assets`, `--[no-]delta`, `--[no-]activate`, `--flutter-version <v>` |
| `patch activate <number>` | |
| `patch rollback <number>` | |

- **Building.** `release android` and `patch android` run `flutter build apk --release` and
  handle every architecture of the build (arm64, arm, x64). `--arch` keeps one. The CLI works from the APK.
- **Manual mode.** `--artifact <file>` sends a compiled file you built yourself instead of
  building here, for one architecture (`arm64` unless `--arch` says otherwise). `--diff <file>`
  sends a ready-made patch file instead of packing it; it needs `--arch` when building here.
- **iOS.** In progress. `release ios` and `patch ios` without `--artifact` stop with a message.
- **Assets.** A patch carries the images, animations and data files that changed since the
  release, with your Dart code: up to 500 files and 100 MB. You declare nothing: the CLI finds
  them. The release must have been built with the `realbird` package 0.0.3 or later;
  `--skip-assets` sends the code alone.
- **Patch size.** A patch only carries what changed since the release: a few kilobytes for a
  small fix. A release published with an older SDK gets the whole code instead; `--no-delta`
  forces that.
- **Platforms.** Patch Android alone, iOS alone, or both at once with `realbird release all`
  and `realbird patch all`. A patch never waits for the other platform; it carries every
  architecture of the platform it covers.
- **Signing.** `realbird init` creates an Ed25519 key pair. The public key goes into
  `realbird.yaml`, which is safe to commit. The private key stays in your user config directory
  (`%APPDATA%\realbird\keys` on Windows, `~/.config/realbird/keys` elsewhere) and is never sent
  to the server. Back it up: without it, published apps refuse every future patch.
- **Same Flutter.** Both platforms of a release, and every patch of it, must be built with the
  same Flutter version.

## Environment variables

| Variable | Effect |
|---|---|
| `REALBIRD_TOKEN` | API token. Replaces the saved sign-in (for CI). |
| `REALBIRD_SERVER` | Only for a server you host yourself. |
| `REALBIRD_PRIVATE_KEY` | Base64 private signing key. Replaces the key file (for CI). |
| `REALBIRD_CONFIG_DIR` | User config directory to use. |

Exit codes: `0` success, `1` error (message on stderr), `64` wrong usage.

## Develop

```bash
dart pub get
dart test
dart run bin/realbird.dart --help
```

## Stack

Dart.

## License

MIT, see [LICENSE](LICENSE).
