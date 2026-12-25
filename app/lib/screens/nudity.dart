import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../age.dart';
import '../app_state.dart';
import '../theme.dart';

/// Asks the phone's maker for the person's age, and offers the choice only to
/// adults. Without an answer it rests on the person's own word, after a wait that
/// leaves nobody a reason to push for it now.
Future<void> offerNudity(BuildContext context, Contact person, {bool replace = false}) async {
  final nav = Navigator.of(context), app = AppScope.read(context);
  if (await app.canAskPhone()) {
    if (!nav.mounted) return;
    final go = await showCupertinoDialog<bool>(
        context: nav.context,
        builder: (d) => CupertinoAlertDialog(
              title: const Text('Apple Will Ask About Your Age'),
              content: const Text('Apple only tells instantchat your age range. '
                  'instantchat never sees your birthday, ID or card, and you can choose not to share.'),
              actions: [
                CupertinoDialogAction(onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
                CupertinoDialogAction(onPressed: () => Navigator.pop(d, true), child: const Text('Continue')),
              ],
            ));
    if (go != true) return;
  }
  final age = await app.checkAge();
  if (!nav.mounted) return;
  final page = CupertinoPageRoute<void>(
      builder: (_) => age == Age.minor ? const _StaysBlocked() : NudityScreen(person, ownWord: age != Age.adult));
  await (replace ? nav.pushReplacement(page) : nav.push(page));
}

class _StaysBlocked extends StatelessWidget {
  const _StaysBlocked();
  @override
  Widget build(BuildContext context) => Screen(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          const SizedBox(height: 24),
          Text('Nudity Stays Blocked', style: title(context)),
          const SizedBox(height: 18),
          Text('This cannot be changed on your phone. Nobody was told.', style: body(context)),
          const Spacer(),
          Button('Done', onTap: () => Navigator.of(context).pop()),
        ]),
      );
}

/// Lets an adult allow nudity with one person. Worded so that saying no is the
/// easy answer, and nobody else ever learns what was chosen.
class NudityScreen extends StatelessWidget {
  const NudityScreen(this.contact, {super.key, required this.ownWord});
  final Contact contact;

  /// Nobody but the person says they are an adult.
  final bool ownWord;

  List<String> get _points => [
    'You never have to, whatever anyone says. If someone is pushing you, keep blocking.',
    'They are not told what you choose, or that anything was blocked.',
    'You must both be 18 or over, and so must everyone in the picture. Sexual images of anyone under 18 are a crime.',
    'It only counts with this person, and they have to allow it too. '
        '${ownWord ? 'It starts in 24 hours, so there is no rush.' : 'It starts the next time you unlock instantchat.'}',
    'You can turn it off on their page at any time.',
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppScope.read(context);
    void choose(bool allow) {
      app.setNudity(contact, allow, ownWord: ownWord);
      Navigator.of(context).pop();
    }

    return Screen(
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 24),
              Text('Allow Nudity?', style: title(context)),
              const SizedBox(height: 18),
              for (final p in _points)
                Padding(padding: const EdgeInsets.only(bottom: 14), child: Text(p, style: body(context))),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Button('Keep Blocking', onTap: () => choose(false)),
        const SizedBox(height: 6),
        CupertinoButton(onPressed: () => choose(true), child: const Text('I Am 18 or Over, Allow')),
      ]),
    );
  }
}
