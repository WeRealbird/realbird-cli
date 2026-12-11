import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:realbird_cli/src/bindiff.dart';
import 'package:realbird_cli/src/commands.dart';
import 'package:test/test.dart';

Uint8List random(int length, int seed) {
  final r = Random(seed);
  return Uint8List.fromList(List.generate(length, (_) => r.nextInt(256)));
}

void main() {
  test('a patch rebuilds the new code exactly', () {
    final base = random(200000, 1);
    // Like recompiled code: a piece inserted, a piece removed, bytes changed here and there.
    final target = BytesBuilder()
      ..add(base.sublist(0, 50000))
      ..add(random(3000, 2))
      ..add(base.sublist(50000, 120000))
      ..add(base.sublist(125000));
    final bytes = target.takeBytes();
    for (var i = 1000; i < bytes.length; i += 997) {
      bytes[i] ^= 0x5a;
    }

    final patch = deltaPatch(base, bytes);
    expect(applyDeltaPatch(base, patch), bytes);
    expect(
      patch.length,
      lessThan(bytes.length ~/ 10),
      reason: 'only what changed is sent',
    );
    expect(patch.sublist(0, 5), [0x52, 0x42, 0x50, 0x31, 1]);
  });

  test('edge cases: identical, empty, unrelated, tiny', () {
    final base = random(5000, 3);
    for (final target in [
      base,
      Uint8List(0),
      random(4000, 4),
      Uint8List.fromList([1, 2, 3]),
    ]) {
      expect(applyDeltaPatch(base, deltaPatch(base, target)), target);
    }
    expect(applyDeltaPatch(Uint8List(0), deltaPatch(Uint8List(0), base)), base);
    expect(deltaPatch(base, base).length, lessThan(200));
  });

  test('a patch for another base or a damaged patch is refused', () {
    final base = random(5000, 5);
    final patch = deltaPatch(base, random(5000, 6));

    expect(
      () => applyDeltaPatch(random(5000, 7), patch),
      throwsFormatException,
    );
    expect(
      () => applyDeltaPatch(base, patch.sublist(0, patch.length - 20)),
      throwsFormatException,
    );
    expect(
      () => applyDeltaPatch(base, patch.sublist(0, 30)),
      throwsFormatException,
    );
    // A size that lies: the patch must not write past it.
    final lying = Uint8List.fromList(patch)
      ..[5] = 1
      ..[6] = 0
      ..[7] = 0;
    expect(() => applyDeltaPatch(base, lying), throwsFormatException);
  });

  test('real compiled code, when two builds are given', () {
    final a = Platform.environment['REALBIRD_TEST_BASE'],
        b = Platform.environment['REALBIRD_TEST_NEW'];
    if (a == null || b == null) return;
    final base = File(a).readAsBytesSync(), target = File(b).readAsBytesSync();
    final watch = Stopwatch()..start();
    final patch = deltaPatch(base, target);
    final full = zlib.encode(target).length;
    // ignore: avoid_print
    print(
      'code ${target.length} B, full patch $full B, difference patch ${patch.length} B, ${watch.elapsedMilliseconds} ms',
    );
    expect(applyDeltaPatch(base, patch), target);
  });

  test('difference patches only go to releases whose SDK reads them', () {
    final old = random(4000, 8);
    expect(readsDeltaPatches(old), isFalse);
    expect(readsDeltaPatches(Uint8List(0)), isFalse);

    for (final marker in [
      'realbird-patch-formats:0,1',
      'The patch blocks do not fit in the file.',
    ]) {
      final recent = Uint8List.fromList([
        ...old,
        ...marker.codeUnits,
        ...random(500, 9),
      ]);
      expect(readsDeltaPatches(recent), isTrue);
      // And what is sent then is the difference, far smaller than the code.
      final target = Uint8List.fromList(recent)..[100] ^= 1;
      final sent = smallestPatch(
        recent,
        target,
        Uint8List.fromList([
          ...const [0x52, 0x42, 0x50, 0x31, 0],
          ...zlib.encode(target),
        ]),
      );
      expect(sent[4], 1);
      expect(sent.length, lessThan(300));
    }
  });
}
