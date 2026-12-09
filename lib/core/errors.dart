/// Typed errors. Each has a message meant for the user (toString() returns it, so old code that shows '$e'
/// keeps working). Code that only wants the text uses [errMsg].
class AppErr implements Exception {
  final String message;
  const AppErr(this.message);
  @override
  String toString() => message;
}

/// The server could not be reached (offline, timeout, DNS…). Worth retrying later / queueing.
class NetErr extends AppErr {
  const NetErr(super.message);
}

/// The server answered and refused (with its own message), or answered something unexpected.
class ServerErr extends AppErr {
  final int code; // HTTP status
  const ServerErr(super.message, [this.code = 0]);
}

/// The message to show for [e]: our own errors and thrown strings as they are, anything else → [fallback].
String errMsg(Object? e, String fallback) => e is String ? e : (e is AppErr ? e.message : fallback);
