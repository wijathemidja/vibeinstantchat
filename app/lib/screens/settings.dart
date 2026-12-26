import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'lock.dart';
import 'plus.dart';
import 'rules.dart';
import 'tutorial.dart';

class SettingsScreen extends StatelessWidget {
  const SettingsScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (app.gate != Gate.open) return const SizedBox();
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(middle: Text('Settings')),
      child: SafeArea(
        child: ListView(children: [
          CupertinoListSection.insetGrouped(hasLeading: false, children: [
            CupertinoListTile(
                title: const Text('instantchat Plus'),
                additionalInfo: app.purchases.plus ? Text('+${app.purchases.level * Quota.perUpgrade}') : null,
                trailing: const CupertinoListTileChevron(),
                onTap: () => push(context, const PlusScreen())),
            CupertinoListTile(
                title: const Text('Icon and Colour'),
                trailing: const CupertinoListTileChevron(),
                onTap: () => push(context, const LookScreen())),
          ]),
          if (app.pushSupported)
            CupertinoListSection.insetGrouped(
            hasLeading: false,
              footer: Text(
                  app.ultra
                      ? 'Off while Ultra Secure is on.'
                      : app.pushDenied && app.data.push
                      ? 'Notifications are blocked. Allow them for instantchat in the iPhone Settings app.'
                      : 'Tells you that a message is waiting, never who from. Apple and your relay can see that '
                          'this phone was notified, and when.',
                  style: small(context)),
              children: [
                CupertinoListTile(
                    title: const Text('Notifications'),
                    trailing: CupertinoSwitch(
                        value: app.data.push && !app.ultra, onChanged: app.ultra ? null : app.setPush)),
              ],
            ),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text(
                'A duress ${app.password ? 'password' : 'PIN'} erases everything and opens an empty app.',
                style: small(context)),
            children: [
              CupertinoListTile(
                  title: Text(app.password ? 'Change Password' : 'Change PIN'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () => push(context, const ChangeCodeScreen())),
              CupertinoListTile(
                  title: Text(app.password ? 'Duress Password' : 'Duress PIN'),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () => push(context, const DuressScreen())),
            ],
          ),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text(
                app.ultra || app.relayAddress?.onion != null
                    ? 'Connects only through Tor, so nobody, including the relay, can see where you are. '
                        'Slower to connect, and turns off notifications.'
                    : 'Hides where you are by using Tor. Your relay does not offer this.',
                style: small(context)),
            children: [
              CupertinoListTile(
                  title: const Text('Ultra Secure'),
                  trailing: CupertinoSwitch(
                      value: app.ultra,
                      onChanged: app.ultra || app.relayAddress?.onion != null ? app.setUltra : null)),
            ],
          ),
          CupertinoListSection.insetGrouped(hasLeading: false, children: [
            CupertinoListTile(
                title: const Text('Relay'),
                additionalInfo: ConstrainedBox(
                    constraints: const BoxConstraints(maxWidth: 200),
                    child: Text(app.relayUrl.isEmpty ? 'Not set' : (app.relayAddress?.url ?? app.relayAddress?.onion)?.host ?? 'Not valid',
                        maxLines: 1, overflow: TextOverflow.ellipsis)),
                trailing: const CupertinoListTileChevron(),
                onTap: () => push(context, const RelayScreen())),
          ]),
          CupertinoListSection.insetGrouped(hasLeading: false, children: [
            for (final (label, to) in const [
              ('Tutorial', TutorialScreen()),
              ('Rules and Safety', RulesScreen()),
              ('Terms of Service', LegalScreen.terms()),
              ('Privacy Policy', LegalScreen.privacy()),
            ])
              CupertinoListTile(
                  title: Text(label),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () => push(context, to)),
          ]),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text('Deletes your PIN, people, chats and settings from this phone.', style: small(context)),
            children: [
              CupertinoListTile(
                  title: Text('Erase Everything', style: TextStyle(color: shade(context, danger))),
                  onTap: () async {
                    if (await confirm(context, 'Erase Everything?', 'This cannot be undone.', 'Erase')) {
                      if (context.mounted) Navigator.of(context).popUntil((r) => r.isFirst);
                      await app.eraseEverything();
                    }
                  }),
            ],
          ),
        ]),
      ),
    );
  }
}

class ChangeCodeScreen extends StatefulWidget {
  const ChangeCodeScreen({super.key});
  @override
  State<ChangeCodeScreen> createState() => _ChangeCodeScreenState();
}

class _ChangeCodeScreenState extends State<ChangeCodeScreen> {
  bool _allowed = false;
  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    final kind = app.password ? 'password' : 'PIN';
    return Screen(
      heading: app.password ? 'Change Password' : 'Change PIN',
      child: SingleChildScrollView(
        child: _allowed
            ? Column(children: [
                Text('If you set up a duress PIN or password, this removes it. Set it again afterwards.',
                    style: body(context, CupertinoColors.secondaryLabel)),
                const SizedBox(height: 24),
                ChooseCode(onCode: (c, password) async {
                  await app.changePin(c, password: password);
                  if (context.mounted) Navigator.pop(context);
                  return null;
                }),
              ])
            : CodeEntry(
                password: app.password,
                prompt: 'Enter your current $kind',
                onDone: (c) async {
                  if (!await app.isMainPin(c)) return wrongCode(app.password);
                  if (mounted) setState(() => _allowed = true);
                  return null;
                }),
      ),
    );
  }
}

class DuressScreen extends StatelessWidget {
  const DuressScreen({super.key});
  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    final kind = app.password ? 'password' : 'PIN';
    final title = app.password ? 'Duress Password' : 'Duress PIN';
    // Never says whether one is already set: someone may be watching.
    return Screen(
      heading: title,
      child: SingleChildScrollView(
        child: Column(children: [
          Text(
              'Entering this $kind permanently erases everyone you have added and opens an empty app. '
              'There is no warning and no undo.\n\n'
              'Your usual $kind then stops working, and this one opens instantchat from then on. '
              'You can change it in Settings.',
              style: body(context, CupertinoColors.secondaryLabel)),
          const SizedBox(height: 24),
          NewCode(
              password: app.password,
              prompt: 'Choose a duress $kind',
              onCode: (p) async {
                if (!await app.setDuressPin(p)) return 'Choose something different from your main $kind.';
                if (context.mounted) Navigator.pop(context);
                return null;
              }),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: Button('Remove $title', filled: false, onTap: () async {
              await app.setDuressPin(null);
              if (context.mounted) Navigator.pop(context);
            }),
          ),
        ]),
      ),
    );
  }
}

class RelayScreen extends StatefulWidget {
  const RelayScreen({super.key});
  @override
  State<RelayScreen> createState() => _RelayScreenState();
}

class _RelayScreenState extends State<RelayScreen> {
  late final _url = TextEditingController(text: AppScope.read(context).data.relay);
  String? _error;

  @override
  void dispose() {
    _url.dispose();
    super.dispose();
  }

  Future<void> _save(String? v) async {
    try {
      await AppScope.read(context).setRelay(v);
      if (mounted) Navigator.pop(context);
    } on ArgumentError {
      setState(() => _error = 'Paste the whole relay link, including the part after #, or type a home address like 192.168.1.20');
    }
  }

  @override
  Widget build(BuildContext context) => Screen(
        heading: 'Relay',
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Text(
              'The relay passes encrypted messages along and stores nothing. You can run your own. '
              'You and the people you talk to must use the same one.',
              style: body(context, CupertinoColors.secondaryLabel)),
          const SizedBox(height: 20),
          CupertinoTextField(
            controller: _url,
            style: body(context),
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.url,
            placeholder: 'wss://relay.example.com/s1#…',
            padding: const EdgeInsets.all(14),
            decoration: BoxDecoration(
                color: shade(context, CupertinoColors.tertiarySystemFill), borderRadius: BorderRadius.circular(12)),
          ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 8), child: Text(_error!, style: small(context, danger))),
          const SizedBox(height: 10),
          Text(
              'A home address works only on that Wi-Fi. Your messages stay encrypted, but others on the network '
              'can see that you are using instantchat.',
              style: small(context)),
          const SizedBox(height: 16),
          Button('Save', onTap: () => _save(_url.text.trim())),
          const SizedBox(height: 10),
          Button('Use the Default', filled: false, onTap: () => _save(null)),
        ]),
      );
}
