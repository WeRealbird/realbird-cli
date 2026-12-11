import 'dart:io';
import 'dart:typed_data';

import 'package:crypto/crypto.dart';

/// Binary difference patches: format 1 of SPEC § 4.1.
///
/// The file says how to rebuild the new code from the release code the device already
/// has, so it is far smaller than the code itself. It is applied like a bsdiff patch:
/// a list of (bytes to add to the base, bytes to copy as is, jump in the base).

const _magic = [0x52, 0x42, 0x50, 0x31, 1]; // "RBP1", format 1
const _headerLength = 61;

/// Length of the blocks used to find where a piece of the new code sits in the base.
const _block = 8;

/// One block of the base out of this many is indexed.
const _step = 2;

/// A run shorter than this is not worth a triple: it is sent as new bytes instead.
const _minRun = 32;

/// Bytes compared to decide that a piece resembles the base at a known offset, and how
/// many of them must be equal.
const _probe = 48;
const _probeEqual = 30;

/// Builds the patch that turns [base] into [target].
Uint8List deltaPatch(Uint8List base, Uint8List target) {
  final control = BytesBuilder(copy: false);
  final diff = BytesBuilder(copy: false);
  final extra = BytesBuilder(copy: false);

  var written = 0; // bytes of target already described
  var basePos = 0; // where the device's base pointer stands
  void triple(int add, int copy, int seek) {
    final bytes = ByteData(24)
      ..setInt64(0, add, Endian.little)
      ..setInt64(8, copy, Endian.little)
      ..setInt64(16, seek, Endian.little);
    control.add(bytes.buffer.asUint8List());
  }

  // What is waiting to be written as one triple: a run that resembles the base, then
  // bytes with no counterpart there.
  var runStart = 0, runBase = 0, runLength = 0;
  void flush(int copyUntil, int nextBase) {
    final added = Uint8List(runLength);
    for (var k = 0; k < runLength; k++) {
      added[k] = (target[runStart + k] - base[runBase + k]) & 0xff;
    }
    diff.add(added);
    final copyFrom = runStart + runLength;
    extra.add(Uint8List.sublistView(target, copyFrom, copyUntil));
    triple(runLength, copyUntil - copyFrom, nextBase - (runBase + runLength));
    basePos = nextBase;
    written = copyUntil;
  }

  final index = _index(base);
  final mask = index.length - 1;
  // Offsets (position in the base minus position in the new code) of the latest runs.
  // Code that moved as a whole keeps one of them, even where no block is identical.
  final offsets = <int>[0];
  var scan = 0;
  while (scan + _block <= target.length) {
    var from = -1;
    final candidate = index[_hash(target, scan) & mask];
    if (candidate >= 0 && _sameBlock(base, candidate, target, scan)) {
      from = candidate;
    } else if (scan & 7 == 0) {
      for (final offset in offsets) {
        final at = scan + offset;
        if (at >= 0 &&
            at + _probe <= base.length &&
            scan + _probe <= target.length &&
            _alike(base, at, target, scan)) {
          from = at;
          break;
        }
      }
    }
    if (from < 0) {
      scan++;
      continue;
    }
    // This piece is in the base. Grow the run backwards while bytes are equal...
    var start = scan;
    final floor = runStart + runLength;
    while (start > floor && from > 0 && target[start - 1] == base[from - 1]) {
      start--;
      from--;
    }
    // ...and forwards while it still resembles the base: compiled code that only moved
    // differs by a few address bytes, which cost almost nothing once compressed.
    final length = _resemblance(base, from, target, start);
    if (length < _minRun) {
      scan++;
      continue;
    }

    flush(start, from);
    runStart = start;
    runBase = from;
    runLength = length;
    scan = start + length;
    offsets
      ..remove(from - start)
      ..insert(0, from - start);
    if (offsets.length > 6) offsets.removeLast();
  }
  flush(target.length, runBase + runLength);
  assert(written == target.length && basePos >= 0);

  final controlZ = zlib.encode(control.takeBytes());
  final diffZ = zlib.encode(diff.takeBytes());
  final extraZ = zlib.encode(extra.takeBytes());
  final header = ByteData(_headerLength);
  for (var i = 0; i < _magic.length; i++) {
    header.setUint8(i, _magic[i]);
  }
  header.setInt64(5, target.length, Endian.little);
  final baseHash = sha256.convert(base).bytes;
  for (var i = 0; i < 32; i++) {
    header.setUint8(13 + i, baseHash[i]);
  }
  header
    ..setInt64(45, controlZ.length, Endian.little)
    ..setInt64(53, diffZ.length, Endian.little);

  return (BytesBuilder(copy: false)
        ..add(header.buffer.asUint8List())
        ..add(controlZ)
        ..add(diffZ)
        ..add(extraZ))
      .takeBytes();
}

/// Rebuilds the new code from [base] and a format 1 [patch], as a device does. Throws a
/// [FormatException] when the patch is damaged or was made for another base.
Uint8List applyDeltaPatch(Uint8List base, Uint8List patch) {
  Never bad(String why) => throw FormatException('Invalid patch: $why.');

  if (patch.length < _headerLength) bad('too short');
  for (var i = 0; i < _magic.length; i++) {
    if (patch[i] != _magic[i]) bad('not a format 1 patch');
  }
  final header = ByteData.sublistView(patch);
  final size = header.getInt64(5, Endian.little);
  final controlLength = header.getInt64(45, Endian.little);
  final diffLength = header.getInt64(53, Endian.little);
  if (size < 0 || controlLength < 0 || diffLength < 0) bad('negative size');
  if (_headerLength + controlLength + diffLength > patch.length)
    bad('truncated');

  final baseHash = sha256.convert(base).bytes;
  for (var i = 0; i < 32; i++) {
    if (patch[13 + i] != baseHash[i]) bad('made for another release');
  }

  final Uint8List control, diff, extra;
  try {
    var at = _headerLength;
    control = Uint8List.fromList(
      zlib.decode(Uint8List.sublistView(patch, at, at += controlLength)),
    );
    diff = Uint8List.fromList(
      zlib.decode(Uint8List.sublistView(patch, at, at += diffLength)),
    );
    extra = Uint8List.fromList(zlib.decode(Uint8List.sublistView(patch, at)));
  } on FormatException {
    bad('damaged content');
  }
  if (control.length % 24 != 0) bad('damaged control block');

  final triples = ByteData.sublistView(control);
  final out = Uint8List(size);
  var written = 0, basePos = 0, diffPos = 0, extraPos = 0;
  for (var at = 0; at < control.length; at += 24) {
    final add = triples.getInt64(at, Endian.little);
    final copy = triples.getInt64(at + 8, Endian.little);
    final seek = triples.getInt64(at + 16, Endian.little);
    if (add < 0 || copy < 0) bad('negative length');
    if (written + add + copy > size) bad('writes past the end');
    if (diffPos + add > diff.length || extraPos + copy > extra.length)
      bad('reads past a block');

    for (var k = 0; k < add; k++) {
      final p = basePos + k;
      final from = p >= 0 && p < base.length ? base[p] : 0;
      out[written + k] = (diff[diffPos + k] + from) & 0xff;
    }
    written += add;
    diffPos += add;
    basePos += add;

    out.setRange(written, written + copy, extra, extraPos);
    written += copy;
    extraPos += copy;
    basePos += seek;
  }
  if (written != size) bad('wrong size');
  return out;
}

/// Positions in [base] of one block out of [_step], by hash. -1 where there is none.
Int32List _index(Uint8List base) {
  var bits = 16;
  while (bits < 24 && (1 << bits) < base.length ~/ _step * 2) {
    bits++;
  }
  final table = Int32List(1 << bits)..fillRange(0, 1 << bits, -1);
  final mask = table.length - 1;
  for (var i = 0; i + _block <= base.length; i += _step) {
    table[_hash(base, i) & mask] = i;
  }
  return table;
}

int _hash(Uint8List bytes, int at) {
  var h = 0x811c9dc5;
  for (var k = 0; k < _block; k++) {
    h = ((h ^ bytes[at + k]) * 0x01000193) & 0xffffffff;
  }
  return h ^ (h >> 15);
}

bool _sameBlock(Uint8List a, int i, Uint8List b, int j) {
  for (var k = 0; k < _block; k++) {
    if (a[i + k] != b[j + k]) return false;
  }
  return true;
}

bool _alike(Uint8List base, int i, Uint8List target, int j) {
  var equal = 0;
  for (var k = 0; k < _probe; k++) {
    if (base[i + k] == target[j + k]) equal++;
  }
  return equal >= _probeEqual;
}

/// How far [target] from [j] keeps resembling [base] from [i]: the length where equal
/// bytes outweigh different ones the most (the scoring bsdiff uses).
int _resemblance(Uint8List base, int i, Uint8List target, int j) {
  final limit = base.length - i < target.length - j
      ? base.length - i
      : target.length - j;
  var score = 0, best = 0, bestLength = 0;
  for (var k = 0; k < limit; k++) {
    score += base[i + k] == target[j + k] ? 1 : -1;
    if (score > best) {
      best = score;
      bestLength = k + 1;
    } else if (score < best - 64) {
      break; // The two have diverged: stop here, another block will pick up.
    }
  }
  return bestLength;
}
