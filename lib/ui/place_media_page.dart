import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/net.dart';
import '../services/places.dart';
import 'common.dart';

/// Admin: open the photos and videos of a live place, to add more later or remove some.
void openPlaceMedia(BuildContext context, String pid, String name, {VoidCallback? onChanged}) => Navigator.of(context)
    .push(MaterialPageRoute(builder: (_) => PlaceMediaPage(pid: pid, name: name, onChanged: onChanged)));

/// The photos and videos everyone sees for a live place. New ones are uploaded straight away; removing asks first.
class PlaceMediaPage extends StatefulWidget {
  final String pid, name;
  final VoidCallback? onChanged;
  const PlaceMediaPage({super.key, required this.pid, required this.name, this.onChanged});
  @override
  State<PlaceMediaPage> createState() => _PlaceMediaPageState();
}

class _PlaceMediaPageState extends State<PlaceMediaPage> {
  static const maxFiles = 20, maxVideoMb = 25;
  List<Map<String, dynamic>> media = [];
  bool loading = true, changed = false;
  String msg = '', sending = '';

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      msg = '';
    });
    try {
      await Auth.withTok();
      final j = await Backend.api('placeMedia', {'pid': widget.pid});
      media = asList(j['media']).map(asMap).toList();
    } catch (e) {
      msg = errMsg(e, 'Could not load the photos. Check your internet and try again.');
    } finally {
      if (mounted) setState(() => loading = false);
    }
  }

  void _saved() {
    changed = true;
    Places.commT = 0;
    Places.community(force: true); // everyone's app shows the new photos at its next refresh
    widget.onChanged?.call();
  }

  static String _mime(String name, String? m, bool video) {
    if (m != null && m.isNotEmpty) return m;
    final e = name.split('.').last.toLowerCase();
    if (video) return e == 'webm' ? 'video/webm' : (e == 'mov' ? 'video/quicktime' : 'video/mp4');
    return e == 'png' ? 'image/png' : (e == 'webp' ? 'image/webp' : 'image/jpeg');
  }

  Future<void> _send(List<XFile> files, bool video) async {
    if (!Net.online) {
      setState(() => msg = 'You are offline. Uploading needs internet.');
      return;
    }
    var done = 0;
    for (final f in files) {
      if (media.length >= maxFiles) {
        setState(() => msg = 'A place can have up to $maxFiles photos and videos.');
        break;
      }
      if (video && await f.length() > maxVideoMb * 1024 * 1024) {
        setState(() => msg = '“${f.name}” is larger than $maxVideoMb MB. Trim the video and try again.');
        continue;
      }
      setState(() {
        msg = '';
        sending = files.length > 1 ? 'Uploading ${done + 1} of ${files.length}…' : 'Uploading…';
      });
      try {
        await Auth.withTok();
        media = await Backend.uploadPlaceMedia(widget.pid, f.name, _mime(f.name, f.mimeType, video), await f.readAsBytes());
        done++;
        _saved();
      } catch (e) {
        if (mounted) setState(() => msg = errMsg(e, 'Could not upload “${f.name}”. Please try again.'));
        break;
      }
    }
    if (!mounted) return;
    setState(() => sending = '');
    if (done > 0) app.toast('$done ${video ? 'video' : 'photo'}${done > 1 ? 's' : ''} added to “${widget.name}”');
  }

  Future<void> _addPhotos() async {
    try {
      final l = await ImagePicker().pickMultiImage(maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      if (l.isNotEmpty) await _send(l, false);
    } catch (_) {}
  }

  Future<void> _addVideo() async {
    try {
      final f = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (f != null) await _send([f], true);
    } catch (_) {}
  }

  Future<void> _remove(Map<String, dynamic> m) async {
    final video = m['type'] == 'video';
    final ok = await uiModal(context,
        title: 'Remove this ${video ? 'video' : 'photo'}?',
        msg: 'It will no longer be shown for “${widget.name}”.',
        ok: 'Remove',
        danger: true,
        busy: 'Removing…', action: () async {
      await Auth.withTok();
      final j = await Backend.api('placeMediaRemove', {'pid': widget.pid, 'mid': toS(m['id'])});
      media = asList(j['media']).map(asMap).toList();
      return null;
    });
    if (!ok || !mounted) return;
    _saved();
    setState(() {});
    app.toast('${video ? 'Video' : 'Photo'} removed');
  }

  Widget _tile(Map<String, dynamic> m) {
    final id = toS(m['id']), video = m['type'] == 'video';
    return Stack(children: [
      ClipRRect(
        borderRadius: BorderRadius.circular(10),
        child: InkWell(
          onTap: () => openUrl(video ? Backend.dvid(id) : Backend.dimg(id, 2000)),
          child: video
              ? Container(
                  width: 110,
                  height: 110,
                  color: TG.soft,
                  child: const Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(Icons.play_circle_outline, size: 36),
                    Text('Video', style: TextStyle(fontSize: TS.s)),
                  ]))
              : netImg(Backend.dimg(id, 400), w: 110, h: 110),
        ),
      ),
      Positioned(
        right: 2,
        top: 2,
        child: InkWell(
          onTap: sending.isNotEmpty ? null : () => _remove(m),
          child: const CircleAvatar(radius: 13, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 16, color: Colors.white)),
        ),
      ),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final busy = sending.isNotEmpty;
    final full = media.length >= maxFiles;
    return PopScope(
      canPop: !busy,
      child: Scaffold(
        appBar: AppBar(title: Text('Photos & videos · ${widget.name}', overflow: TextOverflow.ellipsis), backgroundColor: TG.bg),
        body: RefreshIndicator(
          onRefresh: _load,
          child: ListView(padding: EdgeInsets.fromLTRB(14, 14, 14, 24 + MediaQuery.of(context).viewPadding.bottom), children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.icon(
                  onPressed: busy || loading || full ? null : _addPhotos,
                  icon: const Icon(Icons.add_photo_alternate_outlined),
                  label: const Text('Add photos')),
              OutlinedButton.icon(
                  onPressed: busy || loading || full ? null : _addVideo,
                  icon: const Icon(Icons.videocam_outlined),
                  label: const Text('Add video')),
            ]),
            gap(6),
            mu('${media.length} / $maxFiles · photos are shrunk before upload; videos up to $maxVideoMb MB. '
                'Everyone sees the changes when their app next refreshes the places.',
                size: 12),
            if (busy) ...[
              gap(10),
              Row(children: [spin(16), gap(8), mu(sending)]),
            ],
            if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 10), child: Text(msg, style: const TextStyle(color: TG.bad))),
            gap(14),
            if (loading)
              const Skel(2)
            else if (media.isEmpty)
              mu('No photos or videos yet. Add some so travellers can see the place.')
            else
              Wrap(spacing: 8, runSpacing: 8, children: [for (final m in media) _tile(m)]),
            if (changed) ...[gap(14), mu('Saved. The place shows these photos and videos now.', size: 12)],
          ]),
        ),
      ),
    );
  }
}
