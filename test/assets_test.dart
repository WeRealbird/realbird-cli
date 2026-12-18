import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';
import 'package:realbird_cli/src/assets.dart';
import 'package:test/test.dart';

Uint8List b(String s) => Uint8List.fromList(utf8.encode(s));

void main() {
  test(
    'only changed or new assets travel; fonts are flagged for a release',
    () {
      final release = assetIndex({
        'assets/logo.png': b('old logo'),
        'assets/data.json': b('{}'),
        'fonts/MaterialIcons-Regular.otf': b('font v1'),
      });
      final changes = changedAssets(release, {
        'assets/logo.png': b('new logo'),
        'assets/data.json': b('{}'),
        'assets/new.json': b('[1]'),
        'fonts/MaterialIcons-Regular.otf': b('font v2'),
        'NOTICES.Z': b('changed but ignored'),
      });
      expect(
        changes.patchable.keys,
        unorderedEquals(['assets/logo.png', 'assets/new.json']),
      );
      expect(changes.needRelease, ['fonts/MaterialIcons-Regular.otf']);
    },
  );

  test('format 2 layout matches SPEC § 4.1', () {
    final code = Uint8List.fromList([0x52, 0x42, 0x50, 0x31, 0, 9, 9]);
    final archive = packAssets({'b.json': b('B'), 'a.png': b('AA')});
    // Entries sorted by path: a.png first.
    final d = ByteData.sublistView(archive);
    expect(d.getUint16(0, Endian.little), 5);
    expect(utf8.decode(archive.sublist(2, 7)), 'a.png');
    expect(d.getInt64(7, Endian.little), 2);
    expect(archive.sublist(15, 17), b('AA'));

    final patch = withAssets(code, archive);
    final h = ByteData.sublistView(patch);
    expect(patch.sublist(0, 5), [0x52, 0x42, 0x50, 0x31, 2]);
    expect(h.getInt64(5, Endian.little), code.length);
    expect(patch.sublist(13, 13 + code.length), code);
    expect(zlib.decode(patch.sublist(13 + code.length)), archive);
    expect(sha256.convert([...code, ...archive]).bytes.length, 32);
  });

  test('patch formats are read from the SDK marker in the release code', () {
    Uint8List code(String text) =>
        Uint8List.fromList([1, 2, ...text.codeUnits, 0, 3]);
    expect(declaredPatchFormats(code('realbird-patch-formats:0,1')), {0, 1});
    expect(declaredPatchFormats(code('realbird-patch-formats:0,1,2')), {
      0,
      1,
      2,
    });
    expect(declaredPatchFormats(code('nothing here')), isEmpty);
  });
}
