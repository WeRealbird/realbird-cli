# realbird-cli

Command-line tool for Realbird, open source and self-hostable code push for Flutter.

> **Status: pre-alpha.** The CLI talks to `realbird-server`, signs patches and publishes them,
> but it cannot build or diff a real app yet: that needs the Realbird engine, which does not
> exist so far. Until then you hand it the compiled file yourself with `--artifact`.

## Install

From a checkout of this repository (Dart 3.14.2 or later):

```bash
dart pub get
dart pub global activate --source path .
realbird --help
```

Without a global install: `dart run bin/realbird.dart <command>`.

## Commands

```bash
realbird login --server https://realbird.example.com   # token from --token, REALBIRD_TOKEN or stdin
realbird init                      # registers the app, creates its signing key, writes realbird.yaml
realbird apps
realbird release android --artifact libapp.so
realbird release ios --artifact App
realbird patch android --artifact libapp.so   # signed; needs `bsdiff` on PATH, or --diff <file>
realbird patch ios --artifact App             # the patch goes live once every platform has it
realbird patch activate 1                     # only after --no-activate
realbird patch rollback 1
```

`init`, `release` and `patch` run at the root of the Flutter project. The release is identified
by the `version` of its `pubspec.yaml`.

| Command | Options |
|---|---|
| `login` | `--server <url>` (required), `--token <token>` |
| `init` | `--name <name>` (defaults to the project folder name) |
| `release <android\|ios>` | `--artifact <file>` (required), `--arch <arm64\|arm\|x64>`, `--flutter-version <v>` |
| `patch <android\|ios>` | `--artifact <file>` (required), `--arch`, `--diff <file>`, `--[no-]activate`, `--flutter-version <v>` |
| `patch activate <number>` | |
| `patch rollback <number>` | |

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
| `REALBIRD_BSDIFF` | Path of the `bsdiff` tool. Defaults to `bsdiff` on `PATH`. |

Exit codes: `0` success, `1` error (message on stderr), `64` wrong usage.

## Develop

```bash
dart pub get
dart test
dart run bin/realbird.dart --help
```

Everything a command touches outside its arguments (network, user directory, Flutter version,
diff tool) goes through `Environment` in `lib/src/commands.dart`, which the tests replace.

## Stack

Dart.

## License

MIT, see [LICENSE](LICENSE).
