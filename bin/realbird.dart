import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:http/http.dart' as http;
import 'package:realbird_cli/src/commands.dart';
import 'package:realbird_cli/src/config.dart';
import 'package:realbird_cli/src/errors.dart';

/// Colours only on a terminal that supports them, and never with NO_COLOR set.
final bool _colour =
    stdout.supportsAnsiEscapes &&
    stdout.hasTerminal &&
    !Platform.environment.containsKey('NO_COLOR');

String _paint(String code, String text) =>
    _colour ? '\x1B[${code}m$text\x1B[0m' : text;

/// Highlights the outcome of each line: success in green, warnings in yellow.
void _print(String line) {
  final lower = line.toLowerCase();
  if (lower.startsWith('patch ') && lower.contains(' is live') ||
      lower.startsWith('done.') ||
      lower.startsWith('signed in') ||
      lower.startsWith('logged in')) {
    stdout.writeln(_paint('32', '✓ $line'));
  } else if (lower.contains('skipped') ||
      lower.startsWith('needs a new store release') ||
      lower.startsWith('not live yet') ||
      lower.contains('older realbird sdk') ||
      lower.contains('before asset patching')) {
    stdout.writeln(_paint('33', '! $line'));
  } else if (lower.startsWith('running ')) {
    stdout.writeln(_paint('2', line));
  } else {
    stdout.writeln(line);
  }
}

Future<void> main(List<String> args) async {
  try {
    final env = Environment(
      project: Directory.current,
      users: UserStore.standard(),
      out: _print,
    );
    await buildRunner(env).run(args);
  } on UsageException catch (e) {
    stderr.writeln(e);
    exitCode = 64;
  } on CliException catch (e) {
    stderr.writeln(_paint('31', '✗ ${e.message}'));
    exitCode = 1;
  } on SocketException catch (e) {
    stderr.writeln(
      _paint(
        '31',
        '✗ Cannot reach the Realbird server (${e.osError?.message ?? e.message}). '
            'Check your connection and try again.',
      ),
    );
    exitCode = 1;
  } on http.ClientException catch (e) {
    stderr.writeln(
      _paint(
        '31',
        '✗ The connection to the Realbird server failed: ${e.message}. Try again.',
      ),
    );
    exitCode = 1;
  }
}
