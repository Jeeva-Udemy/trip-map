import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';

import '../core/config.dart';
import '../core/log.dart';
import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import '../services/backend.dart';
import '../services/google_map.dart';
import '../services/map_style.dart';
import '../services/net.dart';
import 'common.dart';

const hpt = [
  ('problem', 'Problem', '🐞', 'What went wrong? What were you doing when it happened?'),
  ('question', 'Question', '❓', 'What would you like to know?'),
  ('idea', 'Idea', '💡', 'What would make Tour Guide better for you?'),
  ('feedback', 'Feedback', '💬', 'Tell us what you like or what feels hard to use.'),
];

const faq = [
  ('How do I plan a trip?',
      'Open the Trip tab, type a destination (and a start place if you like), choose dates and tap “Find tourist places”. Pick the places you want with “Choose”, then tap “Save trip”.'),
  ('How do I open my trip in Google Maps?',
      'Save the trip first, then open the menu on the trip bar (⋮) → “Open in Google Maps”. Long trips are split by day, because Google Maps allows up to 10 stops per route.'),
  ('Can I use the app without internet?',
      'Yes. While online, open a trip, then Settings (your picture on the search bar) → “Save this trip offline”. The map, route, places and photos are kept on your phone.'),
  ('How do I add a stop on the way?',
      'On the Map tab, open the search bar, tap the ⊕ (Add a stop) button, type the place and tap Go. Drag the handle on the left of a stop to reorder it, ✕ removes it.'),
  ('Where do I find bike rentals, guides and gate passes?',
      'Open a trip on the map: “Bike & car rentals” and “Guides” are above the list of places when we know some there. Places that must be booked before you go are marked “Gate pass needed”, and the app reminds you. Tick “I have booked this” to stop the reminder.'),
  ('A place is missing or wrong — what do I do?',
      'Use “Add place” on the map to suggest it with photos. An admin checks it and it then appears for everyone. For wrong details, send us a Problem here.'),
  ('Where are my trips saved?',
      'Signed in with Google, trips are backed up to your own Google Drive and appear on all your devices. As a guest, they stay on this device only.'),
];

String hpTypeTxt(String t) {
  final x = hpt.where((q) => q.$1 == t).firstOrNull ?? hpt[3];
  return '${x.$3} ${x.$2}';
}

String devInfo() {
  final mq = WidgetsBinding.instance.platformDispatcher.views.first;
  final s = mq.physicalSize / mq.devicePixelRatio;
  final d = app.dest;
  return [
    'App: Tour Guide ${AppInfo.version}',
    'Platform: ${kIsWeb ? 'web' : defaultTargetPlatform.name}',
    'Screen: ${s.width.round()}×${s.height.round()} · ${mq.devicePixelRatio}x',
    'Online: ${Net.online ? 'yes' : 'no'} · Account: ${Auth.signedIn ? 'Google' : 'guest'}',
    'Tab: ${app.curTab}${d != null ? ' · Trip: ${d.titleText}${d.from != null ? ' (from ${d.from!.name})' : ''}' : ''}',
    'Map: ${MapStyle.lyr()} · ${GMap.on ? 'Google' : Net.ttTiles() ? 'TomTom' : 'Esri/OpenStreetMap'} · TomTom: ${Net.ttAvail() ? 'yes' : 'no'}',
    'Time zone: ${DateTime.now().timeZoneName}',
  ].join('\n');
}

/// [devInfo] for crash reports: never throws (the crash may have happened before the app was ready).
String devInfoSafe() {
  try {
    return devInfo();
  } catch (_) {
    return 'App: Tour Guide ${AppInfo.version} · ${kIsWeb ? 'web' : defaultTargetPlatform.name}';
  }
}

void openHelp(BuildContext context, [String? type]) {
  showAppSheet(useSafeArea: true,
      context: context,
      isScrollControlled: true,
      backgroundColor: TG.card,
      builder: (_) => FractionallySizedBox(heightFactor: .92, child: HelpSheet(type: type)));
}

class HelpSheet extends StatefulWidget {
  final String? type;
  const HelpSheet({super.key, this.type});
  @override
  State<HelpSheet> createState() => _HelpSheetState();
}

class _HelpSheetState extends State<HelpSheet> {
  String type = 'problem';
  final msgC = TextEditingController(text: toS(Store.ls('hpDraft')));
  bool dev = true, showDev = false, sending = false, ok = false;
  String err = '';
  ({String name, String type, Uint8List bytes})? shot;

  @override
  void initState() {
    super.initState();
    if (widget.type != null) type = widget.type!;
    app.loadMineSup().then((_) {
      if (mounted) setState(() {});
      if ((app.supMine ?? []).any((r) => toS(r['reply']).isNotEmpty)) Store.lsSet('supSeen', nowMs());
    });
  }

  Future<void> _pickShot() async {
    try {
      final f = await ImagePicker().pickImage(source: ImageSource.gallery, maxWidth: 1600, maxHeight: 1600, imageQuality: 85);
      if (f == null) return;
      final b = await f.readAsBytes();
      setState(() => shot = (name: f.name.isEmpty ? 'screenshot.jpg' : f.name, type: f.mimeType ?? 'image/jpeg', bytes: b));
    } catch (_) {
      setState(() => err = 'Please choose a picture (screenshot).');
    }
  }

  Future<void> _send() async {
    final m = msgC.text.trim();
    if (!Auth.signedIn) {
      Navigator.pop(context);
      app.loginShown = true;
      app.notify();
      return;
    }
    if (m.length < 5) {
      setState(() => err = 'Please write a few words so we understand.');
      return;
    }
    final item = <String, dynamic>{
      'type': type,
      'name': Auth.sess?.name ?? '',
      'message': m,
      'device': dev ? devInfo() : '',
      'log': dev ? Log.tail(4000) : '', // what the app did just before (only with "send device details")
      'page': '${app.curTab}${app.dest != null ? ' · ${app.dest!.titleText}' : ''}',
    };
    if (!Net.online || !Backend.on) {
      app.supQueue(item);
      _done('You are offline — your message is saved and will be sent automatically when you are back online.');
      return;
    }
    setState(() {
      sending = true;
      err = '';
    });
    try {
      if (shot != null) item['file'] = {'name': shot!.name, 'type': shot!.type, 'data': base64Encode(shot!.bytes)};
      await Auth.withTok();
      await Backend.api('support', {'item': item}, 60);
      _done('Thanks! Your message reached us. You will see our reply under “Your messages”.');
      await app.loadMineSup();
    } catch (e) {
      setState(() => err = errMsg(e, 'Could not send. Please check your connection and try again.'));
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  void _done(String t) {
    msgC.clear();
    Store.lsSet('hpDraft', null);
    setState(() {
      shot = null;
      err = t;
      ok = true;
    });
    app.toast('Message sent to Tour Guide support');
  }

  Widget _item(Map<String, dynamic> r) {
    final st = r['status'] == 'resolved' ? 'Resolved' : (r['status'] == 'queued' ? 'Waiting to send' : 'Open');
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(borderRadius: BorderRadius.circular(12), border: Border.all(color: TG.bd)),
      child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        Row(children: [
          Text(hpTypeTxt(toS(r['type'])), style: const TextStyle(fontWeight: FontWeight.w700)),
          gap(8),
          if (r['created'] != null) mu(_date(r['created']), size: 12),
          const Spacer(),
          Badge2(st, green: st == 'Resolved'),
        ]),
        gap(4),
        Text(toS(r['message'])),
        if (toS(r['reply']).isNotEmpty)
          Container(
            margin: const EdgeInsets.only(top: 8),
            padding: const EdgeInsets.all(8),
            decoration: BoxDecoration(color: TG.soft, borderRadius: BorderRadius.circular(10)),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              mu('Reply from Tour Guide team${r['repliedAt'] != null ? ' · ${_date(r['repliedAt'])}' : ''}', size: 11.5),
              Text(toS(r['reply'])),
            ]),
          ),
      ]),
    );
  }

  static String _date(dynamic v) {
    if (v is num) return dayMon(v);
    final d = DateTime.tryParse(toS(v));
    return d == null ? '' : dayMon(d.millisecondsSinceEpoch);
  }

  @override
  Widget build(BuildContext context) {
    final x = hpt.firstWhere((q) => q.$1 == type);
    final guest = !Auth.signedIn;
    return ListenableBuilder(
      listenable: app,
      builder: (_, __) => ListView(padding: const EdgeInsets.all(16), children: [
        Row(children: [
          const Expanded(child: Text('Help & Support', style: TextStyle(fontSize: TS.xl, fontWeight: FontWeight.w700))),
          IconButton(tooltip: 'Close', onPressed: () => Navigator.pop(context), icon: const Icon(Icons.close)),
        ]),
        mu('Something not working, or an idea to make Tour Guide better? Tell us here — we read every message and reply in this screen.'),
        gap(12),
        const Text('What is it about?'),
        gap(6),
        Wrap(spacing: 6, children: [
          for (final q in hpt)
            ChoiceChip(label: Text('${q.$3} ${q.$2}'), selected: type == q.$1, onSelected: (_) => setState(() => type = q.$1)),
        ]),
        gap(10),
        TextField(
          controller: msgC,
          maxLines: 5,
          maxLength: 3000,
          decoration: InputDecoration(labelText: 'Your message', hintText: x.$4),
          onChanged: (v) {
            Store.lsSet('hpDraft', v);
            if (err.isNotEmpty && !ok) setState(() => err = '');
          },
        ),
        Row(children: [
          OutlinedButton(onPressed: _pickShot, child: const Text('Add a screenshot')),
          gap(8),
          if (shot != null) ...[
            ClipRRect(borderRadius: BorderRadius.circular(6), child: Image.memory(shot!.bytes, width: 48, height: 48, fit: BoxFit.cover)),
            TextButton(onPressed: () => setState(() => shot = null), child: const Text('Remove')),
          ],
        ]),
        Row(children: [
          Checkbox(value: dev, onChanged: (v) => setState(() => dev = v ?? true)),
          const Expanded(child: Text('Include device and app details')),
          TextButton(onPressed: () => setState(() => showDev = !showDev), child: Text(showDev ? '(hide)' : "(see what's sent)")),
        ]),
        if (showDev)
          Container(
              padding: const EdgeInsets.all(8),
              color: TG.soft,
              child: Text(devInfo(), style: const TextStyle(fontFamily: 'monospace', fontSize: TS.s))),
        gap(8),
        FilledButton(
            onPressed: sending ? null : _send,
            child: sending ? spin(16) : Text(guest ? 'Sign in with Google to send' : 'Send ${x.$2.toLowerCase()}')),
        if (err.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: Text(err, style: TextStyle(color: ok ? TG.ok : TG.bad))),
        gap(16),
        const Text('Your messages', style: TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
        gap(6),
        if (guest)
          mu('Sign in with Google to send messages and see our replies here.')
        else ...[
          for (final q in app.supQ())
            _item({...asMap(q['item']), 'created': q['at'], 'status': 'queued'}),
          if (app.supMine == null && app.supQ().isEmpty) const Skel(1),
          for (final r in app.supMine ?? <Map<String, dynamic>>[]) _item(r),
          if (app.supMine != null && app.supMine!.isEmpty && app.supQ().isEmpty) mu('No messages yet.'),
        ],
        gap(16),
        const Text('Quick answers', style: TextStyle(fontWeight: FontWeight.w700, fontSize: TS.l)),
        for (final q in faq)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(q.$1, style: const TextStyle(fontSize: TS.body)),
            children: [Padding(padding: const EdgeInsets.only(bottom: 10), child: Text(q.$2, style: TextStyle(color: TG.mu)))],
          ),
      ]),
    );
  }
}
