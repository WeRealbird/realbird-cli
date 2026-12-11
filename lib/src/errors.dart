/// An error to show the user as is, without a stack trace.
class CliException implements Exception {
  CliException(this.message);

  final String message;

  @override
  String toString() => message;
}

/// An error answered by the server: {"code": "...", "message": "..."} (SPEC § 6).
class ApiError extends CliException {
  ApiError(this.status, this.code, String message, [this.body = const {}])
    : super(message);

  final int status;
  final String code;
  final Map<String, dynamic> body;
}

/// A platform the CLI cannot build for yet.
class PlatformUnavailable extends CliException {
  PlatformUnavailable(super.message);
}
