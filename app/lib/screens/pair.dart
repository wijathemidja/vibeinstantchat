import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../ble_pairing.dart';
import '../theme.dart';

class AvatarPicker extends StatelessWidget {
  const AvatarPicker({super.key, required this.onPick});
  final void Function(String) onPick;
  @override
  Widget build(BuildContext context) => GridView.count(
        crossAxisCount: 4,
        mainAxisSpacing: 14,
        crossAxisSpacing: 14,
        children: [
          for (final a in avatarNames.keys) GestureDetector(
                onTap: () => onPick(a), child: Center(child: Avatar(a, size: 68))),
        ],
      );
}

class PairScreen extends StatefulWidget {
  const PairScreen({super.key});
  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  BlePairing? _ble;
  PairResult? _result;
  bool _matched = false;
  final _name = TextEditingController();
  String? _error;
  String? _stage;

  Future<void> _start(bool show) async {
    late final BlePairing ble;
    ble = BlePairing(onStage: (s) {
      if (mounted && _ble == ble) setState(() => _stage = s);
    });
    setState(() {
      _ble = ble;
      _error = null;
      _stage = null;
    });
    try {
      final r = await (show ? ble.show() : ble.scan());
      if (mounted && _ble == ble) setState(() => _result = r);
    } on Object catch (e) {
      if (mounted && _ble == ble) {
        setState(() {
          _ble = null;
          // The type of error helps with bug reports and reveals nothing private.
          _error = e is ProtocolException
              ? e.message
              : 'That did not work. Hold the phones together and try again. (${e.runtimeType})';
        });
      }
    }
  }

  void _reset([String? error]) {
    _ble?.cancel();
    setState(() {
      _ble = null;
      _result = null;
      _error = error;
    });
  }

  @override
  void dispose() {
    _ble?.cancel();
    _name.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final r = _result;
    if (_matched && r != null) {
      return Screen(
          heading: 'Who Is This?',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Name them if you like, then pick an avatar. Only you will see either.', style: body(context, CupertinoColors.secondaryLabel)),
            ...[const SizedBox(height: 16), NameField(_name)],
            const SizedBox(height: 20),
            Expanded(child: AvatarPicker(onPick: (a) async {
              await AppScope.read(context).addContact(r, a, name: _name.text);
              if (context.mounted) Navigator.pop(context);
            })),
          ]));
    }
    if (r != null) {
      return Screen(
          heading: 'Same Code?',
          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text('Read this aloud. Both phones must show exactly the same numbers.', style: body(context, CupertinoColors.secondaryLabel)),
            Expanded(
                child: Center(
                    child: FittedBox(
                        child: Text('${r.code.substring(0, 3)} ${r.code.substring(3)}',
                            style: TextStyle(
                                fontSize: 64,
                                fontWeight: FontWeight.w600,
                                color: shade(context, CupertinoColors.label),
                                fontFeatures: const [FontFeature.tabularFigures()]))))),
            Button('They Match', onTap: () => setState(() => _matched = true)),
            const SizedBox(height: 10),
            Button('They Are Different',
                filled: false,
                color: danger,
                onTap: () => _reset('Someone may be interfering. Move somewhere else and try again.')),
          ]));
    }
    final busy = _ble != null;
    CupertinoListTile choice(String label, bool show) => CupertinoListTile(
        title: Text(label),
        trailing: const CupertinoListTileChevron(),
        onTap: () => unawaited(_start(show)));
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(middle: Text('Add Someone Nearby')),
      child: SafeArea(
        child: ListView(children: [
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text(
                busy
                    ? 'Keep the phones together and leave this screen open.'
                    : 'Hold your phones together. One of you taps Show, the other taps Find.',
                style: small(context)),
            children: busy
                ? [
                    CupertinoListTile(
                        title: Text(_stage ?? 'Starting Bluetooth…', maxLines: 3),
                        trailing: const CupertinoActivityIndicator()),
                    CupertinoListTile(
                        title: Text('Cancel', style: TextStyle(color: shade(context, danger))), onTap: _reset),
                  ]
                : [choice('Show', true), choice('Find', false)],
          ),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.symmetric(horizontal: 36),
                child: Text(_error!, style: small(context, danger))),
        ]),
      ),
    );
  }
}
