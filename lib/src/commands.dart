import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:args/command_runner.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;

import 'api_client.dart';
import 'assets.dart';
import 'bindiff.dart';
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
    Future<Map<String, Uint8List>> Function(
      Directory project,
      String platform,
      String? arch,
      void Function(String line) out,
    )?
    build,
    String? Function()? readLine,
    Future<Map<String, Uint8List>> Function(Directory project, String platform)?
    readAssets,
  }) : readAssets = readAssets ?? builtAssets,
       readLine = readLine ?? (() => stdin.readLineSync()),
       httpClient = httpClient ?? http.Client.new,
       flutterVersion = flutterVersion ?? detectFlutterVersion,
       diff = diff ?? fullPatch,
       build = build ?? flutterBuild;

  final Directory project;
  final UserStore users;
  final void Function(String line) out;
  final http.Client Function() httpClient;
  final Future<String> Function() flutterVersion;

  /// One line typed by the user, or null when there is no input.
  final String? Function() readLine;
  final Future<Uint8List> Function(File oldFile, File newFile) diff;

  /// The `flutter_assets/` files of the last build, by path.
  final Future<Map<String, Uint8List>> Function(
    Directory project,
    String platform,
  )
  readAssets;

  /// Compiles the app and returns its compiled Dart code for each architecture built.
  final Future<Map<String, Uint8List>> Function(
    Directory project,
    String platform,
    String? arch,
    void Function(String line) out,
  )
  build;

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
        'Code push for Flutter: ship Dart fixes to installed apps.',
      )
      ..addCommand(SignupCommand(env))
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

/// Packs the new compiled Dart code as a patch download (SPEC § 4.1): "RBP1", the
/// format byte, then the content.
///
/// Format 0 carries the whole new code, zlib-compressed. A binary diff against the
/// release (smaller downloads) will be another format byte, without protocol change.
Future<Uint8List> fullPatch(File oldFile, File newFile) async {
  final packed = BytesBuilder(copy: false)
    ..add(const [0x52, 0x42, 0x50, 0x31, 0])
    ..add(zlib.encode(await newFile.readAsBytes()));
  return packed.takeBytes();
}

/// Texts that only an SDK able to apply difference patches leaves in compiled code:
/// its declared marker (SPEC § 4.1), or a message of its first version that could.
const _deltaMarkers = [
  'realbird-patch-formats:0,1',
  'The patch blocks do not fit in the file.',
];

/// Whether the app compiled as [releaseCode] can apply difference patches (format 1).
bool readsDeltaPatches(Uint8List releaseCode) =>
    _deltaMarkers.any((marker) => _contains(releaseCode, marker.codeUnits));

bool _contains(Uint8List bytes, List<int> needle) {
  final first = needle.first;
  final last = bytes.length - needle.length;
  search:
  for (
    var i = bytes.indexOf(first);
    i >= 0 && i <= last;
    i = bytes.indexOf(first, i + 1)
  ) {
    for (var k = 1; k < needle.length; k++) {
      if (bytes[i + k] != needle[k]) continue search;
    }
    return true;
  }
  return false;
}

/// The difference patch (format 1) when it is smaller than [full], checked by applying
/// it here first: what devices rebuild must be the code compiled on this machine.
Uint8List smallestPatch(Uint8List base, Uint8List target, Uint8List full) {
  final delta = deltaPatch(base, target);
  final rebuilt = applyDeltaPatch(base, delta);
  if (sha256.convert(rebuilt) != sha256.convert(target)) {
    throw CliException(
      'The difference patch does not rebuild the new code. Send it without --delta.',
    );
  }
  return delta.length < full.length ? delta : full;
}

const _androidAbis = {
  'arm64-v8a': 'arm64',
  'armeabi-v7a': 'arm',
  'x86_64': 'x64',
};

/// Builds the release APK with the Flutter on PATH and reads the compiled Dart code
/// (`libapp.so`) of each architecture out of it.
Future<Map<String, Uint8List>> flutterBuild(
  Directory project,
  String platform,
  String? arch,
  void Function(String line) out,
) async {
  if (platform != 'android') {
    throw PlatformUnavailable(
      'iOS is coming soon. Android is available today.',
    );
  }

  final args = [
    'build',
    'apk',
    '--release',
    if (arch != null) ...['--target-platform', 'android-$arch'],
  ];
  out('Running flutter ${args.join(' ')} ...');
  final ProcessResult result;
  try {
    result = await Process.run(
      'flutter',
      args,
      workingDirectory: project.path,
      runInShell: true,
    );
  } on ProcessException {
    throw CliException('Cannot run `flutter`. Is it on your PATH?');
  }
  if (result.exitCode != 0) {
    throw CliException(
      'flutter build failed:\n${result.stdout}\n${result.stderr}'.trim(),
    );
  }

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
  if (!apk.existsSync())
    throw CliException('Build output not found: ${apk.path}');

  final found = <String, Uint8List>{};
  for (final file in ZipDecoder().decodeBytes(await apk.readAsBytes())) {
    final parts = file.name.split('/');
    if (parts.length == 3 && parts[0] == 'lib' && parts[2] == 'libapp.so') {
      final name = _androidAbis[parts[1]];
      if (name != null) found[name] = file.readBytes()!;
    }
  }
  if (found.isEmpty)
    throw CliException('No compiled Dart code (libapp.so) in ${apk.path}.');
  out('Built ${apk.path}');
  return found;
}

/// The hosted Realbird service: where the CLI signs in when no --server is given.
const defaultServer = hostedServer;

abstract class _RealbirdCommand extends Command<void> {
  _RealbirdCommand(this.env);

  final Environment env;

  /// The compiled Dart code to send, by architecture: the file given with --artifact,
  /// or what building the app here produces.
  Future<Map<String, Uint8List>> artifacts(String platform) async {
    final arch = argResults!.option('arch');
    if (arch != null && !_archs[platform]!.contains(arch)) {
      usageException('$platform supports: ${_archs[platform]!.join(', ')}.');
    }
    if (argResults!.option('artifact') != null) {
      return {arch ?? 'arm64': await existingFile('artifact').readAsBytes()};
    }
    return env.build(env.project, platform, arch, env.out);
  }

  /// The platforms asked for: `android`, `ios`, both, or `all`. Each one is sent on its
  /// own: an app may ship and patch one platform without the other.
  List<String> platforms() {
    final rest = argResults!.rest;
    final asked = rest.contains('all')
        ? _archs.keys.toList()
        : rest.toSet().toList();
    if (asked.isEmpty || asked.any((name) => !_archs.containsKey(name))) {
      usageException('Give the platform: android, ios, or all for both.');
    }
    if (asked.length > 1) {
      for (final option in [
        'arch',
        'artifact',
        if (argParser.options.containsKey('diff')) 'diff',
      ]) {
        if (argResults!.option(option) != null) {
          usageException('--$option works with one platform at a time.');
        }
      }
    }
    return asked;
  }

  /// iOS is not available yet: with several platforms it is skipped, alone it is an error.
  Future<Map<String, Uint8List>?> artifactsOrSkip(
    String platform, {
    required bool alone,
  }) async {
    try {
      return await artifacts(platform);
    } on PlatformUnavailable catch (e) {
      if (alone) throw CliException(e.message);
      env.out('$platform: skipped. ${e.message}');
      return null;
    }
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
        help: 'Only this CPU architecture. Defaults to every architecture of the build\n(arm64 with --artifact).',
      )
      ..addOption(
        'artifact',
        valueHelp: 'file',
        help: 'Compiled Dart code to send (libapp.so on Android), instead of building the app here.',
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
        defaultsTo: defaultServer,
        valueHelp: 'url',
        help: 'Address of the server. Give it only for a server you host yourself.',
      )
      ..addOption(
        'token',
        help: 'API token. Defaults to REALBIRD_TOKEN, else it is read from standard input.',
      );
  }

  @override
  String get name => 'login';

  @override
  String get description => 'Sign in with an API token you already have.';

  @override
  Future<void> run() async {
    final baseUrl = normalizeBaseUrl(argResults!.option('server')!);
    var token =
        argResults!.option('token') ?? Platform.environment['REALBIRD_TOKEN'];
    if (token == null || token.isEmpty) {
      env.out('Paste your API token, then press Enter:');
      token = env.readLine()?.trim();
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

class SignupCommand extends _RealbirdCommand {
  SignupCommand(super.env) {
    argParser
      ..addOption(
        'server',
        defaultsTo: defaultServer,
        valueHelp: 'url',
        help: 'Address of the server. Give it only for a server you host yourself.',
      )
      ..addOption('email', help: 'Your email address. Asked for when omitted.')
      ..addOption(
        'code',
        help:
            'The code received by email, to finish a sign-up started earlier.',
      );
  }

  @override
  String get name => 'signup';

  @override
  String get description =>
      'Create an account (or sign in again) with your email address.\n'
      'The server emails a code; typing it here saves your API token.';

  @override
  Future<void> run() async {
    final baseUrl = normalizeBaseUrl(argResults!.option('server')!);
    final api = env.api(Credentials(baseUrl: baseUrl, token: ''));
    try {
      var email = argResults!.option('email');
      if (email == null || email.isEmpty) {
        env.out('Your email address:');
        email = env.readLine()?.trim();
      }
      if (email == null || email.isEmpty) throw CliException('No email given.');

      var code = argResults!.option('code');
      try {
        if (code == null || code.isEmpty) {
          await api.requestSignup(email);
          env.out('A code was sent to $email. Type it here, then press Enter:');
          code = env.readLine()?.trim();
        }
        if (code == null || code.isEmpty) {
          throw CliException(
            'No code given. Finish later with: realbird signup --server $baseUrl --email $email --code <code>',
          );
        }
        final token = await api.verifySignup(email, code);
        env.users.saveCredentials(Credentials(baseUrl: baseUrl, token: token));
      } on ApiError catch (e) {
        if (e.code == 'signup_disabled') {
          throw CliException(
            '$baseUrl does not accept sign-ups. Ask its administrator for a token, then run `realbird login`.',
          );
        }
        if (e.code == 'invalid_code') {
          throw CliException(
            'This code is wrong or expired. Run the command again for a new one.',
          );
        }
        if (e.status == 429) {
          throw CliException(
            'Too many tries. Wait a few minutes, then try again.',
          );
        }
        rethrow;
      }
      env.out('Signed in to $baseUrl as $email.');
    } finally {
      api.close();
    }
  }
}

class InitCommand extends _RealbirdCommand {
  InitCommand(super.env) {
    argParser
      ..addOption(
        'name',
        help: 'App name. Defaults to the project folder name.',
      )
      ..addOption(
        'app-id',
        help:
            'Link this project to an app that already exists (created in the dashboard, '
            'or on another computer) instead of creating one.',
      );
  }

  @override
  String get name => 'init';

  @override
  String get description =>
      'Register this Flutter project and create its signing key.';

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
      final existingId = argResults!.option('app-id');
      final String appId, name;
      final PatchSigner signer;
      if (existingId != null) {
        final Map<String, dynamic> app;
        try {
          app = await api.getApp(existingId);
        } on ApiError catch (e) {
          if (e.status != 404) rethrow;
          throw CliException(
            'No app $existingId in your account. Check the ID in the dashboard, or ask an owner to invite you.',
          );
        }
        if (app['role'] == 'viewer') {
          throw CliException(
            'You can only view this app. Ask an owner for the developer role to release and patch it.',
          );
        }
        appId = existingId;
        name = app['name'] as String;
        if (env.users.keyFile(appId).existsSync()) {
          signer = await env.users.loadKey(appId);
        } else if ((await api.listReleases(appId)).isNotEmpty) {
          throw CliException(
            'This app already has releases, signed with a key that is not on this computer.\n'
            'Copy the key file from the computer that created the app to ${env.users.keyFile(appId).path}, then run this again.',
          );
        } else {
          signer = await PatchSigner.generate();
          await env.users.saveKey(appId, signer);
        }
      } else {
        name =
            argResults!.option('name') ??
            p.basename(p.absolute(env.project.path));
        appId = (await api.createApp(name))['app_id'] as String;
        signer = await PatchSigner.generate();
        await env.users.saveKey(appId, signer);
      }
      ProjectConfig(
        appId: appId,
        baseUrl: credentials.baseUrl,
        publicKey: signer.publicKeyBase64,
      ).save(env.project);

      env
        ..out(
          existingId != null
              ? 'Linked to app "$name": $appId'
              : 'App "$name" created: $appId',
        )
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
  String get description => 'List your apps.';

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
      'Send a store release. It becomes the base of later patches.';

  @override
  String get invocation => 'realbird release <android|ios|all>';

  @override
  Future<void> run() async {
    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final flutter = await flutterVersion();
    final asked = platforms();
    final builds = <String, Map<String, Uint8List>>{};
    for (final platform in asked) {
      final built = await artifactsOrSkip(platform, alone: asked.length == 1);
      if (built != null) builds[platform] = built;
    }
    if (builds.isEmpty) throw CliException('Nothing to send.');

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

      for (final MapEntry(key: platform, value: built) in builds.entries) {
        for (final MapEntry(key: arch, value: bytes) in built.entries) {
          final sent = await api.putReleaseArtifact(
            config.appId,
            version,
            platform,
            arch,
            bytes,
          );
          env.out(
            'Release $version ($platform/$arch) sent: ${humanSize(sent['size'] as int)}.',
          );
        }
        if (argResults!.option('artifact') == null) {
          final assets = await env.readAssets(env.project, platform);
          if (assets.isNotEmpty) {
            try {
              await api.putReleaseAssets(
                config.appId,
                version,
                platform,
                assetIndex(assets),
              );
            } on ApiError catch (e) {
              if (e.status != 404) rethrow;
              env.out(
                'This server does not keep asset lists yet: patches will carry code only.',
              );
              continue;
            }
            env.out(
              'Asset list saved (${assets.length} files): patches can now update images, animations and data files.',
            );
          }
        }
      }
      env.out(
        'Done. Publish this exact build to the store, then fix bugs with `realbird patch ${builds.keys.length == 1 ? builds.keys.single : 'all'}`.',
      );
    } finally {
      api.close();
    }
  }
}

class PatchCommand extends _RealbirdCommand {
  bool _toldOlderSdk = false;

  PatchCommand(super.env) {
    addBuildOptions();
    argParser
      ..addOption(
        'diff',
        valueHelp: 'file',
        help: 'A ready-made patch file, instead of packing it here.',
      )
      ..addFlag(
        'delta',
        help:
            'Send only what changed since the release: a much smaller download.\n'
            'On by default when the release embeds a Realbird SDK that reads this format.',
      )
      ..addFlag(
        'skip-assets',
        negatable: false,
        help: 'Send the code only, even if assets changed since the release.',
      )
      ..addFlag(
        'dry-run',
        negatable: false,
        help: 'Show what the patch would contain and its size, without sending it.',
      )
      ..addFlag(
        'activate',
        defaultsTo: true,
        help: 'Put the patch live as soon as it is sent.',
      );
  }

  @override
  String get name => 'patch';

  @override
  String get description =>
      'Send a Dart fix for the current release.\n'
      'Patch one platform, or both at once with `all`: each platform is patched on its own.\n\n'
      'realbird patch activate <number> puts live a patch sent with --no-activate.\n'
      'realbird patch rollback <number> withdraws a patch.';

  @override
  String get invocation => 'realbird patch <android|ios|all>';

  @override
  Future<void> run() async {
    final rest = argResults!.rest;
    if (rest.isNotEmpty && rest.first == 'rollback')
      return _rollback(rest.skip(1).toList());
    if (rest.isNotEmpty && rest.first == 'activate')
      return _activate(rest.skip(1).toList());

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
    final asked = platforms();
    final builds = <String, Map<String, Uint8List>>{};
    for (final platform in asked) {
      final built = await artifactsOrSkip(platform, alone: asked.length == 1);
      if (built != null) builds[platform] = built;
    }
    if (builds.isEmpty) throw CliException('Nothing to send.');
    if (argResults!.option('diff') != null &&
        builds.values.single.length != 1) {
      usageException('--diff holds one architecture: give --arch too.');
    }

    final api = env.api();
    final tmp = await Directory.systemTemp.createTemp('realbird-patch');
    try {
      final dryRun = argResults!.flag('dry-run');
      try {
        await api.getRelease(config.appId, version);
      } on ApiError catch (e) {
        if (e.code != 'release_not_found') rethrow;
        throw CliException(
          'No release $version yet.\n'
          'A patch keeps the version of the release installed on phones: set `version:` in '
          'pubspec.yaml back to that release. To ship $version as a new version, run '
          '`realbird release ${builds.keys.length == 1 ? builds.keys.single : 'all'}` first.',
        );
      }
      final number = dryRun
          ? 0
          : (await api.createPatch(config.appId, version, flutter))['number']
                as int;
      var missing = <String>[];

      for (final MapEntry(key: platform, value: built) in builds.entries) {
        final archive = await _changedAssets(
          api,
          config.appId,
          version,
          platform,
        );
        for (final MapEntry(key: arch, value: newBytes) in built.entries) {
          Uint8List diff;
          Uint8List? releaseCode;
          if (argResults!.option('diff') != null) {
            diff = await existingFile('diff').readAsBytes();
          } else {
            final base = await api.getReleaseArtifact(
              config.appId,
              version,
              platform,
              arch,
            );
            if (sha256.convert(base.bytes).toString() != base.sha256) {
              throw CliException(
                'The release artifact was corrupted in transit. Try again.',
              );
            }
            releaseCode = base.bytes;
            final baseFile = File(p.join(tmp.path, 'release-$arch.bin'))
              ..writeAsBytesSync(base.bytes);
            final newFile = File(p.join(tmp.path, 'new-$arch.bin'))
              ..writeAsBytesSync(newBytes);
            // What the installed app can read is in the release itself, not in the
            // project as it stands today.
            final readsDelta = readsDeltaPatches(base.bytes);
            if (!readsDelta && !_toldOlderSdk) {
              _toldOlderSdk = true;
              env.out(
                'This release embeds an older Realbird SDK: sending the full code. '
                'Update the SDK and release again for much smaller patches.',
              );
            }
            final delta = argResults!.wasParsed('delta')
                ? argResults!.flag('delta')
                : readsDelta;
            diff = delta
                ? smallestPatch(
                    base.bytes,
                    newBytes,
                    await env.diff(baseFile, newFile),
                  )
                : await env.diff(baseFile, newFile);
          }

          // What devices will run once the patch is unpacked: the code compiled here,
          // exactly, followed by the assets when there are some (SPEC § 4.1, format 2).
          var artifactSha256 = sha256.convert(newBytes).toString();
          if (archive != null) {
            if (releaseCode != null &&
                !declaredPatchFormats(releaseCode).contains(2)) {
              throw CliException(
                'Assets changed, but the app installed on phones uses a Realbird SDK that cannot receive them.\n'
                'Update the realbird package (flutter pub upgrade realbird) and publish a new release, '
                'or send the code alone with --skip-assets.',
              );
            }
            diff = withAssets(diff, archive);
            artifactSha256 = sha256.convert([
              ...newBytes,
              ...archive,
            ]).toString();
          }
          if (dryRun) {
            env.out(
              '$platform/$arch: ${humanSize(diff.length)} to download${archive == null ? '' : ', assets included'}.',
            );
            continue;
          }
          final signature = await signer.sign(
            PatchIdentity(
              appId: config.appId,
              releaseVersion: version,
              platform: platform,
              arch: arch,
              patchNumber: number,
              artifactSha256: artifactSha256,
            ),
          );

          final sent = await api.putPatchArtifact(
            config.appId,
            version,
            number,
            platform,
            arch,
            diff,
            downloadSha256: sha256.convert(diff).toString(),
            artifactSha256: artifactSha256,
            signature: signature,
          );
          env.out(
            'Patch $number for $version ($platform/$arch) sent: ${humanSize(sent['download_size'] as int)}, signed.',
          );
          missing = (sent['missing_targets'] as List).cast<String>();
        }
      }

      if (dryRun) {
        env.out('Dry run: nothing was sent.');
      } else if (missing.isNotEmpty) {
        env.out(
          'Not live yet: still missing ${missing.join(', ')}. A patch covers every architecture of its platform.',
        );
      } else if (argResults!.flag('activate')) {
        await api.activatePatch(config.appId, version, number);
        env.out('Patch $number is live on ${builds.keys.join(' and ')}.');
      } else {
        env.out('Patch $number is complete but not active (--no-activate).');
      }
    } finally {
      api.close();
      await tmp.delete(recursive: true);
    }
  }

  /// The asset archive to add to this platform's patch, or null when no patchable asset
  /// changed since the release (SPEC § 4.5). Explains what it finds.
  Future<Uint8List?> _changedAssets(
    ApiClient api,
    String appId,
    String version,
    String platform,
  ) async {
    if (argResults!.option('artifact') != null ||
        argResults!.option('diff') != null) {
      return null;
    }
    final current = await env.readAssets(env.project, platform);
    if (current.isEmpty) return null;
    final index = await api.getReleaseAssets(appId, version, platform);
    if (index == null) {
      env.out(
        'Release $version was sent before asset patching: only the code is compared. '
        'Your next release will allow asset changes in patches.',
      );
      return null;
    }
    final changes = changedAssets(index, current);
    if (changes.needRelease.isNotEmpty) {
      env.out(
        'Needs a new store release, not sent: ${changes.needRelease.take(5).join(', ')}'
        '${changes.needRelease.length > 5 ? ' and ${changes.needRelease.length - 5} more' : ''} (fonts and shaders).',
      );
    }
    if (changes.patchable.isEmpty) return null;
    final size = changes.patchable.values.fold(0, (a, b) => a + b.length);
    final names = changes.patchable.keys.toList()..sort();
    if (argResults!.flag('skip-assets')) {
      env.out('${names.length} changed assets left out (--skip-assets).');
      return null;
    }
    if (names.length > maxAssetFiles || size > maxAssetBytes) {
      throw CliException(
        '${names.length} assets changed (${humanSize(size)}): a patch carries at most $maxAssetFiles files and ${humanSize(maxAssetBytes)}. '
        'Publish a new release, or use --skip-assets.',
      );
    }
    env.out(
      'Assets: ${names.length} changed (${humanSize(size)}): ${names.take(5).join(', ')}${names.length > 5 ? ', ...' : ''}',
    );
    return packAssets(changes.patchable);
  }

  /// Puts live a patch sent earlier with --no-activate.
  Future<void> _activate(List<String> args) async {
    final number = args.length == 1 ? int.tryParse(args.first) : null;
    if (number == null || number < 1)
      usageException('Usage: realbird patch activate <number>');

    final config = ProjectConfig.load(env.project);
    final version = readPubspecVersion(env.project);
    final api = env.api();
    try {
      await api.activatePatch(config.appId, version, number);
      env.out('Patch $number of $version is live.');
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
