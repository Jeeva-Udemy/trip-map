import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_quick_video_encoder/flutter_quick_video_encoder.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'video_sink.dart';

VideoSink createSink() => _IoSink();

class _IoSink implements VideoSink {
  String _path = '';
  bool _open = false;

  @override
  bool get isWeb => false;

  @override
  Future<void> start(int w, int h, int fps, int bitrate) async {
    final d = await getTemporaryDirectory();
    _path = '${d.path}/tour_guide_trip_${DateTime.now().millisecondsSinceEpoch}.mp4';
    FlutterQuickVideoEncoder.logLevel = LogLevel.error; // don't print a line per frame
    await FlutterQuickVideoEncoder.setup(
      width: w,
      height: h,
      fps: fps,
      videoBitrate: bitrate,
      profileLevel: ProfileLevel.any,
      audioChannels: 0,
      audioBitrate: 0,
      sampleRate: 0,
      filepath: _path,
    );
    _open = true;
  }

  @override
  Future<void> add(Uint8List rgba) => FlutterQuickVideoEncoder.appendVideoFrame(rgba);

  @override
  Future<String> finish(String fileName) async {
    await FlutterQuickVideoEncoder.finish();
    _open = false;
    return _path;
  }

  @override
  void cancel() {
    if (_open) {
      _open = false;
      FlutterQuickVideoEncoder.finish().then((_) {
        try {
          File(_path).deleteSync();
        } catch (_) {}
      }).catchError((_) {});
    }
  }

  @override
  Future<void> share(String path, String text) async {
    await SharePlus.instance.share(ShareParams(files: [XFile(path, mimeType: 'video/mp4')], text: text));
  }

  @override
  Future<void> saveToGallery(String path) async {
    await Gal.putVideo(path, album: 'Tour Guide');
  }

  @override
  Future<bool> hasGalleryAccess() => Gal.hasAccess(toAlbum: true);

  @override
  Future<bool> requestGalleryAccess() => Gal.requestAccess(toAlbum: true);
}
