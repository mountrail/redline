import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'auth.dart';
import 'data.dart';
import 'lang.dart';
import 'theme.dart';
import 'options.dart';

/// Asks for the current PIN (used before turning the lock off or changing it).
class _PinPrompt extends StatefulWidget {
  const _PinPrompt();

  @override
  State<_PinPrompt> createState() => _PinPromptState();
}

class _PinPromptState extends State<_PinPrompt> {
  final _c = TextEditingController();
  String? _err;

  @override
  void dispose() {
    _c.dispose();
    super.dispose();
  }

  Future<void> _entered(String v) async {
    if (v.length < 6) return;
    final e = await Pin.check(v);
    if (!mounted) return; // 5th wrong PIN logs out and closes everything
    if (e == null) {
      Navigator.pop(context, true);
      return;
    }
    _c.clear();
    setState(() => _err = e);
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
    title: Text(tr('ENTER PIN')),
    content: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        TextField(
          controller: _c,
          autofocus: true,
          obscureText: true,
          maxLength: 6,
          keyboardType: TextInputType.number,
          inputFormatters: [FilteringTextInputFormatter.digitsOnly],
          textAlign: TextAlign.center,
          style: const TextStyle(fontSize: 24, letterSpacing: 8),
          decoration: const InputDecoration(counterText: ''),
          onChanged: _entered,
        ),
        if (_err != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _err!,
              style: const TextStyle(color: kRed, fontWeight: FontWeight.bold),
            ),
          ),
      ],
    ),
    actions: [
      TextButton(
        onPressed: () => Navigator.pop(context, false),
        child: Text(tr('CANCEL')),
      ),
    ],
  );
}

Future<bool> _askPin(BuildContext c) async =>
    await showDialog<bool>(
      context: c,
      barrierDismissible: false,
      builder: (_) => const _PinPrompt(),
    ) ==
    true;

class SettingsScreen extends StatefulWidget {
  const SettingsScreen({super.key});

  @override
  State<SettingsScreen> createState() => _SettingsScreenState();
}

class _SettingsScreenState extends State<SettingsScreen> {
  Future<void> _togglePin(bool on) async {
    if (on) {
      // new PIN typed twice; the lock only turns on when that succeeds
      await Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => const PinScreen(setup: true, inRoute: true),
        ),
      );
    } else {
      if (!await _askPin(context)) return;
      await Pin.clear();
      await Db.meta.put('pin_on', false);
      Auth.locked = false;
      Auth.changed();
    }
    if (mounted) setState(() {});
  }

  Future<void> _changePin() async {
    if (!await _askPin(context) || !mounted) return;
    await Navigator.push(
      context,
      MaterialPageRoute(
        builder: (_) => const PinScreen(setup: true, inRoute: true),
      ),
    );
  }

  Widget _row(
    String label, {
    String? value,
    Widget? trailing,
    VoidCallback? onTap,
  }) => ListTile(
    contentPadding: EdgeInsets.zero,
    title: Text(tr(label), style: kLabel),
    subtitle: value == null
        ? null
        : Text(value, style: const TextStyle(fontSize: 15)),
    trailing: trailing,
    onTap: onTap,
  );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: lang,
    builder: (_, __) {
      final pinOn = Pin.enabled;
      final left =
          (((Db.meta.get('login_at') as int?) ?? 0) +
              kSessionHours * 3600000 -
              Db.now()) /
          86400000;
      return Scaffold(
        appBar: AppBar(title: Text('REDLINE // ${tr('SETTINGS')}')),
        body: ListView(
          padding: const EdgeInsets.all(20),
          children: [
            _row(
              'ACCOUNT',
              value:
                  '${Db.meta.get('user_name') ?? ''} [${Db.isAdmin ? 'ADMIN' : 'OFFICER'}]',
            ),
            _row(
              'SESSION',
              value: '${left.ceil().clamp(0, 9999)} ${tr('days left')}',
            ),
            const Divider(height: 28),
            _row(
              'LANGUAGE',
              value: lang.value.toUpperCase(),
              trailing: const Icon(Icons.language, size: 20),
              onTap: toggleLang,
            ),
            _row(
              'LETING LIST',
              trailing: const Icon(Icons.chevron_right, color: kDim),
              onTap: () => Navigator.push(
                context,
                MaterialPageRoute(
                  builder: (_) =>
                      const OptionsScreen(kind: 'leting', title: 'LETING'),
                ),
              ),
            ),
            const Divider(height: 28),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: Text(tr('PIN LOCK'), style: kLabel),
              subtitle: Text(
                tr(pinOn ? 'ON' : 'OFF'),
                style: const TextStyle(fontSize: 15),
              ),
              value: pinOn,
              onChanged: _togglePin,
            ),
            if (!pinOn)
              Text(
                tr('Anyone holding this unlocked phone can open the app.'),
                style: kLabel,
              ),
            if (pinOn)
              _row(
                'CHANGE PIN',
                trailing: const Icon(Icons.chevron_right, color: kDim),
                onTap: _changePin,
              ),
            if (pinOn)
              _row(
                'LOCK NOW',
                trailing: const Icon(Icons.lock_outline, size: 20),
                onTap: Auth.lockNow,
              ),
            const Divider(height: 28),
            _row(
              'LOGOUT',
              trailing: const Icon(Icons.logout, size: 20),
              onTap: () => confirmLogout(context),
            ),
          ],
        ),
      );
    },
  );
}
