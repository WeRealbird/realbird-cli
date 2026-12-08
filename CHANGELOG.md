# Changelog

## 0.0.1 (unreleased)

First working version. Pre-alpha: not published, and the commands may still change.

- `login`: saves the address and API token of a `realbird-server`, after checking both.
- `init`: registers the app, creates its Ed25519 signing key and writes `realbird.yaml`.
- `apps`: lists the apps on the server.
- `release <android|ios>`: sends a release artifact. The compiled file is given with
  `--artifact`, because the CLI cannot build with the Realbird engine yet.
- `patch <android|ios>`: diffs against the release (external `bsdiff`, or `--diff`), signs and
  sends a patch. The patch goes live once every platform of the release has it.
- `patch activate <number>`: puts live a complete patch sent with `--no-activate`.
- `patch rollback <number>`: withdraws a patch.
- CI support through `REALBIRD_SERVER`, `REALBIRD_TOKEN` and `REALBIRD_PRIVATE_KEY`.
