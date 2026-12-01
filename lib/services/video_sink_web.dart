import 'dart:js_interop';
import 'dart:js_interop_unsafe';
import 'dart:typed_data';

import 'video_sink.dart';

VideoSink createSink() => _WebSink();

@JS('tgVideo.start')
external JSPromise<JSBoolean> _start(int w, int h, int fps, int bitrate);

@JS('tgVideo.add')
external JSPromise<JSAny?> _add(JSUint8Array rgba);

@JS('tgVideo.finish')
external JSPromise<JSString> _finish(String name);

@JS('tgVideo.cancel')
external void _cancel();

class _WebSink implements VideoSink {
  @override
  bool get isWeb => true;

  @override
  Future<void> start(int w, int h, int fps, int bitrate) async {
    if (!globalContext.has('tgVideo')) throw 'The video maker did not load. Reload the page and try again.';
    final ok = (await _start(w, h, fps, bitrate).toDart).toDart;
    if (!ok) {
      throw 'This browser can\'t make videos. Use Chrome, Edge or Safari (16.4 or newer), or the Android app.';
    }
  }

  @override
  Future<void> add(Uint8List rgba) => _add(rgba.toJS).toDart;

  @override
  Future<String> finish(String fileName) async {
    await _finish(fileName).toDart;
    return '';
  }

  @override
  void cancel() {
    try {
      _cancel();
    } catch (_) {}
  }

  @override
  Future<void> share(String path, String text) async {}

  @override
  Future<void> saveToGallery(String path) async {}

  @override
  Future<bool> hasGalleryAccess() async => true;

  @override
  Future<bool> requestGalleryAccess() async => true;
}
