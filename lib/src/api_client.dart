import 'dart:convert';
import 'dart:typed_data';

import 'package:http/http.dart' as http;

import 'errors.dart';

/// Client for the authenticated half of the Realbird API (SPEC § 7).
class ApiClient {
  ApiClient({
    required this.baseUrl,
    required this.token,
    http.Client? httpClient,
  }) : _http = httpClient ?? http.Client();

  final String baseUrl;
  final String token;
  final http.Client _http;

  Map<String, String> get _headers => {
    'Authorization': 'Bearer $token',
    'Accept': 'application/json',
  };

  Uri _uri(String path) => Uri.parse('$baseUrl/api/v1$path');

  String _release(String appId, String version) =>
      '/apps/$appId/releases/${Uri.encodeComponent(version)}';

  Future<List<Map<String, dynamic>>> listApps() async {
    final json = await _json(await _send('GET', '/apps'));
    return (json['apps'] as List).cast<Map<String, dynamic>>();
  }

  /// Asks the server to email a one-time code. Needs no token.
  Future<void> requestSignup(String email) async {
    await _send('POST', '/signup', json: {'email': email});
  }

  /// Exchanges the emailed code for an API token. Needs no token.
  Future<String> verifySignup(String email, String code) async {
    final json = await _json(
      await _send(
        'POST',
        '/signup/verify',
        json: {'email': email, 'code': code},
      ),
    );
    return json['token'] as String;
  }

  Future<Map<String, dynamic>> getApp(String appId) async =>
      _json(await _send('GET', '/apps/$appId'));

  Future<List<dynamic>> listReleases(String appId) async =>
      (await _json(await _send('GET', '/apps/$appId/releases')))['releases']
          as List<dynamic>;

  Future<Map<String, dynamic>> createApp(String name) async =>
      _json(await _send('POST', '/apps', json: {'name': name}));

  Future<Map<String, dynamic>> createRelease(
    String appId,
    String version,
    String flutterVersion,
  ) async => _json(
    await _send(
      'POST',
      '/apps/$appId/releases',
      json: {'version': version, 'flutter_version': flutterVersion},
    ),
  );

  Future<Map<String, dynamic>> getRelease(String appId, String version) async =>
      _json(await _send('GET', _release(appId, version)));

  Future<Map<String, dynamic>> putReleaseArtifact(
    String appId,
    String version,
    String platform,
    String arch,
    Uint8List bytes,
  ) async => _json(
    await _send(
      'PUT',
      '${_release(appId, version)}/artifacts/$platform/$arch',
      bytes: bytes,
    ),
  );

  Future<void> putReleaseAssets(
    String appId,
    String version,
    String platform,
    Map<String, String> files,
  ) async => _json(
    await _send(
      'PUT',
      '${_release(appId, version)}/assets/$platform',
      json: {'files': files},
    ),
  );

  /// The asset index of a release, or null for a release sent without one.
  Future<Map<String, String>?> getReleaseAssets(
    String appId,
    String version,
    String platform,
  ) async {
    try {
      final body = await _json(
        await _send('GET', '${_release(appId, version)}/assets/$platform'),
      );
      return (body['files'] as Map).cast<String, String>();
    } on ApiError catch (e) {
      // 404 also covers a server older than asset patching.
      if (e.status == 404) return null;
      rethrow;
    }
  }

  /// The release artifact and the SHA-256 the server recorded for it.
  Future<({Uint8List bytes, String sha256})> getReleaseArtifact(
    String appId,
    String version,
    String platform,
    String arch,
  ) async {
    final response = await _send(
      'GET',
      '${_release(appId, version)}/artifacts/$platform/$arch',
    );
    return (
      bytes: response.bodyBytes,
      sha256: response.headers['x-realbird-sha256'] ?? '',
    );
  }

  /// Opens a draft patch, or returns the one already open for this release.
  Future<Map<String, dynamic>> createPatch(
    String appId,
    String version,
    String flutterVersion,
  ) async => _json(
    await _send(
      'POST',
      '${_release(appId, version)}/patches',
      json: {'flutter_version': flutterVersion},
    ),
  );

  Future<Map<String, dynamic>> putPatchArtifact(
    String appId,
    String version,
    int number,
    String platform,
    String arch,
    Uint8List bytes, {
    required String downloadSha256,
    required String artifactSha256,
    required String signature,
  }) async => _json(
    await _send(
      'PUT',
      '${_release(appId, version)}/patches/$number/artifacts/$platform/$arch',
      bytes: bytes,
      headers: {
        'X-Realbird-Download-SHA256': downloadSha256,
        'X-Realbird-Artifact-SHA256': artifactSha256,
        'X-Realbird-Signature': signature,
      },
    ),
  );

  Future<Map<String, dynamic>> activatePatch(
    String appId,
    String version,
    int number,
  ) async => _json(
    await _send('POST', '${_release(appId, version)}/patches/$number/activate'),
  );

  Future<Map<String, dynamic>> rollbackPatch(
    String appId,
    String version,
    int number,
  ) async => _json(
    await _send('POST', '${_release(appId, version)}/patches/$number/rollback'),
  );

  Future<http.Response> _send(
    String method,
    String path, {
    Map<String, dynamic>? json,
    Uint8List? bytes,
    Map<String, String> headers = const {},
  }) async {
    final request = http.Request(method, _uri(path))
      ..headers.addAll({..._headers, ...headers});
    if (json != null) {
      request
        ..headers['Content-Type'] = 'application/json'
        ..body = jsonEncode(json);
    } else if (bytes != null) {
      request
        ..headers['Content-Type'] = 'application/octet-stream'
        ..bodyBytes = bytes;
    }

    final http.Response response;
    try {
      response = await http.Response.fromStream(await _http.send(request));
    } on http.ClientException catch (e) {
      throw CliException('Cannot reach $baseUrl (${e.message}).');
    }

    if (response.statusCode >= 200 && response.statusCode < 300)
      return response;

    Map<String, dynamic> body = const {};
    try {
      final decoded = jsonDecode(response.body);
      if (decoded is Map<String, dynamic>) body = decoded;
    } on FormatException {
      // Not our server answering, or an error page: fall through to the generic message.
    }
    throw ApiError(
      response.statusCode,
      body['code'] as String? ?? 'http_${response.statusCode}',
      body['message'] as String? ??
          'The server answered ${response.statusCode}.',
      body,
    );
  }

  Future<Map<String, dynamic>> _json(http.Response response) async {
    try {
      return jsonDecode(response.body) as Map<String, dynamic>;
    } on FormatException {
      throw CliException('$baseUrl did not answer like a Realbird server.');
    }
  }

  void close() => _http.close();
}
