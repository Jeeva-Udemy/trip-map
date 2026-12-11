import 'package:flutter/material.dart';

import '../core/config.dart';
import '../services/auth.dart';
import '../services/day_plan.dart';
import '../services/offline_tiles.dart';
import 'common.dart';
import 'content_ui.dart';
import 'help_sheet.dart';
import 'nav_extras_ui.dart';
import 'places_sheet.dart';
import 'regions_sheet.dart';
import 'trip_extras_ui.dart';
import 'trip_tab.dart';

/// Settings: account, appearance, navigation, offline maps, contributing and help — everything that used to
/// sit in the map's "⋯" options, the theme switches and the profile cards at the top of each tab.
void openSettings(BuildContext context) {
  showModalBottomSheet(
      useSafeArea: true,
      context: context,
      isScrollControlled: true,
      builder: (_) => FractionallySizedBox(heightFactor: .92, child: SettingsSheet(outer: context)));
}

/// Start "Suggest a place": back on the map, drop a pin (or use your live location).
void startSuggest() {
  final a = app;
  if (a.curTab != 'map') a.go('map');
  a.sugPage = false;
  a.sugMode = true;
  if (a.pinPt != null && a.pinPt!.review) a.pinPt = null;
  a.sheet('peek');
  a.notify();
}

class SettingsSheet extends StatelessWidget {
  /// The page the sheet was opened from: other sheets open there after this one closes.
  final BuildContext outer;
  const SettingsSheet({super.key, required this.outer});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
      listenable: app,
      builder: (context, _) {
        final a = app;
        // close Settings, then open the next sheet from the page underneath
        void then(void Function(BuildContext c) f) {
          Navigator.pop(context);
          if (outer.mounted) f(outer);
        }

        Widget tile(IconData ic, String t, String sub, VoidCallback? on, {Widget? trailing}) => ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 4),
              leading: Icon(ic, color: on == null ? TG.mu : TG.tx),
              title: Text(t, style: const TextStyle(fontWeight: FontWeight.w600)),
              subtitle: sub.isEmpty ? null : Text(sub, style: TextStyle(color: TG.mu, fontSize: TS.s)),
              trailing: trailing ?? (on == null ? null : Icon(Icons.chevron_right, color: TG.mu)),
              enabled: on != null,
              onTap: on,
            );
        Widget section(String t) => Padding(
              padding: const EdgeInsets.only(top: 14, bottom: 2, left: 4),
              child: Text(t.toUpperCase(),
                  style: TextStyle(fontSize: TS.xs, letterSpacing: .8, fontWeight: FontWeight.w700, color: TG.mu)),
            );
        return Column(children: [
          sheetHead(context, 'Settings', icon: Icons.settings_outlined),
          Expanded(
            child: ListView(padding: const EdgeInsets.fromLTRB(14, 0, 14, 24), children: [
              ProfileCard(),
              section('Appearance'),
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 6),
                child: SegmentedButton<String>(
                  showSelectedIcon: false,
                  segments: const [
                    ButtonSegment(value: 'system', icon: Icon(Icons.brightness_auto), label: Text('System')),
                    ButtonSegment(value: 'light', icon: Icon(Icons.light_mode_outlined), label: Text('Light')),
                    ButtonSegment(value: 'dark', icon: Icon(Icons.dark_mode_outlined), label: Text('Dark')),
                  ],
                  selected: {TG.mode},
                  onSelectionChanged: (v) => setTheme(v.first),
                ),
              ),
              mu('The map has its own Light / Dark colours under the Layers button on the map.', size: TS.s),
              section('Navigation'),
              tile(Icons.record_voice_over_outlined, 'Voice & navigation', 'Spoken directions, language, avoid tolls…',
                  () => then(openNavSettings)),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                secondary: Icon(Icons.where_to_vote_outlined, color: TG.tx),
                value: a.autoVisit,
                title: const Text('Mark places visited on arrival', style: TextStyle(fontWeight: FontWeight.w600)),
                subtitle: Text('While navigating, a place is ticked once you stop there, and navigation goes on to the next one',
                    style: TextStyle(color: TG.mu, fontSize: TS.s)),
                onChanged: (v) => a.autoVisit = v,
              ),
              section('Trip days'),
              tile(Icons.wb_twilight, 'Day starts at ${DayPlan.clock(DayPlan.startMin)}', 'The day plan counts from here',
                  () => pickDayStart(context)),
              tile(Icons.nights_stay_outlined, 'Day ends at ${DayPlan.clock(DayPlan.endMin)}',
                  'Places that would end later don’t fit in the day', () => pickDayEnd(context)),
              section('Offline'),
              tile(
                  Icons.download_for_offline_outlined,
                  'Save this trip offline',
                  a.dest != null ? 'Map, places and route for ${a.dest!.name}' : 'Search a destination on the map first',
                  a.dest == null
                      ? null
                      : () {
                          Navigator.pop(context);
                          a.go('map');
                          a.saveOffline((pts, paths, prog) => OfflineTiles.save(a.dest!.name, pts, paths, TG.light, prog));
                        }),
              tile(Icons.place_outlined, 'Offline places', 'Place search that works without internet', () => then(openPlacesSheet)),
              tile(Icons.map_outlined, 'Download map regions', 'Whole districts or states for offline use', () => then(openRegions)),
              section('Contribute'),
              tile(Icons.add_location_alt_outlined, 'Suggest a missing place', 'Drop a pin, add photos — an admin checks it', () {
                Navigator.pop(context);
                startSuggest();
              }),
              section('Ideas & help'),
              tile(Icons.wb_sunny_outlined, 'Seasonal trip ideas', 'Where to go this time of year', () => then(openSeasonal)),
              tile(Icons.help_outline, 'Help & support', 'Questions, problems, ideas', () => then(openHelp),
                  trailing: a.helpDot() ? const CircleAvatar(radius: 5, backgroundColor: TG.bad) : null),
              gap(16),
              Center(child: mu('Tour Guide ${AppInfo.version}', size: TS.s)),
            ]),
          ),
        ]);
      });
}

/// The small round picture (or person icon) that opens Settings — on the map's search bar and the tab headers.
class ProfileButton extends StatelessWidget {
  const ProfileButton({super.key});
  @override
  Widget build(BuildContext context) {
    final s = Auth.sess;
    final url = s != null && !s.guest ? s.pic : '';
    final pic = url.isNotEmpty;
    return Tooltip(
      message: 'Settings & account',
      child: InkResponse(
        radius: 24,
        onTap: () => openSettings(context),
        child: Padding(
          padding: const EdgeInsets.all(4),
          child: Stack(clipBehavior: Clip.none, children: [
            CircleAvatar(
              radius: 16,
              backgroundColor: TG.soft,
              backgroundImage: pic ? NetworkImage(url) : null,
              child: pic ? null : Icon(Icons.account_circle_outlined, color: TG.tx),
            ),
            if (app.helpDot()) const Positioned(right: -1, top: -1, child: CircleAvatar(radius: 4, backgroundColor: TG.bad)),
          ]),
        ),
      ),
    );
  }
}

/// Profile / backup status (shown at the top of Settings).
class ProfileCard extends StatelessWidget {
  const ProfileCard({super.key});
  @override
  Widget build(BuildContext context) {
    final s = Auth.sess;
    if (s == null || s.guest) {
      return TgCard(
        child: Row(children: [
          CircleAvatar(backgroundColor: TG.soft, child: Icon(Icons.person_outline, color: TG.tx)),
          gap(10),
          Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const Text('Guest', style: TextStyle(fontWeight: FontWeight.w700)),
            mu('Trips are saved on this device only', size: TS.s),
          ])),
          FilledButton(
              onPressed: () {
                Navigator.maybePop(context);
                app.loginShown = true;
                app.notify();
              },
              child: const Text('Sign in')),
        ]),
      );
    }
    return TgCard(
      child: Row(children: [
        CircleAvatar(
          backgroundImage: s.pic.isNotEmpty ? NetworkImage(s.pic) : null,
          child: s.pic.isEmpty ? Text(s.name.isNotEmpty ? s.name[0] : '?') : null,
        ),
        gap(10),
        Expanded(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(s.name.isNotEmpty ? s.name : s.email, style: const TextStyle(fontWeight: FontWeight.w700)),
          mu('${s.email}${app.syTxt.isNotEmpty ? ' · ${app.syTxt}' : ''}', size: TS.s),
          const PointsChip(), // contributor points and badge
        ])),
        PopupMenuButton<String>(
          tooltip: 'Account',
          icon: const Icon(Icons.more_vert),
          onSelected: (v) async {
            if (v == 'sync') app.backupNow();
            if (v == 'out' &&
                await uiConfirm(context, 'Sign out?',
                    'Sign out of ${s.email}? Your trips stay backed up in your Google account and come back when you sign in again.',
                    'Sign out')) {
              app.signOutApp();
            }
          },
          itemBuilder: (_) => const [
            PopupMenuItem(value: 'sync', child: ListTile(leading: Icon(Icons.backup_outlined), title: Text('Back up now'))),
            PopupMenuItem(value: 'out', child: ListTile(leading: Icon(Icons.logout), title: Text('Sign out'))),
          ],
        ),
      ]),
    );
  }
}
