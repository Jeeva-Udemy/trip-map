import 'dart:io';
import 'dart:typed_data';

Uint8List gunzipBytes(Uint8List b) {
  try {
    return Uint8List.fromList(gzip.decode(b));
  } catch (_) {
    return b;
  }
}
