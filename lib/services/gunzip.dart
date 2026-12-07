// gzip → bytes. Phones: dart:io. Web: the browser has already unpacked the download (returned unchanged).
export 'gunzip_io.dart' if (dart.library.js_interop) 'gunzip_web.dart';
