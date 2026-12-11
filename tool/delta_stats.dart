// ignore_for_file: avoid_print
// Prints what a difference patch is made of: dart run tool/delta_stats.dart <base> <new>
import 'dart:io';
import 'dart:typed_data';

import 'package:realbird_cli/src/bindiff.dart';

void main(List<String> a) {
  final base = File(a[0]).readAsBytesSync(),
      target = File(a[1]).readAsBytesSync();
  final p = deltaPatch(base, target);
  final h = ByteData.sublistView(p);
  final c = h.getInt64(45, Endian.little), d = h.getInt64(53, Endian.little);
  final control = zlib.decode(p.sublist(61, 61 + c));
  final diff = zlib.decode(p.sublist(61 + c, 61 + c + d));
  final extra = zlib.decode(p.sublist(61 + c + d));
  print(
    'patch ${p.length} | control ${control.length ~/ 24} triples -> $c B | diff ${diff.length} B (${diff.where((b) => b != 0).length} non-zero) -> $d B | extra ${extra.length} B -> ${p.length - 61 - c - d} B',
  );
}
