# Changelog

## 0.0.1 (unreleased)

First working version, in public test on Android. Not published on pub.dev, and the commands
may still change.

- CI on GitHub Actions: format, analysis and tests at every push.
- `signup`: creates your account by email (a 6-digit code, no password), or signs in again on
  another machine. `--email`, `--code`.
- `login`: signs in with an API token, after checking it.
- `signup` and `login` use `https://api.realbird.dev`; `--server` is only for a server you
  host yourself.
- `init`: registers the app, creates its Ed25519 signing key and writes `realbird.yaml`.
- `apps`: lists your apps.
- `release android`: builds the app (`flutter build apk --release`), extracts `libapp.so` and
  sends every architecture of the build. `--arch` keeps one; `--artifact` sends a file you
  built yourself (arm64 by default).
- `patch android`: builds again, packs the new code as an `RBP1` patch file (format 0: the
  whole code, zlib-compressed), signs it and sends it. `--diff` sends a ready-made patch file.
  The patch goes live as soon as it has every architecture of its platform.
- `release` and `patch` take `android`, `ios`, or `all` for both. iOS is in progress: alone it
  stops with `iOS is coming soon`, with `all` it is skipped.
- Patches only carry what changed since the release: much smaller downloads. On by default
  when the release embeds an SDK that reads this format; `--delta` and `--no-delta` force the
  choice.
- Removed before the first release: the external `bsdiff` tool and `REALBIRD_BSDIFF`.
- `patch activate <number>`: puts live a complete patch sent with `--no-activate`.
- `patch rollback <number>`: withdraws a patch.
- CI support through `REALBIRD_TOKEN` and `REALBIRD_PRIVATE_KEY`. `REALBIRD_SERVER` is only
  for a server you host yourself.
