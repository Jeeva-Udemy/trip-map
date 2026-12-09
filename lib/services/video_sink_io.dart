import 'dart:io';
import 'dart:typed_data';

import 'package:flutter_quick_video_encoder/flutter_quick_video_encoder.dart';
import 'package:gal/gal.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'video_sink.dart';

VideoSink createSink() => _IoSink();

Future<bool> galleryAccess({bool request = false}) async {
  try {
    if (await Gal.hasPermission(toAlbum: true)) return true;
    return request ? await Gal.requestPermission(toAlbum: true) : false;
  } catch (_) {
    return false;
  }
}

class _IoSink implements VideoSink {
  String _path = '';
  bool _open = false;
  bool _audio = false;

  @override
  bool get audioOn => _audio;

  @override
  bool get isWeb => false;

  @override
  Future<void> start(int w, int h, int fps, int bitrate, {int audioRate = 0}) async {
    final d = await getTemporaryDirectory();
    _path = '${d.path}/tour_guide_trip_${DateTime.now().millisecondsSinceEpoch}.mp4';
    FlutterQuickVideoEncoder.logLevel = LogLevel.error; // don't print a line per frame
    Future<void> setup(bool audio) => FlutterQuickVideoEncoder.setup(
          width: w,
          height: h,
          fps: fps,
          videoBitrate: bitrate,
          profileLevel: ProfileLevel.any,
          audioChannels: audio ? 1 : 0,
          audioBitrate: audio ? 128000 : 0,
          sampleRate: audio ? audioRate : 0,
          filepath: _path,
        );
    _audio = false;
    if (audioRate > 0) {
      try {
        await setup(true);
        _audio = true;
      } catch (_) {
        // this phone can't encode the sound: make the video without it
        try {
          await FlutterQuickVideoEncoder.finish();
        } catch (_) {}
        try {
          File(_path).deleteSync();
        } catch (_) {}
      }
    }
    if (!_audio) await setup(false);
    _open = true;
  }

  @override
  Future<void> add(Uint8List rgba, [Uint8List? pcm]) async {
    await FlutterQuickVideoEncoder.appendVideoFrame(rgba);
    if (_audio && pcm != null) await FlutterQuickVideoEncoder.appendAudioFrame(pcm);
  }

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
}
