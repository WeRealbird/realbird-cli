# Changelog

## 0.1.0

- Patches now carry assets: the images, animations and data files changed since the release
  are added to the patch on their own, next to your Dart code. Up to 500 files and 100 MB per
  patch. The release must have been built with the `realbird` package 0.0.3 or later.
- `patch --dry-run`: shows what the patch would contain and its size, without sending it.
- `patch --skip-assets`: sends the code alone, even if assets changed.
- `init --app-id <id>`: links the project to an app that already exists, created in the
  dashboard or on another computer.
- Clearer messages, colours, and sizes you can read (`1.4 MB` instead of a byte count).

## 0.0.1

First version, available on Android; iOS is in progress. The commands may still change
before 1.0.

- `signup`: creates your account by email (a 6-digit code, no password), or signs in again on
  another machine. `--email`, `--code`.
- `login`: signs in with an API token, after checking it.
- `signup` and `login` use `https://api.realbird.dev`; `--server` is only for a server you
  host yourself.
- `init`: registers the app, creates its Ed25519 signing key and writes `realbird.yaml`.
- `apps`: lists your apps.
- `release android`: builds the app (`flutter build apk --release`) and records every
  architecture of the build. `--arch` keeps one; `--artifact` sends a file you
  built yourself (arm64 by default).
- `patch android`: builds again, signs the patch with your key and sends it. `--diff` sends a ready-made patch file.
  The patch goes live as soon as it has every architecture of its platform.
- `release` and `patch` take `android`, `ios`, or `all` for both. iOS is in progress: alone it
  stops with `iOS is coming soon`, with `all` it is skipped.
- Patches only carry what changed since the release: much smaller downloads. On by default
  when the release embeds an SDK that reads this format; `--delta` and `--no-delta` force the
  choice.
- `patch activate <number>`: puts live a complete patch sent with `--no-activate`.
- `patch rollback <number>`: withdraws a patch.
- CI support through `REALBIRD_TOKEN` and `REALBIRD_PRIVATE_KEY`. `REALBIRD_SERVER` is only
  for a server you host yourself.
