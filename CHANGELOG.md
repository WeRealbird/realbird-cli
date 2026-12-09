# Changelog

## 0.0.1 (unreleased)

First working version. Pre-alpha: not published, and the commands may still change.

- `login`: saves the address and API token of a `realbird-server`, after checking both.
- `init`: registers the app, creates its Ed25519 signing key and writes `realbird.yaml`.
- `apps`: lists the apps on the server.
- `release android`: builds the app (`flutter build apk --release`), extracts `libapp.so` and
  sends every architecture of the build. `--arch` keeps one; `--artifact` sends a file you
  built yourself (arm64 by default).
- `patch android`: builds again, packs the new code as an `RBP1` patch file (format 0: the
  whole code, zlib-compressed), signs it and sends it. `--diff` sends a ready-made patch file.
  The patch goes live once every platform of the release has it.
- `release ios` and `patch ios` need `--artifact`: building for iOS waits for the Realbird
  engine.
- Removed before the first release: the external `bsdiff` tool and `REALBIRD_BSDIFF`.
- `patch activate <number>`: puts live a complete patch sent with `--no-activate`.
- `patch rollback <number>`: withdraws a patch.
- CI support through `REALBIRD_SERVER`, `REALBIRD_TOKEN` and `REALBIRD_PRIVATE_KEY`.
