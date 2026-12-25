import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';

import '../app_state.dart';
import '../theme.dart';
import 'chat.dart';

/// How instantchat works, and a pretend chat to try it in. Shown once to
/// new people, and from Settings after that.
class TutorialScreen extends StatelessWidget {
  const TutorialScreen({super.key, this.first = false});

  /// Right after choosing a PIN.
  final bool first;

  static const _points = [
    (CupertinoIcons.person_2, 'Meet to add someone', 'Hold your phones together. Nobody can find you otherwise.'),
    (CupertinoIcons.chat_bubble_2, 'Write at any time', 'If they are away, your message waits for them, locked. It is forgotten once it arrives.'),
    (CupertinoIcons.lock, 'Saved on your phones only', 'Your chats are encrypted with your PIN. There is no copy anywhere else.'),
    (CupertinoIcons.timer, 'Make messages disappear', 'Tap the picture at the top of a chat to choose how long they stay.'),
  ];

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (app.gate != Gate.open) return const SizedBox();
    return Screen(
      heading: first ? null : 'Tutorial',
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        Expanded(
          child: SingleChildScrollView(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              const SizedBox(height: 16),
              if (first) ...[const Logo(size: 56), const SizedBox(height: 12)],
              Text('How It Works', style: title(context)),
              const SizedBox(height: 24),
              for (final (icon, heading, detail) in _points)
                Padding(
                  padding: const EdgeInsets.only(bottom: 22),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, spacing: 16, children: [
                    Icon(icon, size: 30, color: shade(context, tint)),
                    Expanded(
                      child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
                        Text(heading, style: body(context).copyWith(fontWeight: FontWeight.w600)),
                        Text(detail, style: body(context, CupertinoColors.secondaryLabel).copyWith(fontSize: 15)),
                      ]),
                    ),
                  ]),
                ),
            ]),
          ),
        ),
        const SizedBox(height: 12),
        Button('Try a Chat', onTap: () async {
          final nav = Navigator.of(context);
          await app.practise();
          if (!nav.mounted) return;
          unawaited(nav.push(CupertinoPageRoute<void>(builder: (_) => const ThreadScreen(practiceId))));
          await app.finishTutorial();
        }),
        const SizedBox(height: 8),
        Text('A pretend chat that never leaves your phone.', textAlign: TextAlign.center, style: small(context)),
        if (first)
          CupertinoButton(onPressed: () => unawaited(app.finishTutorial()), child: const Text('Skip')),
      ]),
    );
  }
}
