// Web: nothing is kept on disk (the browser caches the downloads itself).
const persistent = false;
Future<String?> read(String id, String hash) async => null;
Future<int> write(String id, String hash, String txt) async => 0;
Future<void> delete(String id) async {}
Future<Map<String, int>> sizes() async => {};
Future<void> clear() async {}
