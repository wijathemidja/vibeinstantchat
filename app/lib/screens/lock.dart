import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'rules.dart';

/// Number pad entry. [onDone] returns an error to show, or null.
class PinPad extends StatefulWidget {
  const PinPad({super.key, required this.prompt, required this.onDone});
  final String prompt;
  final Future<String?> Function(String pin) onDone;
  @override
  State<PinPad> createState() => _PinPadState();
}

class _PinPadState extends State<PinPad> {
  var _pin = '';
  String? _error;
  bool _busy = false;

  Future<void> _submit() async {
    setState(() => _busy = true);
    final e = await widget.onDone(_pin);
    if (mounted) {
      setState(() {
        _busy = false;
        _pin = '';
        _error = e;
      });
    }
  }

  void _press(String k) {
    if (_busy || (k != '<' && _pin.length >= 12)) return;
    HapticFeedback.selectionClick();
    setState(() {
      _error = null;
      _pin = k == '<' ? (_pin.isEmpty ? '' : _pin.substring(0, _pin.length - 1)) : _pin + k;
    });
  }

  Widget _key(String k) => Padding(
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 7),
        child: CupertinoButton(
          padding: EdgeInsets.zero,
          minimumSize: const Size.square(74),
          borderRadius: BorderRadius.circular(37),
          color: k == '<' ? null : shade(context, CupertinoColors.tertiarySystemFill),
          onPressed: () => _press(k),
          child: k == '<'
              ? Icon(CupertinoIcons.delete_left,
                  semanticLabel: 'Delete', size: 26, color: shade(context, CupertinoColors.label))
              : Text(k,
                  style: TextStyle(
                      fontSize: 32, fontWeight: FontWeight.w400, color: shade(context, CupertinoColors.label))),
        ),
      );

  @override
  Widget build(BuildContext context) => Column(children: [
        Text(widget.prompt, style: body(context), textAlign: TextAlign.center),
        const SizedBox(height: 20),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [
          for (var i = 0; i < (_pin.length > 6 ? _pin.length : 6); i++)
            Container(
              width: 13,
              height: 13,
              margin: const EdgeInsets.symmetric(horizontal: 6),
              decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: i < _pin.length ? shade(context, CupertinoColors.label) : null,
                  border: Border.all(width: 1.2, color: shade(context, CupertinoColors.label))),
            ),
        ]),
        SizedBox(
            height: 44,
            child: Center(
                child: _busy
                    ? const CupertinoActivityIndicator()
                    : Text(_error ?? '', textAlign: TextAlign.center, style: small(context, danger)))),
        for (final r in ['123', '456', '789'])
          Row(mainAxisAlignment: MainAxisAlignment.center, children: r.split('').map(_key).toList()),
        Row(mainAxisAlignment: MainAxisAlignment.center, children: [const SizedBox(width: 92), _key('0'), _key('<')]),
        const SizedBox(height: 14),
        Button('Continue', onTap: !_busy && _pin.length >= Vault.minPin ? _submit : null),
      ]);
}

/// Password entry. [onDone] returns an error to show, or null.
class PasswordEntry extends StatefulWidget {
  const PasswordEntry({super.key, required this.prompt, required this.onDone});
  final String prompt;
  final Future<String?> Function(String password) onDone;
  @override
  State<PasswordEntry> createState() => _PasswordEntryState();
}

class _PasswordEntryState extends State<PasswordEntry> {
  final _text = TextEditingController();
  String? _error;
  bool _busy = false;

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (_busy || _text.text.length < Vault.minPassword) return;
    setState(() => _busy = true);
    final e = await widget.onDone(_text.text);
    if (mounted) {
      setState(() {
        _busy = false;
        _text.clear();
        _error = e;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Text(widget.prompt, style: body(context), textAlign: TextAlign.center),
        const SizedBox(height: 20),
        CupertinoTextField(
          controller: _text,
          obscureText: true,
          autofocus: true,
          readOnly: _busy,
          autocorrect: false,
          enableSuggestions: false,
          enableIMEPersonalizedLearning: false,
          autofillHints: null,
          placeholder: 'Password',
          style: body(context),
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
              color: shade(context, CupertinoColors.tertiarySystemFill), borderRadius: BorderRadius.circular(12)),
          onChanged: (_) => setState(() => _error = null),
          onSubmitted: (_) => _submit(),
        ),
        SizedBox(
            height: 44,
            child: Center(
                child: _busy
                    ? const CupertinoActivityIndicator()
                    : Text(_error ?? '', textAlign: TextAlign.center, style: small(context, danger)))),
        Button('Continue', onTap: !_busy && _text.text.length >= Vault.minPassword ? _submit : null),
      ]);
}

/// Asks for a PIN or password, whichever [password] says.
class CodeEntry extends StatelessWidget {
  const CodeEntry({super.key, required this.password, required this.prompt, required this.onDone});
  final bool password;
  final String prompt;
  final Future<String?> Function(String code) onDone;
  @override
  Widget build(BuildContext context) => password
      ? PasswordEntry(prompt: prompt, onDone: onDone)
      : PinPad(prompt: prompt, onDone: onDone);
}

/// Asks for a new PIN or password twice.
class NewCode extends StatefulWidget {
  const NewCode({super.key, required this.password, required this.prompt, required this.onCode});
  final bool password;
  final String prompt;
  final Future<String?> Function(String code) onCode;
  @override
  State<NewCode> createState() => _NewCodeState();
}

class _NewCodeState extends State<NewCode> {
  String? _first;
  @override
  Widget build(BuildContext context) => CodeEntry(
        password: widget.password,
        prompt: _first == null ? widget.prompt : 'Enter it again',
        onDone: (code) async {
          if (_first == null) {
            setState(() => _first = code);
            return null;
          }
          final same = _first == code;
          setState(() => _first = null);
          return same ? widget.onCode(code) : 'Those did not match. Start again.';
        },
      );
}

/// Chooses a main PIN, or a password for those who want one.
class ChooseCode extends StatefulWidget {
  const ChooseCode({super.key, required this.onCode});
  final Future<String?> Function(String code, bool password) onCode;
  @override
  State<ChooseCode> createState() => _ChooseCodeState();
}

class _ChooseCodeState extends State<ChooseCode> {
  bool _password = false;
  @override
  Widget build(BuildContext context) => Column(children: [
        NewCode(
            key: ValueKey(_password),
            password: _password,
            prompt: _password
                ? 'Choose a password of at least 8 characters.\nIt cannot be recovered.'
                : 'Choose a PIN of 6 to 12 digits.\nIt cannot be recovered.',
            onCode: (c) => widget.onCode(c, _password)),
        const SizedBox(height: 4),
        CupertinoButton(
            onPressed: () => setState(() => _password = !_password),
            child: Text(_password ? 'Use a PIN Instead' : 'Use a Password Instead')),
      ]);
}

String wrongCode(bool password) => password ? 'Wrong password' : 'Wrong PIN';

class LockScreen extends StatefulWidget {
  const LockScreen({super.key});
  @override
  State<LockScreen> createState() => _LockScreenState();
}

class _LockScreenState extends State<LockScreen> {
  bool _agreed = false;

  static String _wait(Duration d) => d.inSeconds < 90 ? '${d.inSeconds + 1} seconds' : '${d.inMinutes + 1} minutes';

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (app.gate == Gate.setup && !_agreed) return AgreeScreen(onAgree: () => setState(() => _agreed = true));
    return Screen(
      child: Center(
        child: SingleChildScrollView(
          child: Column(children: [
            const Logo(size: 72),
            Text('just talk', style: small(context)),
            const SizedBox(height: 28),
            if (app.gate == Gate.setup)
              ChooseCode(
                  key: const ValueKey('new'),
                  onCode: (c, password) async {
                    await app.createPin(c, password: password);
                    return null;
                  })
            else
              CodeEntry(
                  key: const ValueKey('unlock'),
                  password: app.password,
                  prompt: app.password ? 'Enter your password' : 'Enter your PIN',
                  onDone: (c) async {
                    try {
                      await app.unlock(c);
                      return null;
                    } on UnlockException catch (e) {
                      return switch (e.reason) {
                        UnlockFailure.wrongPin => wrongCode(app.password),
                        UnlockFailure.throttled => 'Try again in ${_wait(e.wait)}',
                        UnlockFailure.wiped => null,
                      };
                    }
                  }),
          ]),
        ),
      ),
    );
  }
}

/// Shown instead of the app on a phone that cannot be trusted.
class UnsafeScreen extends StatelessWidget {
  const UnsafeScreen({super.key});
  @override
  Widget build(BuildContext context) => Screen(
        child: Column(mainAxisAlignment: MainAxisAlignment.center, crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Icon(CupertinoIcons.exclamationmark_shield, size: 64, color: shade(context, danger)),
          const SizedBox(height: 20),
          Text('This Phone Is Not Safe', textAlign: TextAlign.center, style: title(context)),
          const SizedBox(height: 10),
          Text(
              'It looks jailbroken, rooted or modified, so other software could read your conversations. '
              'vibeinstantchat will not open here, to protect you and the people you talk to.',
              textAlign: TextAlign.center,
              style: body(context, CupertinoColors.secondaryLabel)),
          const SizedBox(height: 20),
          Text('Found: ${AppScope.of(context).problems.join(', ')}', textAlign: TextAlign.center, style: small(context)),
        ]),
      );
}
