import 'dart:typed_data';

import 'video_sink_io.dart' if (dart.library.js_interop) 'video_sink_web.dart' as impl;

/// Turns RGBA frames into an MP4 video.
///  - Android / iOS: the phone's own H.264 encoder (flutter_quick_video_encoder), file saved in the app's temp folder.
///  - Web: the browser's WebCodecs encoder (web/trip_video.js); the MP4 is downloaded.
abstract class VideoSink {
  Future<void> start(int w, int h, int fps, int bitrate);
  Future<void> add(Uint8List rgba);

  /// Returns the file path on phones, '' on the web (the file is downloaded by the browser).
  Future<String> finish(String fileName);
  void cancel();

  bool get isWeb;
  Future<void> share(String path, String text);
  Future<void> saveToGallery(String path);

  /// Photos / gallery access (always true on the web).
  Future<bool> hasGalleryAccess();
  Future<bool> requestGalleryAccess();
}

VideoSink createSink() => impl.createSink();
