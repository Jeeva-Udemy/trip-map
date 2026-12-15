import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/net.dart';
import 'common.dart';

const cats = [
  'viewpoint', 'waterfall', 'lake', 'dam', 'temple', 'church', 'mosque', 'fort / heritage', 'museum',
  'park / garden', 'beach', 'trek / hill', 'forest / wildlife', 'boating', 'food spot', 'other'
];

class SugFile {
  final String name, type;
  final Uint8List bytes;
  SugFile(this.name, this.type, this.bytes);
  bool get video => type.startsWith('video');
}

/// The suggestion being written (kept when you go back to move the pin).
class SugDraft {
  final name = TextEditingController(), desc = TextEditingController();
  String cat = '', own = 'public';
  final fee = FeeVal();
  final time = TimeForm();
  final files = <SugFile>[];
  void reset() {
    name.clear();
    desc.clear();
    cat = '';
    own = 'public';
    fee.reset();
    time.reset();
    files.clear();
  }
}

final sugDraft = SugDraft();

void openSuggest(BuildContext context) {
  if (app.pinPt == null) return;
  app.sugMode = false;
  app.notify();
  Navigator.of(context).push(MaterialPageRoute(builder: (_) => const SuggestPage()));
}

String _mime(String name, String? m, bool video) {
  if (m != null && m.isNotEmpty) return m;
  final e = name.split('.').last.toLowerCase();
  if (video) return e == 'webm' ? 'video/webm' : (e == 'mov' ? 'video/quicktime' : 'video/mp4');
  return e == 'png' ? 'image/png' : (e == 'webp' ? 'image/webp' : 'image/jpeg');
}

class SuggestPage extends StatefulWidget {
  const SuggestPage({super.key});
  @override
  State<SuggestPage> createState() => _SuggestPageState();
}

class _SuggestPageState extends State<SuggestPage> {
  String msg = '';
  bool sending = false, noPhotoOk = false;
  SugDraft get s => sugDraft;

  int get ni => s.files.where((f) => !f.video).length;
  int get nv => s.files.where((f) => f.video).length;

  Future<void> _addPhotos() async {
    try {
      final l = await ImagePicker().pickMultiImage(maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      for (final f in l) {
        if (ni >= 6) {
          setState(() => msg = 'Up to 6 photos.');
          break;
        }
        s.files.add(SugFile(f.name, _mime(f.name, f.mimeType, false), await f.readAsBytes()));
      }
      setState(() {});
    } catch (_) {}
  }

  Future<void> _addVideo() async {
    if (nv >= 2) {
      setState(() => msg = 'Up to 2 videos.');
      return;
    }
    try {
      final f = await ImagePicker().pickVideo(source: ImageSource.gallery);
      if (f == null) return;
      if (await f.length() > 25 * 1024 * 1024) {
        setState(() => msg = '“${f.name}” is larger than 25 MB. Trim the video and try again.');
        return;
      }
      s.files.add(SugFile(f.name, _mime(f.name, f.mimeType, true), await f.readAsBytes()));
      setState(() {});
    } catch (_) {}
  }

  void _done(String m) {
    s.reset();
    app.pinPt = null;
    app.sugMode = false;
    app.notify();
    app.toast(m, ms: 6000);
    Navigator.of(context).pop();
  }

  Future<void> _send() async {
    final p = app.pinPt;
    if (p == null) return;
    final fee = s.fee.val;
    if (s.name.text.trim().isEmpty) {
      setState(() => msg = 'Please enter the place name.');
      return;
    }
    if (s.cat.isEmpty) {
      setState(() => msg = 'Please choose a category.');
      return;
    }
    if (fee == null) {
      setState(() => msg = 'Enter the entry fee amount, or choose “Not sure”.');
      return;
    }
    if (!Auth.signedIn) {
      app.loginShown = true;
      app.notify();
      Navigator.of(context).pop();
      return;
    }
    if (s.files.isEmpty && !noPhotoOk) {
      if (await uiConfirm(context, 'Send without photos?', 'Photos help the admin check the place before it is published.', 'Send anyway')) {
        noPhotoOk = true;
        _send();
      }
      return;
    }
    noPhotoOk = false;
    setState(() {
      sending = true;
      msg = '';
    });
    app.loader(true, 'Sending “${s.name.text.trim()}”', s.files.isNotEmpty ? 'Preparing photos…' : 'Saving the details…');
    final item = <String, dynamic>{
      'qid': 'q${nowMs()}',
      'req': {
        'name': s.name.text.trim(),
        'category': s.cat,
        'description': s.desc.text.trim(),
        'lat': p.a,
        'lng': p.o,
        'fee': fee,
        'ownership': s.own,
        'season': s.time.season,
        'tod': s.time.tod,
        'tip': s.time.tip.text.trim(),
      },
      'files': [for (final f in s.files) {'name': f.name, 'type': f.type, 'data': base64Encode(f.bytes)}],
      'created': nowMs(),
      'uid': app.uid,
    };
    final size = s.files.fold<int>(0, (t, f) => t + f.bytes.length);
    Future<void> queue(String why) async {
      // photos / videos are kept as files; the queue item only keeps their ids
      final files = <Map<String, dynamic>>[];
      try {
        for (var i = 0; i < s.files.length; i++) {
          final id = '${item['qid']}_$i';
          await Store.putBlob(id, s.files[i].bytes);
          files.add({'name': s.files[i].name, 'type': s.files[i].type, 'blob': id});
        }
      } catch (_) {
        // no file storage (very old browser): small files can still wait inside the item
        if (size > 4 * 1024 * 1024) {
          setState(() => msg = 'The photos/videos are too big to keep on this device. Connect to the internet and send again.');
          return;
        }
        files
          ..clear()
          ..addAll([for (final f in s.files) {'name': f.name, 'type': f.type, 'data': base64Encode(f.bytes)}]);
      }
      await Store.put('q', toS(item['qid']), {...item, 'files': files});
      _done('Saved on this phone — it will be sent automatically $why.');
    }

    try {
      if (!Net.online) {
        await queue('when you are back online');
      } else if (!Backend.on) {
        await queue('once community places are set up');
      } else {
        await Auth.withTok();
        app.loader(true, null, 'Sending the details…');
        try {
          await app.sendReq(item, (t) => app.loader(true, null, t));
          _done('Thanks! Your suggestion was sent for review.');
          app.loadMine();
        } catch (e) {
          if (RegExp('internet|reach|offline|Failed', caseSensitive: false).hasMatch('$e')) {
            await queue('when the connection is better');
          } else {
            rethrow;
          }
        }
      }
    } catch (e) {
      if (mounted) setState(() => msg = errMsg(e, 'Could not send. Please try again.'));
    } finally {
      app.loader(false);
      if (mounted) setState(() => sending = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final p = app.pinPt;
    final guest = !Auth.signedIn;
    return Scaffold(
      appBar: AppBar(title: const Text('Suggest a tourist place'), backgroundColor: TG.bg),
      // keeps the last fields above the phone's back / home buttons
      body: ListView(padding: EdgeInsets.fromLTRB(14, 14, 14, 14 + MediaQuery.of(context).viewPadding.bottom), children: [
        TgCard(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            mu('Location'),
            Row(children: [
              Expanded(
                  child: Text(
                      p == null
                          ? '—'
                          : '${p.a.toStringAsFixed(5)}, ${p.o.toStringAsFixed(5)}${p.acc > 0 ? ' (±${p.acc.round()} m)' : ''}',
                      style: const TextStyle(fontWeight: FontWeight.w700))),
              OutlinedButton(
                  onPressed: () {
                    app.sugMode = true;
                    if (p != null) app.focusOn(p.a, p.o);
                    app.notify();
                    Navigator.of(context).pop();
                  },
                  child: const Text('Change pin')),
            ]),
            gap(12),
            TextField(
                controller: s.name,
                maxLength: 120,
                decoration: const InputDecoration(labelText: 'Place name', hintText: 'e.g. Kiliyur Falls')),
            DropdownButtonFormField<String>(
              initialValue: s.cat.isEmpty ? null : s.cat,
              decoration: const InputDecoration(labelText: 'Category'),
              hint: const Text('Choose a category…'),
              items: [for (final c in cats) DropdownMenuItem(value: c, child: Text(c))],
              onChanged: (v) => setState(() => s.cat = v ?? ''),
            ),
            gap(10),
            DropdownButtonFormField<String>(
              initialValue: s.own,
              decoration: const InputDecoration(labelText: 'Property type'),
              items: const [
                DropdownMenuItem(value: 'public', child: Text('Public property — government / open to all')),
                DropdownMenuItem(value: 'private', child: Text('Private property — owned by a person or business')),
              ],
              isExpanded: true,
              onChanged: (v) => setState(() => s.own = v ?? 'public'),
            ),
            gap(10),
            TextField(
                controller: s.desc,
                maxLines: 3,
                maxLength: 2000,
                decoration: const InputDecoration(
                    labelText: 'What is special here? (optional)', hintText: 'How to reach, best time to visit, tips…')),
            mu('Entry fee (optional)'),
            FeeBox(s.fee),
            gap(10),
            mu('Best time to visit (optional)'),
            gap(4),
            s.time.widget(),
            gap(10),
            mu('Photos & videos'),
            gap(6),
            Wrap(spacing: 8, children: [
              OutlinedButton.icon(onPressed: _addPhotos, icon: const Icon(Icons.photo_camera_outlined), label: const Text('Add photos')),
              OutlinedButton.icon(onPressed: _addVideo, icon: const Icon(Icons.videocam_outlined), label: const Text('Add video')),
            ]),
            gap(4),
            mu('$ni / 6 photos · $nv / 2 videos', size: 12),
            gap(6),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (var i = 0; i < s.files.length; i++)
                Stack(children: [
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: s.files[i].video
                        ? Container(width: 84, height: 84, color: TG.soft, child: const Icon(Icons.play_circle_outline, size: 34))
                        : Image.memory(s.files[i].bytes, width: 84, height: 84, fit: BoxFit.cover),
                  ),
                  Positioned(
                      right: 0,
                      top: 0,
                      child: InkWell(
                          onTap: () => setState(() => s.files.removeAt(i)),
                          child: const CircleAvatar(radius: 11, backgroundColor: Colors.black54, child: Icon(Icons.close, size: 14, color: Colors.white)))),
                ])
            ]),
          ]),
        ),
        if (guest) Padding(padding: const EdgeInsets.only(bottom: 8), child: mu('Suggestions need a Google sign-in so the admin knows who sent them.')),
        FilledButton(
            onPressed: sending ? null : _send,
            child: sending ? spin(16) : Text(guest ? 'Sign in with Google to send' : 'Send for review')),
        if (msg.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(msg, style: const TextStyle(color: TG.bad))),
        gap(14),
        mu('An admin checks every suggestion. Once approved, the place appears in search results for everyone. Photos are shrunk before upload; videos up to 25 MB.'),
      ]),
    );
  }
}
