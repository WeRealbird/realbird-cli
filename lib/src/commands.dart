import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'config.dart';
import 'errors.dart';
import 'signing.dart';

const _archs = {
  'android': ['arm64', 'arm', 'x64'],
  'ios': ['arm64'],
};

/// Everything a command touches outside its arguments, so tests can replace it.
class Environment {
  Environment({
    required this.project,
    required this.users,
    required this.out,
    http.Client Function()? httpClient,
    Future<String> Function()? flutterVersion,
    Future<Uint8List> Function(File oldFile, File newFile)? diff,
  }) : httpClient = httpClient ?? http.Client.new,
       flutterVersion = flutterVersion ?? detectFlutterVersion,
       diff = diff ?? externalBsdiff;

  final Directory project;
  final UserStore users;
  final void Function(String line) out;
  final http.Client Function() httpClient;
  final Future<String> Function() flutterVersion;
  final Future<Uint8List> Function(File oldFile, File newFile) diff;

  ApiClient api([Credentials? credentials]) {
    final c = credentials ?? users.loadCredentials();
    return ApiClient(
      baseUrl: c.baseUrl,
      token: c.token,
      httpClient: httpClient(),
    );
  }
}

CommandRunner<void> buildRunner(Environment env) =>
    CommandRunner<void>(
        'realbird',
        'Open source, self-hostable code push for Flutter.',
      )
      ..addCommand(LoginCommand(env))
      ..addCommand(InitCommand(env))
      ..addCommand(AppsCommand(env))
      ..addCommand(ReleaseCommand(env))
      ..addCommand(PatchCommand(env));

/// The Flutter version on PATH, e.g. "3.50.2". A patch must use the release's version.
Future<String> detectFlutterVersion() async {
  try {
    final result = await Process.run('flutter', [
      '--version',
      '--machine',
    ], runInShell: true);
    if (result.exitCode == 0) {
      final version = (jsonDecode(
        result.stdout as String,
      ) as Map<String, dynamic>)['frameworkVersion'];
      if (version is String && version.isNotEmpty) return version;
    }
  } on Object {
    // Fall through to the error below.
  }
  throw CliException(
    'Cannot detect the Flutter version. Is `flutter` on your PATH? You can pass --flutter-version.',
  );
}

/// Produces a bsdiff patch with an external `bsdiff` tool (REALBIRD_BSDIFF or PATH).
///
/// Temporary: the CLI will ship its own diff once the engine side settles the exact format.
Future<Uint8List> externalBsdiff(File oldFile, File newFile) async {
  final tool = Platform.environment['REALBIRD_BSDIFF'] ?? 'bsdiff';
  final tmp = await Directory.systemTemp.createTemp('realbird-diff');
  try {
    final output = File(p.join(tmp.path, 'out.patch'));
    final ProcessResult result;
    try {
      result = await Process.run(tool, [
        oldFile.path,
        newFile.path,
        output.path,
      ]);
    } on ProcessException {
      throw CliException(
        'No `bsdiff` tool found. Install bsdiff, set REALBIRD_BSDIFF to its path, '
        'or pass a ready-made diff with --diff.',
      );
    }
    if (result.exitCode != 0 || !output.existsSync()) {
      throw CliException('bsdiff failed: ${result.stderr}'.trim());
    }
    return await output.readAsBytes();
  } finally {
    await tmp.delete(recursive: true);
  }
}

abstract class _RealbirdCommand extends Command<void> {
  _RealbirdCommand(this.env);

  final Environment env;

  /// Checks the platform and arch arguments and returns them.
  ({String platform, String arch}) target() {
    final rest = argResults!.rest;
    if (rest.length != 1 || !_archs.containsKey(rest.first)) {
      usageException('Give one platform: android or ios.');
    }
    final platform = rest.first;
    final arch = argResults!.option('arch')!;
    if (!_archs[platform]!.contains(arch)) {
      usageException('$platform supports: ${_archs[platform]!.join(', ')}.');
    }
    return (platform: platform, arch: arch);
  }

  File existingFile(String option) {
    final path = argResults!.option(option);
    if (path == null) usageException('--$option is required.');
    final file = File(path);
    if (!file.existsSync()) throw CliException('File not found: $path');
    return file;
  }

  Future<String> flutterVersion() async =>
      argResults!.option('flutter-version') ?? await env.flutterVersion();

  void addBuildOptions() {
    argParser
      ..addOption(
        'arch',
        defaultsTo: 'arm64',
        help: 'CPU architecture of the artifact.',
      )
      ..addOption(
        'artifact',
        valueHelp: 'file',
        help: 'Compiled Dart code to send (libapp.so on Android).\nTemporary: the CLI will build it itself once the Realbird engine exists.',
      )
      ..addOption(
        'flutter-version',
        help: 'Defaults to the Flutter on your PATH.',
      );
  }
}

class LoginCommand extends _RealbirdCommand {
  LoginCommand(super.env) {
    argParser
      ..addOption(
        'server',
        mandatory: true,
        valueHelp: 'url',
        help: 'Address of your realbird-server.',
      )
      ..addOption(
        'token',
        help: 'API token. Defaults to REALBIRD_TOKEN, else it is read from standard input.',
      );
  }

  @override
  String get name => 'login';

  @override
  String get description =>
      'Save the address and API token of your realbird-server.';

  @override
  Future<void> run() async {
    final baseUrl = normalizeBaseUrl(argResults!.option('server')!);
    var token =
        argResults!.option('token') ?? Platform.environment['REALBIRD_TOKEN'];
    if (token == null || token.isEmpty) {
      env.out('Paste your API token, then press Enter:');
      token = stdin.readLineSync()?.trim();
    }
    if (token == null || token.isEmpty) throw CliException('No token given.');

    final credentials = Credentials(baseUrl: baseUrl, token: token);
    final api = env.api(credentials);
    try {
      await api.listApps(); // Proves both the address and the token before saving them.
    } on ApiError catch (e) {
      if (e.status == 401) throw CliException('$baseUrl refused this token.');
      rethrow;
    } finally {
      api.close();
    }

    env.users.saveCredentials(credentials);
    env.out('Logged in to $baseUrl.');
  }
}

class InitCommand extends _RealbirdCommand {
  InitCommand(super.env) {
    argParser.addOption(
      'name',
      help: 'App name on the server. Defaults to the project folder name.',
    );
  }

  @override
  String get name => 'init';

  @override
  String get description =>
      'Register this Flutter project on your server and create its signing key.';

  @override
  Future<void> run() async {
    readPubspecVersion(env.project); // Fails early outside a Dart project.
    if (ProjectConfig.fileIn(env.project).existsSync()) {
      throw CliException(
        '${ProjectConfig.fileName} already exists: this project is already set up.',
      );
    }

    final credentials = env.users.loadCredentials();
    final api = env.api(credentials);
    try {
      final name =
          argResults!.option('name') ??
          p.basename(p.absolute(env.project.path));
      final app = await api.createApp(name);
      final appId = app['app_id'] as String;

      final signer = await PatchSigner.generate();
      await env.users.saveKey(appId, signer);
      ProjectConfig(
        appId: appId,
        baseUrl: credentials.baseUrl,
        publicKey: signer.publicKeyBase64,
      ).save(env.project);

      env
        ..out('App "$name" created: $appId')
        ..out('Wrote ${ProjectConfig.fileName} (safe to commit).')
        ..out('')
        ..out('Private signing key: ${env.users.keyFile(appId).path}')
        ..out(
          'Back it up now. It is not on the server and cannot be recovered: without it,',
        )
        ..out('apps already published will refuse every future patch.');
    } finally {
      api.close();
    }
  }
}

class AppsCommand extends _RealbirdCommand {
  AppsCommand(super.env);

  @override
  String get name => 'apps';

  @override
  String get description => 'List the apps on your server.';

  @override
  Future<void> run() async {
    final api = env.api();
    try {
      final apps = await api.listApps();
      if (apps.isEmpty)
        env.out('No app yet. Run `realbird init` in a Flutter project.');
      for (final app in apps) {
        env.out('${app['app_id']}  ${app['name']}');
      }
    } finally {
      api.close();
    }
  }
}

class ReleaseCommand extends _RealbirdCommand {
  ReleaseCommand(super.env) {
    addBuildOptions();
  }

  @override
  String get name => 'release';

  @override
  String get description =>
      'Send a store release to your server. It becomes the base of later patches.';

  @override
  String get invocation => 'realbird release <android|ios> --artifact <file>';

  @override
  Future<void> run() async {
    final t = target();
    final artifact = existingFile('artifact');
    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final flutter = await flutterVersion();

    final api = env.api();
    try {
      try {
        await api.createRelease(config.appId, version, flutter);
      } on ApiError catch (e) {
        if (e.code != 'release_exists') rethrow;
        // The other platform created it first: both must come from the same Flutter.
        final existing = await api.getRelease(config.appId, version);
        if (existing['flutter_version'] != flutter) {
          throw CliException(
            'Release $version was created with Flutter ${existing['flutter_version']}, but this build uses $flutter.',
          );
        }
      }

      final sent = await api.putReleaseArtifact(
        config.appId,
        version,
        t.platform,
        t.arch,
        await artifact.readAsBytes(),
      );
      env.out(
        'Release $version (${t.platform}/${t.arch}) sent: ${sent['size']} bytes, sha256 ${sent['sha256']}.',
      );
    } finally {
      api.close();
    }
  }
}

class PatchCommand extends _RealbirdCommand {
  PatchCommand(super.env) {
    addBuildOptions();
    argParser
      ..addOption(
        'diff',
        valueHelp: 'file',
        help: 'A ready-made bsdiff of the release artifact, instead of computing it.',
      )
      ..addFlag(
        'activate',
        defaultsTo: true,
        help:
            'Activate the patch once every platform of the release is covered.',
      );
  }

  @override
  String get name => 'patch';

  @override
  String get description =>
      'Send a Dart fix for the current release.\n'
      'The patch goes live only when every platform of the release has it.\n\n'
      'realbird patch activate <number> puts live a patch sent with --no-activate.\n'
      'realbird patch rollback <number> withdraws a patch.';

  @override
  String get invocation => 'realbird patch <android|ios> --artifact <file>';

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.isNotEmpty && rest.first == 'rollback')
      return _rollback(rest.skip(1).toList());
    if (rest.isNotEmpty && rest.first == 'activate')
      return _activate(rest.skip(1).toList());

    final t = target();
    final artifact = existingFile('artifact');
    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final flutter = await flutterVersion();
    final signer = await env.users.loadKey(config.appId);
    if (signer.publicKeyBase64 != config.publicKey) {
      throw CliException(
        'The private key on this machine does not match public_key in ${ProjectConfig.fileName}.\n'
        'Published apps would reject this patch.',
      );
    }

    final api = env.api();
    final tmp = await Directory.systemTemp.createTemp('realbird-patch');
    try {
      final patch = await api.createPatch(config.appId, version, flutter);
      final number = patch['number'] as int;

      final newBytes = await artifact.readAsBytes();
      final Uint8List diff;
      if (argResults!.option('diff') != null) {
        diff = await existingFile('diff').readAsBytes();
      } else {
        final base = await api.getReleaseArtifact(
          config.appId,
          version,
          t.platform,
          t.arch,
        );
        if (sha256.convert(base.bytes).toString() != base.sha256) {
          throw CliException(
            'The release artifact was corrupted in transit. Try again.',
          );
        }
        final baseFile = File(p.join(tmp.path, 'release.bin'))
          ..writeAsBytesSync(base.bytes);
        diff = await env.diff(baseFile, artifact);
      }

      // What devices will run after applying the diff: the code compiled here, exactly.
      final artifactSha256 = sha256.convert(newBytes).toString();
      final signature = await signer.sign(
        PatchIdentity(
          appId: config.appId,
          releaseVersion: version,
          platform: t.platform,
          arch: t.arch,
          patchNumber: number,
          artifactSha256: artifactSha256,
        ),
      );

      final sent = await api.putPatchArtifact(
        config.appId,
        version,
        number,
        t.platform,
        t.arch,
        diff,
        downloadSha256: sha256.convert(diff).toString(),
        artifactSha256: artifactSha256,
        signature: signature,
      );
      env.out(
        'Patch $number for $version (${t.platform}/${t.arch}) sent: ${sent['download_size']} bytes, signed.',
      );

      final missing = (sent['missing_targets'] as List).cast<String>();
      if (missing.isNotEmpty) {
        env.out(
          'Not live yet: still missing ${missing.join(', ')}. Android and iOS go out together.',
        );
      } else if (argResults!.flag('activate')) {
        await api.activatePatch(config.appId, version, number);
        env.out('Patch $number is live on every platform of this release.');
      } else {
        env.out('Patch $number is complete but not active (--no-activate).');
      }
    } finally {
      api.close();
      await tmp.delete(recursive: true);
    }
  }

  /// Puts live a patch sent earlier with --no-activate. The server refuses while a
  /// platform of the release is missing, so parity holds here too.
  Future<void> _activate(List<String> args) async {
    final number = args.length == 1 ? int.tryParse(args.first) : null;
    if (number == null || number < 1)
      usageException('Usage: realbird patch activate <number>');

    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final api = env.api();
    try {
      await api.activatePatch(config.appId, version, number);
      env.out(
        'Patch $number of $version is live on every platform of this release.',
      );
    } finally {
      api.close();
    }
  }

  Future<void> _rollback(List<String> args) async {
    final number = args.length == 1 ? int.tryParse(args.first) : null;
    if (number == null || number < 1)
      usageException('Usage: realbird patch rollback <number>');

    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final api = env.api();
    try {
      await api.rollbackPatch(config.appId, version, number);
      env.out(
        'Patch $number of $version is withdrawn. Devices drop it at their next check.',
      );
    } finally {
      api.close();
    }
  }
}
