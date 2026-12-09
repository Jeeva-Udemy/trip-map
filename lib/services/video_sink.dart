import 'dart:typed_data';

import 'video_sink_io.dart' if (dart.library.js_interop) 'video_sink_web.dart' as impl;

/// Turns RGBA frames into an MP4 video.
///  - Android / iOS: the phone's own H.264 encoder (flutter_quick_video_encoder), file saved in the app's temp folder.
///  - Web: the browser's WebCodecs encoder (web/trip_video.js); the MP4 is downloaded.
abstract class VideoSink {
  /// [audioRate] > 0 adds a mono 16-bit audio track at that sample rate (when the device can encode it).
  Future<void> start(int w, int h, int fps, int bitrate, {int audioRate = 0});

  /// True when the video being made has a sound track.
  bool get audioOn;

  /// One video frame, plus its sound ([pcm] = sampleRate / fps samples, 16-bit little-endian mono).
  Future<void> add(Uint8List rgba, [Uint8List? pcm]);

  /// Returns the file path on phones, '' on the web (the file is downloaded by the browser).
  Future<String> finish(String fileName);
  void cancel();

  bool get isWeb;
  Future<void> share(String path, String text);
  Future<void> saveToGallery(String path);
}

VideoSink createSink() => impl.createSink();

/// Access to the phone's photos & videos (to save trip videos in the "Tour Guide" album). [request] shows the
/// system pop-up when it is still needed. Always true on the web (videos are downloads there).
Future<bool> galleryAccess({bool request = false}) => impl.galleryAccess(request: request);
