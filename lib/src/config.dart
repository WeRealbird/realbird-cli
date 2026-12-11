import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:yaml/yaml.dart';

import 'errors.dart';
import 'signing.dart';

/// realbird.yaml at the root of a Flutter project (SPEC § 5).
/// The hosted Realbird service: used when no server is given.
const hostedServer = 'https://api.realbird.dev';

class ProjectConfig {
  const ProjectConfig({
    required this.appId,
    required this.baseUrl,
    required this.publicKey,
    this.autoUpdate = true,
  });

  static const fileName = 'realbird.yaml';

  final String appId;
  final String baseUrl;
  final String publicKey;
  final bool autoUpdate;

  static File fileIn(Directory project) => File(p.join(project.path, fileName));

  static ProjectConfig load(Directory project) {
    final file = fileIn(project);
    if (!file.existsSync()) {
      throw CliException(
        'No $fileName here. Run `realbird init` at the root of your Flutter project.',
      );
    }
    final yaml = loadYaml(file.readAsStringSync());
    if (yaml is! YamlMap) throw CliException('$fileName is not valid.');
    String field(String name) {
      final value = yaml[name];
      if (value is! String || value.isEmpty)
        throw CliException('$fileName: "$name" is missing.');
      return value;
    }

    return ProjectConfig(
      appId: field('app_id'),
      baseUrl: field('base_url'),
      publicKey: field('public_key'),
      autoUpdate: yaml['auto_update'] != false,
    );
  }

  void save(Directory project) {
    fileIn(project).writeAsStringSync(
      '# Realbird configuration. Safe to commit: it holds no secret.\n'
      'app_id: $appId\n'
      'base_url: $baseUrl\n'
      '# Public half of the patch signing key. Apps only run patches signed by its private half.\n'
      'public_key: $publicKey\n'
      '# false: the app decides when to check for patches.\n'
      'auto_update: $autoUpdate\n',
    );
  }
}

/// The `version:` of pubspec.yaml, e.g. "1.4.0+12". It identifies the release.
String readPubspecVersion(Directory project) {
  final file = File(p.join(project.path, 'pubspec.yaml'));
  if (!file.existsSync())
    throw CliException(
      'No pubspec.yaml here. Run this at the root of your Flutter project.',
    );
  final yaml = loadYaml(file.readAsStringSync());
  final version = yaml is YamlMap ? yaml['version'] : null;
  if (version is! String || version.isEmpty)
    throw CliException('pubspec.yaml has no "version".');
  return version;
}

/// Server address and API token, as saved by `realbird login`.
class Credentials {
  const Credentials({required this.baseUrl, required this.token});

  final String baseUrl;
  final String token;
}

/// Per-user state: credentials and private signing keys. Never inside a project.
class UserStore {
  UserStore(this.directory, {Map<String, String>? environment})
    : _env = environment ?? Platform.environment;

  /// REALBIRD_CONFIG_DIR, else %APPDATA%\realbird on Windows, else ~/.config/realbird.
  factory UserStore.standard({Map<String, String>? environment}) {
    final env = environment ?? Platform.environment;
    final override = env['REALBIRD_CONFIG_DIR'];
    if (override != null && override.isNotEmpty)
      return UserStore(Directory(override), environment: env);
    final base = Platform.isWindows
        ? env['APPDATA']
        : env['XDG_CONFIG_HOME'] ??
              (env['HOME'] == null ? null : p.join(env['HOME']!, '.config'));
    if (base == null)
      throw CliException(
        'Cannot find a config directory. Set REALBIRD_CONFIG_DIR.',
      );
    return UserStore(Directory(p.join(base, 'realbird')), environment: env);
  }

  final Directory directory;
  final Map<String, String> _env;

  File get _credentialsFile => File(p.join(directory.path, 'credentials.json'));

  File keyFile(String appId) =>
      File(p.join(directory.path, 'keys', '$appId.key'));

  /// REALBIRD_TOKEN (for CI) wins over the saved login. REALBIRD_SERVER goes with it
  /// only for a server you host yourself: without it, the hosted service is used.
  Credentials loadCredentials() {
    final envServer = _env['REALBIRD_SERVER'];
    final envToken = _env['REALBIRD_TOKEN'];
    if (envToken != null && envToken.isNotEmpty) {
      return Credentials(
        baseUrl: normalizeBaseUrl(
          envServer == null || envServer.isEmpty ? hostedServer : envServer,
        ),
        token: envToken,
      );
    }
    if (!_credentialsFile.existsSync()) {
      throw CliException('Not signed in. Run `realbird signup`.');
    }
    final json =
        jsonDecode(_credentialsFile.readAsStringSync()) as Map<String, dynamic>;
    return Credentials(
      baseUrl: json['base_url'] as String,
      token: json['token'] as String,
    );
  }

  void saveCredentials(Credentials credentials) {
    directory.createSync(recursive: true);
    _credentialsFile.writeAsStringSync(
      jsonEncode({'base_url': credentials.baseUrl, 'token': credentials.token}),
    );
    _restrict(_credentialsFile);
  }

  Future<void> saveKey(String appId, PatchSigner signer) async {
    final file = keyFile(appId)..parent.createSync(recursive: true);
    file.writeAsStringSync(base64.encode(await signer.seed()));
    _restrict(file);
  }

  /// REALBIRD_PRIVATE_KEY (base64, for CI) wins over the key file.
  Future<PatchSigner> loadKey(String appId) async {
    final fromEnv = _env['REALBIRD_PRIVATE_KEY'];
    final file = keyFile(appId);
    final String encoded;
    if (fromEnv != null && fromEnv.isNotEmpty) {
      encoded = fromEnv;
    } else if (file.existsSync()) {
      encoded = file.readAsStringSync();
    } else {
      throw CliException(
        'No private signing key for this app on this machine (looked for ${file.path}).\n'
        'Copy it from where `realbird init` was run, or set REALBIRD_PRIVATE_KEY.',
      );
    }
    try {
      return await PatchSigner.fromSeed(base64.decode(encoded.trim()));
    } on FormatException {
      throw CliException('The private signing key is not valid.');
    }
  }

  // Owner-only on POSIX. Windows has no chmod; %APPDATA% is already per-user.
  void _restrict(File file) {
    if (!Platform.isWindows) Process.runSync('chmod', ['600', file.path]);
  }
}

String normalizeBaseUrl(String url) {
  final trimmed = url.trim().replaceAll(RegExp(r'/+$'), '');
  final uri = Uri.tryParse(trimmed);
  if (uri == null ||
      !uri.hasScheme ||
      uri.host.isEmpty ||
      !{'http', 'https'}.contains(uri.scheme)) {
    throw CliException(
      '"$url" is not a server address. Example: https://realbird.example.com',
    );
  }
  return trimmed;
}
