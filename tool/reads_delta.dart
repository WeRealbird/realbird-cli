// ignore_for_file: avoid_print
// Says whether a compiled release can apply difference patches: dart run tool/reads_delta.dart <libapp.so>...
import 'dart:io';

import 'package:realbird_cli/src/commands.dart';

void main(List<String> files) {
  for (final f in files) {
    print('${readsDeltaPatches(File(f).readAsBytesSync())}');
  }
}
