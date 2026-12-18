import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;

/// Assets in a patch: format 2 of SPEC § 4.1 and § 4.5.

const maxAssetBytes = 100 * 1024 * 1024;
const maxAssetFiles = 500;

const _apkPrefix = 'assets/flutter_assets/';

/// Whether a file of `flutter_assets/` can travel in a patch. Fonts and shaders are loaded
/// by the engine itself, before any Dart code runs: they need a store release.
bool isPatchableAsset(String path) =>
    !path.startsWith('fonts/') &&
    !path.startsWith('shaders/') &&
    !path.endsWith('.frag') &&
    !path.endsWith('.ttf') &&
    !path.endsWith('.otf') &&
    path != 'FontManifest.json' &&
    path != 'NativeAssetsManifest.json' &&
    !path.startsWith('NOTICES') &&
    !path.startsWith('packages/cupertino_icons/');

/// The files of `flutter_assets/` in the APK built in [project], by path. Empty when
/// there is no build (a test, or `--artifact`).
Future<Map<String, Uint8List>> builtAssets(
  Directory project,
  String platform,
) async {
  if (platform != 'android') return {};
  final apk = File(
    p.join(
      project.path,
      'build',
      'app',
      'outputs',
      'flutter-apk',
      'app-release.apk',
    ),
  );
  if (!apk.existsSync()) return {};
  final found = <String, Uint8List>{};
  for (final file in ZipDecoder().decodeBytes(await apk.readAsBytes())) {
    if (file.isFile && file.name.startsWith(_apkPrefix)) {
      found[file.name.substring(_apkPrefix.length)] = file.readBytes()!;
    }
  }
  return found;
}

/// Path → SHA-256 of every asset of the release: what `release` sends to the server.
/// Fonts are listed too, so a patch can say they changed and need a release.
Map<String, String> assetIndex(Map<String, Uint8List> assets) => {
  for (final MapEntry(key: path, value: bytes) in assets.entries)
    path: sha256.convert(bytes).toString(),
};

/// What changed in [current] since the release whose index is [release]: files a patch
/// can carry, and files that need a store release.
({Map<String, Uint8List> patchable, List<String> needRelease}) changedAssets(
  Map<String, String> release,
  Map<String, Uint8List> current,
) {
  final patchable = <String, Uint8List>{};
  final needRelease = <String>[];
  for (final MapEntry(key: path, value: bytes) in current.entries) {
    if (release[path] == sha256.convert(bytes).toString()) continue;
    if (isPatchableAsset(path)) {
      patchable[path] = bytes;
    } else if (!path.startsWith('NOTICES')) {
      needRelease.add(path);
    }
  }
  return (patchable: patchable, needRelease: needRelease);
}

/// The asset archive of format 2, uncompressed: entries sorted by path.
Uint8List packAssets(Map<String, Uint8List> files) {
  final out = BytesBuilder(copy: false);
  for (final path in files.keys.toList()..sort()) {
    final name = utf8.encode(path);
    final bytes = files[path]!;
    out
      ..add(
        (ByteData(
          2,
        )..setUint16(0, name.length, Endian.little)).buffer.asUint8List(),
      )
      ..add(name)
      ..add(
        (ByteData(
          8,
        )..setInt64(0, bytes.length, Endian.little)).buffer.asUint8List(),
      )
      ..add(bytes);
  }
  return out.takeBytes();
}

/// A format 2 patch: [code] (a format 0 or 1 file) followed by the zlib-compressed
/// [archive].
Uint8List withAssets(Uint8List code, Uint8List archive) =>
    (BytesBuilder(copy: false)
          ..add(const [0x52, 0x42, 0x50, 0x31, 2])
          ..add(
            (ByteData(
              8,
            )..setInt64(0, code.length, Endian.little)).buffer.asUint8List(),
          )
          ..add(code)
          ..add(zlib.encode(archive)))
        .takeBytes();

/// The patch formats the SDK compiled into [releaseCode] declares, from its marker
/// `realbird-patch-formats:0,1,…`. Empty for an SDK older than the marker.
Set<int> declaredPatchFormats(Uint8List releaseCode) {
  const marker = 'realbird-patch-formats:';
  final needle = marker.codeUnits;
  for (
    var i = releaseCode.indexOf(needle.first);
    i >= 0 && i + needle.length <= releaseCode.length;
    i = releaseCode.indexOf(needle.first, i + 1)
  ) {
    var k = 1;
    while (k < needle.length && releaseCode[i + k] == needle[k]) {
      k++;
    }
    if (k < needle.length) continue;
    final digits = StringBuffer();
    for (var j = i + k; j < releaseCode.length; j++) {
      final c = releaseCode[j];
      if ((c >= 0x30 && c <= 0x39) || c == 0x2c) {
        digits.writeCharCode(c);
      } else {
        break;
      }
    }
    return digits
        .toString()
        .split(',')
        .map(int.tryParse)
        .whereType<int>()
        .toSet();
  }
  return {};
}

/// "1.2 MB" style sizes for messages.
String humanSize(int bytes) {
  if (bytes < 1024) return '$bytes B';
  if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(0)} KB';
  return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MB';
}
