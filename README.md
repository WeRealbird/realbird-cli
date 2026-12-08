# realbird-cli

Command-line tool for Realbird, open source and self-hostable code push for Flutter.

> **Status: pre-alpha.** The CLI talks to `realbird-server`, signs patches and publishes them,
> but it cannot build or diff a real app yet: that needs the Realbird engine, which does not
> exist so far. Until then you hand it the compiled file yourself with `--artifact`.

## Commands

```bash
realbird login --server https://realbird.example.com   # token from REALBIRD_TOKEN or stdin
realbird init                      # registers the app, creates its signing key, writes realbird.yaml
realbird apps
realbird release android --artifact libapp.so
realbird release ios --artifact App
realbird patch android --artifact libapp.so   # signed; needs `bsdiff` on PATH, or --diff <file>
realbird patch ios --artifact App             # the patch goes live once every platform has it
realbird patch rollback 1
```

- **Platform parity.** A patch is never live on Android without iOS: the server activates it
  only when every platform of the release is covered.
- **Signing.** `realbird init` creates an Ed25519 key pair. The public key goes into
  `realbird.yaml`; the private key stays in your user config directory
  (`%APPDATA%ealbird\keys` on Windows, `~/.config/realbird/keys` elsewhere) and is never
  sent to the server. Back it up: without it, published apps refuse every future patch.
- **CI.** Set `REALBIRD_SERVER`, `REALBIRD_TOKEN` and `REALBIRD_PRIVATE_KEY` instead of
  logging in.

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
