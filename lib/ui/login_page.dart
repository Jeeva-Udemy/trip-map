import 'package:flutter/material.dart';

import '../core/store.dart';
import '../core/util.dart';
import '../services/auth.dart';
import 'common.dart';

/// Sign-in screen: Continue with Google, or continue as a guest.
class LoginPage extends StatefulWidget {
  const LoginPage({super.key});
  @override
  State<LoginPage> createState() => _LoginPageState();
}

class _LoginPageState extends State<LoginPage> {
  String err = '';
  bool busy = false;

  Future<void> _signIn({bool another = false}) async {
    setState(() {
      err = '';
      busy = true;
    });
    final was = Auth.sess;
    try {
      await Auth.signIn(another: another);
      await app.enterApp(adopt: was == null || was.guest);
    } catch (e) {
      if (mounted) setState(() => err = e is String ? e : 'Google sign-in failed.');
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final last = asMap(Store.ls('lastUser'));
    final hasLast = last.isNotEmpty && Auth.canGoogle();
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: [Color(0xFF07131F), Color(0xFF1B3550), Color(0xFFB8693F), Color(0xFF08100C)],
            stops: [0, .35, .55, .8],
          ),
        ),
        child: SafeArea(
          child: Stack(children: [
            Positioned(
              right: 8,
              top: 8,
              child: IconButton(
                  tooltip: 'Light / dark mode',
                  onPressed: () => setTheme(TG.light ? 'dark' : 'light'),
                  icon: Icon(TG.light ? Icons.dark_mode : Icons.light_mode, color: Colors.white)),
            ),
            Align(
              alignment: Alignment.bottomCenter,
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(crossAxisAlignment: CrossAxisAlignment.start, mainAxisSize: MainAxisSize.min, children: [
                    Row(children: [
                      Container(
                        width: 30,
                        height: 30,
                        decoration: BoxDecoration(color: const Color(0xFF1F7A4D), borderRadius: BorderRadius.circular(8)),
                        child: const Icon(Icons.location_on, color: Colors.white, size: 20),
                      ),
                      gap(8),
                      const Text('Tour Guide', style: TextStyle(color: Colors.white, fontWeight: FontWeight.w700, fontSize: 16)),
                    ]),
                    gap(18),
                    const Text('Discover\nIndia',
                        style: TextStyle(color: Colors.white, fontSize: 44, height: 1.05, fontFamily: 'serif')),
                    const Text('one road trip at a time',
                        style: TextStyle(color: Color(0xFFF3D9A6), fontSize: 18, fontStyle: FontStyle.italic)),
                    gap(12),
                    const Text(
                        'Plan trips, pick the places you want, follow the road route and keep your trip history backed up to Google.',
                        style: TextStyle(color: Colors.white70)),
                    gap(20),
                    if (hasLast)
                      Card(
                        color: Colors.white,
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundImage: toS(last['pic']).isNotEmpty ? NetworkImage(toS(last['pic'])) : null,
                            child: toS(last['pic']).isEmpty ? Text(toS(last['name']).isNotEmpty ? toS(last['name'])[0] : '?') : null,
                          ),
                          title: Text(
                              'Continue as ${(toS(last['name']).isNotEmpty ? toS(last['name']) : toS(last['email'])).split(' ').first}',
                              style: const TextStyle(color: Colors.black87, fontWeight: FontWeight.w600)),
                          subtitle: Text(toS(last['email']), style: const TextStyle(color: Colors.black54)),
                          onTap: busy ? null : () => _signIn(),
                        ),
                      ),
                    gap(8),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        style: FilledButton.styleFrom(
                            backgroundColor: Colors.white, foregroundColor: Colors.black87, padding: const EdgeInsets.symmetric(vertical: 14)),
                        onPressed: busy ? null : () => _signIn(another: hasLast),
                        child: busy
                            ? spin(18)
                            : Text(hasLast ? 'Use another Google account' : 'Continue with Google',
                                style: const TextStyle(fontWeight: FontWeight.w600)),
                      ),
                    ),
                    if (err.isNotEmpty)
                      Padding(padding: const EdgeInsets.only(top: 8), child: Text(err, style: const TextStyle(color: Color(0xFFFFB4AB)))),
                    gap(8),
                    TextButton(
                      onPressed: busy
                          ? null
                          : () {
                              Auth.guest();
                              app.enterApp();
                            },
                      child: const Text('Continue without signing in  ›', style: TextStyle(color: Colors.white)),
                    ),
                    const Text('Without signing in, trips are kept on this device only.',
                        style: TextStyle(color: Colors.white60, fontSize: 12)),
                  ]),
                ),
              ),
            ),
          ]),
        ),
      ),
    );
  }
}
