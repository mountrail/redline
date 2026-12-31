import 'dart:convert';
import 'dart:math';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:crypto/crypto.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_secure_storage/flutter_secure_storage.dart';

import 'data.dart';
import 'lang.dart';
import 'theme.dart';

/// Password login again after this long (needs a network connection).
const kSessionHours = 24 * 30; // one month

/// PIN again after this long in the background.
const kLockMinutes = 5;

const _domain =
    'redline.local'; // never a real mailbox: NRP -> nrp@redline.local
const _store = FlutterSecureStorage();

/// Login state. Accounts are created by the admin in the Firebase console;
/// an account only works when `rl_allow/<uid>` exists with active == true.
class Auth {
  static final nav = GlobalKey<NavigatorState>();
  static final ping = ValueNotifier<int>(0);
  static bool locked = true; // every cold start begins locked

  static void changed() => ping.value++;
  static User? get user => FirebaseAuth.instance.currentUser;

  static bool get sessionOk {
    final at = Db.meta.get('login_at') as int?;
    return user != null &&
        at != null &&
        Db.now() - at < kSessionHours * 3600 * 1000;
  }

  static void _toRoot() => nav.currentState?.popUntil((r) => r.isFirst);

  static void lockNow() {
    if (!Pin.enabled) return;
    _toRoot();
    locked = true;
    changed();
  }

  static Future<void> signIn(String nrp, String password) async {
    final id = nrp.trim().toLowerCase();
    if (id.isEmpty || password.isEmpty) throw tr('Enter NRP and password');
    try {
      await FirebaseAuth.instance.signInWithEmailAndPassword(
        email: '$id@$_domain',
        password: password,
      );
    } on FirebaseAuthException catch (e) {
      var msg = 'Wrong NRP or password';
      if (e.code == 'network-request-failed') msg = 'No connection';
      if (e.code == 'too-many-requests')
        msg = 'Too many attempts. Try again later.';
      throw tr(msg);
    }
    try {
      await _loadAllow();
    } on FirebaseException {
      await FirebaseAuth.instance.signOut();
      throw tr('Could not check access. Try again.');
    } catch (_) {
      await FirebaseAuth.instance.signOut();
      rethrow;
    }
    await Db.meta.put('login_at', Db.now());
    locked = false; // they just proved who they are
    changed();
  }

  /// Reads this account's rl_allow document; throws when not allowed.
  static Future<void> _loadAllow() async {
    final s = await FirebaseFirestore.instance
        .collection('rl_allow')
        .doc(user!.uid)
        .get(const GetOptions(source: Source.server));
    final d = s.data();
    if (d == null || d['active'] != true)
      throw tr('Not authorized. Ask the admin.');
    await Db.meta.put('role', '${d['role'] ?? 'officer'}');
    await Db.meta.put('user_name', '${d['name'] ?? ''}');
    Db.isAdmin = d['role'] == 'admin';
  }

  /// Called after a permission-denied: logs out when access was revoked.
  static Future<void> recheck() async {
    try {
      await _loadAllow();
    } on FirebaseException {
      // offline: keep the session
    } catch (_) {
      await logout();
    }
  }

  static Future<void> logout() async {
    _toRoot();
    await FirebaseAuth.instance.signOut();
    await Pin.clear();
    await Db.meta.delete('pin_on'); // the next user starts with the lock on
    await Db.meta.delete('login_at');
    await Db.meta.delete('role');
    await Db.meta.delete('user_name');
    Db.isAdmin = false;
    locked = true;
    changed();
  }
}

/// 6-digit PIN kept only on this phone (salted hash in the secure storage).
class Pin {
  static bool isSet = false;
  static bool get enabled => Db.meta.get('pin_on') != false; // default: on
  static Future<void> load() async =>
      isSet = await _store.read(key: 'pin_hash') != null;

  static String _h(String salt, String pin) =>
      sha256.convert(utf8.encode('$salt:$pin')).toString();

  static Future<void> set(String pin) async {
    final salt = base64Url.encode(
      List.generate(16, (_) => Random.secure().nextInt(256)),
    );
    await _store.write(key: 'pin_salt', value: salt);
    await _store.write(key: 'pin_hash', value: _h(salt, pin));
    await _store.write(key: 'pin_fail', value: '0');
    await _store.delete(key: 'pin_until');
    isSet = true;
  }

  static Future<void> clear() async {
    for (final k in ['pin_salt', 'pin_hash', 'pin_fail', 'pin_until']) {
      await _store.delete(key: k);
    }
    isSet = false;
  }

  /// null = correct. Wrong PINs lock for longer; the 5th logs the user out.
  static Future<String?> check(String pin) async {
    final until = int.tryParse(await _store.read(key: 'pin_until') ?? '') ?? 0;
    if (Db.now() < until) {
      return '${tr('Locked. Try again in')} ${((until - Db.now()) / 1000).ceil()}s';
    }
    final salt = await _store.read(key: 'pin_salt');
    final hash = await _store.read(key: 'pin_hash');
    if (salt != null && _h(salt, pin) == hash) {
      await _store.write(key: 'pin_fail', value: '0');
      return null;
    }
    final n = (int.tryParse(await _store.read(key: 'pin_fail') ?? '') ?? 0) + 1;
    await _store.write(key: 'pin_fail', value: '$n');
    if (n >= 5) {
      await Auth.logout();
      return tr('Too many wrong PINs. Log in again.');
    }
    if (n >= 3)
      await _store.write(
        key: 'pin_until',
        value: '${Db.now() + 30000 * (n - 2)}',
      );
    return tr('Wrong PIN');
  }
}

Future<void> confirmLogout(BuildContext c) async {
  final n = Db.pending.length;
  final yes = await showDialog<bool>(
    context: c,
    builder: (d) => AlertDialog(
      content: Text(
        '${tr('Log out?')} ${n > 0 ? '$n ${tr('changes are not synced yet.')} ' : ''}'
        '${tr('You need a network connection to log in again.')}',
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(d, false),
          child: Text(tr('CANCEL')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(d, true),
          child: Text(tr('LOGOUT')),
        ),
      ],
    ),
  );
  if (yes == true) await Auth.logout();
}

// ==================================================================== gate

/// Wraps the app: login -> first-time PIN -> PIN lock -> the app.
class AuthGate extends StatefulWidget {
  const AuthGate({super.key, required this.child});
  final Widget child;

  @override
  State<AuthGate> createState() => _AuthGateState();
}

class _AuthGateState extends State<AuthGate> with WidgetsBindingObserver {
  int _bgAt = 0;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    Auth.ping.addListener(_rebuild);
    Db.isAdmin = Db.meta.get('role') == 'admin';
  }

  void _rebuild() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    Auth.ping.removeListener(_rebuild);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    if (s == AppLifecycleState.paused) _bgAt = Db.now();
    if (s == AppLifecycleState.resumed) {
      if (Pin.enabled &&
          _bgAt != 0 &&
          Db.now() - _bgAt > kLockMinutes * 60000) {
        Auth.lockNow();
      } else if (!Auth.sessionOk) {
        Auth.nav.currentState?.popUntil((r) => r.isFirst);
      }
      _bgAt = 0;
      _rebuild();
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!Auth.sessionOk) return const LoginScreen();
    if (Pin.enabled && !Pin.isSet)
      return const PinScreen(key: ValueKey('set'), setup: true);
    if (Pin.enabled && Auth.locked)
      return const PinScreen(key: ValueKey('unlock'), setup: false);
    return widget.child;
  }
}

// ================================================================== screens

class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _nrp = TextEditingController(), _pw = TextEditingController();
  String? _err;
  bool _busy = false;

  @override
  void dispose() {
    _nrp.dispose();
    _pw.dispose();
    super.dispose();
  }

  Future<void> _go() async {
    setState(() {
      _busy = true;
      _err = null;
    });
    try {
      await Auth.signIn(_nrp.text, _pw.text);
    } catch (e) {
      if (mounted) setState(() => _err = '$e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'REDLINE // ${tr('LOGIN')}',
                style: const TextStyle(
                  fontSize: 18,
                  letterSpacing: 2,
                  fontWeight: FontWeight.bold,
                ),
              ),
              const SizedBox(height: 24),
              TextField(
                controller: _nrp,
                autocorrect: false,
                enableSuggestions: false,
                textInputAction: TextInputAction.next,
                decoration: const InputDecoration(labelText: 'NRP'),
              ),
              TextField(
                controller: _pw,
                obscureText: true,
                autocorrect: false,
                enableSuggestions: false,
                onSubmitted: (_) => _go(),
                decoration: InputDecoration(labelText: tr('PASSWORD')),
              ),
              if (_err != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(
                    _err!,
                    style: const TextStyle(
                      color: kRed,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ),
              const SizedBox(height: 20),
              FilledButton(
                onPressed: _busy ? null : _go,
                child: Text(_busy ? '...' : tr('LOGIN')),
              ),
              const SizedBox(height: 16),
              Text(
                tr('Accounts are created by the admin.'),
                style: kLabel,
                textAlign: TextAlign.center,
              ),
            ],
          ),
        ),
      ),
    ),
  );
}

/// [setup]: choose a PIN (typed twice). Otherwise: enter the PIN to unlock.
class PinScreen extends StatefulWidget {
  const PinScreen({super.key, required this.setup, this.inRoute = false});
  final bool setup,
      inRoute; // inRoute: opened from Settings, so it has a back button

  @override
  State<PinScreen> createState() => _PinScreenState();
}

class _PinScreenState extends State<PinScreen> {
  final _c = TextEditingController();
  String? _first, _msg;
  bool _busy = false;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _entered(String v) async {
    if (v.length < 6 || _busy) return;
    _busy = true;
    if (widget.setup) {
      if (_first == null) {
        _first = v;
        _msg = null;
      } else if (_first == v) {
        await Pin.set(v);
        if (widget.inRoute) {
          await Db.meta.put('pin_on', true);
          if (mounted) Navigator.pop(context, true);
        } else {
          Auth.locked = false;
          Auth.changed();
        }
        return;
      } else {
        _first = null;
        _msg = tr('PINs do not match. Start again.');
      }
    } else {
      final err = await Pin.check(v);
      if (err == null) {
        Auth.locked = false;
        Auth.changed();
        return;
      }
      _msg = err;
    }
    if (!mounted) return;
    _c.clear();
    _busy = false;
    setState(() {});
  }

  @override
  Widget build(BuildContext context) {
    final title = widget.setup
        ? tr(_first == null ? 'SET A 6-DIGIT PIN' : 'REPEAT THE PIN')
        : tr('ENTER PIN');
    return Scaffold(
      appBar: widget.inRoute ? AppBar() : null,
      body: SafeArea(
        child: Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'REDLINE // ${tr(widget.setup ? 'NEW PIN' : 'LOCKED')}',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    fontSize: 18,
                    letterSpacing: 2,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 28),
                Text(title, textAlign: TextAlign.center, style: kLabel),
                TextField(
                  controller: _c,
                  autofocus: true,
                  obscureText: true,
                  maxLength: 6,
                  keyboardType: TextInputType.number,
                  inputFormatters: [FilteringTextInputFormatter.digitsOnly],
                  textAlign: TextAlign.center,
                  style: const TextStyle(fontSize: 28, letterSpacing: 10),
                  decoration: const InputDecoration(counterText: ''),
                  onChanged: _entered,
                ),
                if (_msg != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      _msg!,
                      textAlign: TextAlign.center,
                      style: const TextStyle(
                        color: kRed,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                  ),
                const SizedBox(height: 24),
                if (!widget.inRoute)
                  TextButton(
                    onPressed: () => confirmLogout(context),
                    child: Text(
                      tr(
                        widget.setup
                            ? 'CANCEL (LOG OUT)'
                            : 'FORGOT PIN? LOG OUT',
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
