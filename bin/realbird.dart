import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:realbird_cli/src/commands.dart';
import 'package:realbird_cli/src/config.dart';
import 'package:realbird_cli/src/errors.dart';

Future<void> main(List<String> args) async {
  try {
    final env = Environment(
      project: Directory.current,
      users: UserStore.standard(),
      out: stdout.writeln,
    );
    await buildRunner(env).run(args);
  } on UsageException catch (e) {
    stderr.writeln(e);
    exitCode = 64;
  } on CliException catch (e) {
    stderr.writeln('Error: ${e.message}');
    exitCode = 1;
  }
}
