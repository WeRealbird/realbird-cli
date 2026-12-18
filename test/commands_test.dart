import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:args/command_runner.dart';
import 'package:crypto/crypto.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:path/path.dart' as p;
import 'package:realbird_cli/src/commands.dart';
import 'package:realbird_cli/src/config.dart';
import 'package:realbird_cli/src/errors.dart';
import 'package:realbird_cli/src/signing.dart';
import 'package:test/test.dart';

const appId = '6f1c2e0a-8f1b-4c9e-9a53-2d7d1f0c4b11';
const server = 'https://realbird.test';

/// A tiny in-memory stand-in for realbird-server: enough of SPEC § 7 to drive the CLI.
class FakeServer {
  final requests = <http.Request>[];
  var signupOpen = true;
  final signupEmails = <String>[];
  final releaseArtifacts = <String, Uint8List>{};
  final patchArtifacts = <String, http.Request>{};
  String? releaseFlutter;
  String patchState = 'draft';

  /// Like the server: a patch covers every architecture of the platforms it touches.
  List<String> get missing {
    final platforms = patchArtifacts.keys
        .map((t) => t.split('/').first)
        .toSet();
    return releaseArtifacts.keys
        .where(
          (t) => platforms.isEmpty || platforms.contains(t.split('/').first),
        )
        .where((t) => !patchArtifacts.containsKey(t))
        .toList();
  }

  Future<http.Response> handle(http.Request request) async {
    requests.add(request);
    final open = Uri.decodeFull(request.url.path).replaceFirst('/api/v1', '');
    if (open == '/signup') {
      if (!signupOpen)
        return _json(403, {'code': 'signup_disabled', 'message': 'closed'});
      signupEmails.add(jsonDecode(request.body)['email'] as String);
      return _json(202, {'message': 'sent'});
    }
    if (open == '/signup/verify') {
      return jsonDecode(request.body)['code'] == '123456'
          ? _json(201, {'token': 'good-token'})
          : _json(422, {'code': 'invalid_code', 'message': 'wrong'});
    }
    if (request.headers['Authorization'] != 'Bearer good-token') {
      return _json(401, {
        'code': 'unauthenticated',
        'message': 'A valid API token is required.',
      });
    }
    final path = Uri.decodeFull(request.url.path).replaceFirst('/api/v1', '');
    final release = '/apps/$appId/releases/1.4.0+12';

    if (path == '/apps' && request.method == 'GET')
      return _json(200, {'apps': []});
    if (path == '/apps' && request.method == 'POST') {
      return _json(201, {
        'app_id': appId,
        'name': jsonDecode(request.body)['name'],
      });
    }
    if (path == '/apps/$appId' && request.method == 'GET')
      return _json(200, {
        'app_id': appId,
        'name': 'From dashboard',
        'role': 'owner',
      });
    if (path == '/apps/$appId/releases' && request.method == 'GET')
      return _json(200, {
        'releases': releaseFlutter == null
            ? []
            : [
                {'version': '1.4.0+12'},
              ],
      });
    if (path.startsWith('/apps/') &&
        path.split('/').length == 3 &&
        request.method == 'GET')
      return _json(404, {'code': 'app_not_found', 'message': 'App not found.'});
    if (path == '/apps/$appId/releases') {
      if (releaseFlutter != null)
        return _json(409, {'code': 'release_exists', 'message': 'exists'});
      releaseFlutter = jsonDecode(request.body)['flutter_version'] as String;
      return _json(201, {'version': '1.4.0+12'});
    }
    if (path == release)
      return _json(200, {
        'version': '1.4.0+12',
        'flutter_version': releaseFlutter,
      });
    if (path.startsWith('$release/artifacts/')) {
      final target = path.substring('$release/artifacts/'.length);
      if (request.method == 'PUT') {
        releaseArtifacts[target] = request.bodyBytes;
        return _json(201, {
          'size': request.bodyBytes.length,
          'sha256': '${sha256.convert(request.bodyBytes)}',
        });
      }
      final bytes = releaseArtifacts[target]!;
      return http.Response.bytes(
        bytes,
        200,
        headers: {'x-realbird-sha256': '${sha256.convert(bytes)}'},
      );
    }
    if (path == '$release/patches')
      return _json(201, {'number': 1, 'state': patchState});
    if (path.startsWith('$release/patches/1/artifacts/')) {
      patchArtifacts[path.substring('$release/patches/1/artifacts/'.length)] =
          request;
      return _json(201, {
        'download_size': request.bodyBytes.length,
        'missing_targets': missing,
      });
    }
    if (path == '$release/patches/1/activate') {
      if (missing.isNotEmpty) {
        return _json(409, {
          'code': 'patch_incomplete',
          'message':
              'The patch is missing artifacts for: ${missing.join(', ')}.',
          'missing_targets': missing,
        });
      }
      patchState = 'active';
      return _json(200, {'number': 1, 'state': 'active'});
    }
    if (path == '$release/patches/1/rollback') {
      patchState = 'rolled_back';
      return _json(200, {'number': 1, 'state': 'rolled_back'});
    }
    return _json(404, {'code': 'not_found', 'message': 'Not found.'});
  }

  http.Response _json(int status, Object body) => http.Response(
    jsonEncode(body),
    status,
    headers: {'content-type': 'application/json'},
  );
}

void main() {
  late Directory tmp;
  late Directory project;
  late UserStore users;
  late FakeServer fake;
  late List<String> output;
  late CommandRunner<void> runner;
  var buildNumber = 1;
  final typed = <String>[];

  File file(String name, String content) =>
      File(p.join(tmp.path, name))..writeAsStringSync(content);

  setUp(() {
    tmp = Directory.systemTemp.createTempSync('realbird-cli-test');
    project = Directory(p.join(tmp.path, 'my_app'))..createSync();
    File(p.join(project.path, 'pubspec.yaml'))
        .writeAsStringSync('name: my_app\nversion: 1.4.0+12\n');
    users = UserStore(
      Directory(p.join(tmp.path, 'config')),
      environment: const {},
    );
    fake = FakeServer();
    buildNumber = 1;
    typed.clear();
    output = [];
    runner = buildRunner(
      Environment(
        project: project,
        users: users,
        out: output.add,
        httpClient: () => MockClient(fake.handle),
        flutterVersion: () async => '3.50.2',
        readLine: () => typed.isEmpty ? null : typed.removeAt(0),
        diff: (oldFile, newFile) async => utf8.encode(
          'diff(${oldFile.readAsStringSync()}->${newFile.readAsStringSync()})',
        ),
        build: (project, platform, arch, out) async {
          if (platform == 'ios')
            throw PlatformUnavailable('iOS is coming soon.');
          return {
            for (final a in arch == null ? ['arm64', 'arm', 'x64'] : [arch])
              a: utf8.encode('$platform-$a-v$buildNumber'),
          };
        },
      ),
    );
  });

  tearDown(() => tmp.deleteSync(recursive: true));

  Future<void> loginAndInit() async {
    await runner.run([
      'login',
      '--server',
      '$server/',
      '--token',
      'good-token',
    ]);
    await runner.run(['init']);
  }

  test('login refuses a bad token and saves nothing', () async {
    await expectLater(
      runner.run(['login', '--server', server, '--token', 'bad']),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('refused this token'),
        ),
      ),
    );
    expect(users.loadCredentials, throwsA(isA<CliException>()));
  });

  test('login rejects something that is not a server address', () async {
    await expectLater(
      runner.run(['login', '--server', 'realbird', '--token', 'x']),
      throwsA(isA<CliException>()),
    );
  });

  test('init registers the app, writes realbird.yaml and keeps the private key out of the project', () async {
    await loginAndInit();

    final config = ProjectConfig.load(project);
    expect(config.appId, appId);
    expect(config.baseUrl, server);
    expect(config.autoUpdate, isTrue);

    final signer = await users.loadKey(appId);
    expect(signer.publicKeyBase64, config.publicKey);

    final seed = base64.encode(await signer.seed());
    final inProject = project
        .listSync(recursive: true)
        .whereType<File>()
        .map((f) => f.readAsStringSync())
        .join();
    expect(inProject, isNot(contains(seed)));
    expect(
      fake.requests.map((r) => r.body).join(),
      isNot(contains(seed)),
      reason: 'never sent to the server',
    );
  });

  test('init --app-id links an existing app without creating one', () async {
    await runner.run([
      'login',
      '--server',
      '$server/',
      '--token',
      'good-token',
    ]);
    await runner.run(['init', '--app-id', appId]);

    expect(ProjectConfig.load(project).appId, appId);
    expect(
      fake.requests.where(
        (r) => r.method == 'POST' && r.url.path.endsWith('/apps'),
      ),
      isEmpty,
    );
    expect(output, contains(contains('Linked to app "From dashboard"')));
    expect(
      (await users.loadKey(appId)).publicKeyBase64,
      ProjectConfig.load(project).publicKey,
    );

    ProjectConfig.fileIn(project).deleteSync();
    await expectLater(
      runner.run(['init', '--app-id', 'unknown-id']),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('No app unknown-id'),
        ),
      ),
    );
  });

  test('init refuses to overwrite an existing setup', () async {
    await loginAndInit();
    await expectLater(runner.run(['init']), throwsA(isA<CliException>()));
  });

  test(
    'release sends the artifact for each platform under one release',
    () async {
      await loginAndInit();
      await runner.run([
        'release',
        'android',
        '--artifact',
        file('libapp.so', 'android-v1').path,
      ]);
      await runner.run([
        'release',
        'ios',
        '--artifact',
        file('App', 'ios-v1').path,
      ]);

      expect(fake.releaseFlutter, '3.50.2');
      expect(fake.releaseArtifacts.keys, ['android/arm64', 'ios/arm64']);
      expect(utf8.decode(fake.releaseArtifacts['ios/arm64']!), 'ios-v1');
    },
  );

  test(
    'release refuses a second platform built with another Flutter',
    () async {
      await loginAndInit();
      await runner.run([
        'release',
        'android',
        '--artifact',
        file('a', 'x').path,
      ]);

      await expectLater(
        runner.run([
          'release',
          'ios',
          '--artifact',
          file('b', 'y').path,
          '--flutter-version',
          '3.47.7',
        ]),
        throwsA(
          isA<CliException>().having(
            (e) => e.message,
            'message',
            contains('3.50.2'),
          ),
        ),
      );
    },
  );

  test(
    'patch signs each platform, and each platform can be patched on its own',
    () async {
      await loginAndInit();
      await runner.run([
        'release',
        'android',
        '--artifact',
        file('a1', 'android-v1').path,
      ]);
      await runner.run([
        'release',
        'ios',
        '--artifact',
        file('i1', 'ios-v1').path,
      ]);

      await runner.run([
        'patch',
        'android',
        '--artifact',
        file('a2', 'android-v2').path,
        '--no-activate',
      ]);
      expect(fake.patchState, 'draft');
      expect(output.last, contains('complete but not active'));

      await runner.run([
        'patch',
        'ios',
        '--artifact',
        file('i2', 'ios-v2').path,
      ]);
      expect(fake.patchState, 'active');
      expect(output.last, contains('live on ios'));

      final config = ProjectConfig.load(project);
      for (final (platform, newCode, oldCode) in [
        ('android', 'android-v2', 'android-v1'),
        ('ios', 'ios-v2', 'ios-v1'),
      ]) {
        final request = fake.patchArtifacts['$platform/arm64']!;
        expect(request.body, 'diff($oldCode->$newCode)');
        expect(
          request.headers['X-Realbird-Download-SHA256'],
          '${sha256.convert(request.bodyBytes)}',
        );
        expect(
          request.headers['X-Realbird-Artifact-SHA256'],
          '${sha256.convert(utf8.encode(newCode))}',
        );

        final identity = PatchIdentity(
          appId: appId,
          releaseVersion: '1.4.0+12',
          platform: platform,
          arch: 'arm64',
          patchNumber: 1,
          artifactSha256: request.headers['X-Realbird-Artifact-SHA256']!,
        );
        expect(
          await PatchSigner.verify(
            identity,
            request.headers['X-Realbird-Signature']!,
            config.publicKey,
          ),
          isTrue,
        );
      }
    },
  );

  test(
    'patch refuses to sign with a key that does not match realbird.yaml',
    () async {
      await loginAndInit();
      await runner.run([
        'release',
        'android',
        '--artifact',
        file('a1', 'v1').path,
      ]);
      await users.saveKey(appId, await PatchSigner.generate());

      await expectLater(
        runner.run(['patch', 'android', '--artifact', file('a2', 'v2').path]),
        throwsA(
          isA<CliException>().having(
            (e) => e.message,
            'message',
            contains('does not match'),
          ),
        ),
      );
      expect(fake.patchArtifacts, isEmpty);
    },
  );

  test(
    'patch activate puts a complete patch live, and only a complete one',
    () async {
      await loginAndInit();
      await runner.run(['patch', 'activate', '1']);
      expect(fake.patchState, 'active');

      fake.patchState = 'draft';
      fake.releaseArtifacts['ios/arm64'] = Uint8List(1);
      await expectLater(
        runner.run(['patch', 'activate', '1']),
        throwsA(
          isA<ApiError>()
              .having((e) => e.code, 'code', 'patch_incomplete')
              .having((e) => e.message, 'message', contains('ios/arm64')),
        ),
      );
      expect(fake.patchState, 'draft');

      await expectLater(
        runner.run(['patch', 'activate']),
        throwsA(isA<UsageException>()),
      );
    },
  );

  test('patch rollback withdraws a patch', () async {
    await loginAndInit();
    await runner.run(['patch', 'rollback', '1']);
    expect(fake.patchState, 'rolled_back');

    await expectLater(
      runner.run(['patch', 'rollback', 'abc']),
      throwsA(isA<UsageException>()),
    );
  });

  test('an unsupported architecture is a usage error', () async {
    await loginAndInit();
    await expectLater(
      runner.run([
        'release',
        'ios',
        '--arch',
        'x64',
        '--artifact',
        file('a', 'x').path,
      ]),
      throwsA(isA<UsageException>()),
    );
  });

  test('without --artifact, release and patch build the app and cover every architecture', () async {
    await loginAndInit();
    await runner.run(['release', 'android']);
    expect(fake.releaseArtifacts.keys, [
      'android/arm64',
      'android/arm',
      'android/x64',
    ]);

    buildNumber = 2;
    await runner.run(['patch', 'android']);
    expect(fake.patchArtifacts.keys, hasLength(3));
    expect(
      fake.patchArtifacts['android/x64']!.body,
      'diff(android-x64-v1->android-x64-v2)',
    );
    expect(fake.patchState, 'active');
  });

  test(
    'a patch download is RBP1, the format, then the compressed code',
    () async {
      final code = file('new', 'new compiled code');
      final packed = await fullPatch(file('old', 'old'), code);
      expect(packed.sublist(0, 5), [...'RBP1'.codeUnits, 0]);
      expect(utf8.decode(zlib.decode(packed.sublist(5))), 'new compiled code');
    },
  );

  test('signup emails a code and saves the token it buys', () async {
    typed.addAll(['dev@example.test', '123456']);
    await runner.run(['signup', '--server', 'http://server.test']);

    expect(fake.signupEmails, ['dev@example.test']);
    expect(users.loadCredentials().token, 'good-token');
    expect(output.last, contains('Signed in'));
  });

  test('signup explains a wrong code and a closed server', () async {
    typed.add('000000');
    await expectLater(
      runner.run([
        'signup',
        '--server',
        'http://server.test',
        '--email',
        'dev@example.test',
      ]),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('wrong or expired'),
        ),
      ),
    );

    fake.signupOpen = false;
    await expectLater(
      runner.run([
        'signup',
        '--server',
        'http://server.test',
        '--email',
        'dev@example.test',
      ]),
      throwsA(
        isA<CliException>().having(
          (e) => e.message,
          'message',
          contains('realbird login'),
        ),
      ),
    );
  });

  test(
    'all sends every platform that can be built, and says which one is skipped',
    () async {
      await loginAndInit();
      await runner.run(['release', 'all']);
      expect(fake.releaseArtifacts.keys, [
        'android/arm64',
        'android/arm',
        'android/x64',
      ]);
      expect(output, contains(contains('ios: skipped')));

      buildNumber = 2;
      await runner.run(['patch', 'all']);
      expect(fake.patchState, 'active');
      expect(output.last, contains('live on android'));

      await expectLater(
        runner.run(['release', 'ios']),
        throwsA(
          isA<CliException>().having(
            (e) => e.message,
            'message',
            contains('coming soon'),
          ),
        ),
      );
    },
  );

  test('without --server, signup goes to the hosted service', () async {
    expect(defaultServer, 'https://api.realbird.dev');
    typed.addAll(['dev@example.test', '123456']);
    await runner.run(['signup']);
    expect(fake.requests.first.url.host, 'api.realbird.dev');
    expect(users.loadCredentials().baseUrl, defaultServer);
  });

  test('in CI, a token alone is enough: the hosted service is the server', () {
    final ci = UserStore(tmp, environment: {'REALBIRD_TOKEN': 'ci-token'});
    expect(ci.loadCredentials().baseUrl, hostedServer);
    expect(ci.loadCredentials().token, 'ci-token');

    final own = UserStore(
      tmp,
      environment: {
        'REALBIRD_TOKEN': 'ci-token',
        'REALBIRD_SERVER': 'https://rb.example.test/',
      },
    );
    expect(own.loadCredentials().baseUrl, 'https://rb.example.test');
  });
}
