import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import '../legal.dart';
import '../theme.dart';

/// Kept the same as docs/RULES.md.
const _rules = [
  (
    'You are responsible for what you share',
    'Messages, photos and videos come from the people using vibeinstantchat, not from vibeinstantchat. They are encrypted, so nobody '
        'running vibeinstantchat can see, check or remove them. As far as the law allows, vibeinstantchat and its makers are not '
        'responsible for what people share or for any harm it causes.',
  ),
  (
    'What is never allowed',
    'Sexual content involving anyone under 18, sexual content sent to someone who has not agreed to it, threats, '
        'harassment, and anything else that is illegal or unethical.',
  ),
  (
    'Photos and videos are checked on your phone',
    'Before one is sent or opened, your phone looks for nudity and sexual content and blocks it. Two adults can '
        'each allow it with each other. Nobody is told what you chose, and you never have to. Nothing is uploaded, '
        'saved or reported. The check can miss things and can block things by mistake.',
  ),
  (
    'If someone sends you something harmful',
    'End the conversation, open their page and tap Remove. They cannot reach you again unless you meet and add '
        'them. If a child is in danger, call the police. You can report sexual images of children to the hotline '
        'for your country, listed at inhope.org.',
  ),
  (
    'Questions and complaints',
    'Write to whoever gave you this app, or to $contactAddress, which is public. Describe what happened, but '
        'never send the picture itself.',
  ),
];

class RulesText extends StatelessWidget {
  const RulesText({super.key});
  @override
  Widget build(BuildContext context) => Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
        for (final (heading, detail) in _rules) ...[
          Text(heading, style: body(context).copyWith(fontWeight: FontWeight.w600)),
          const SizedBox(height: 4),
          Text(detail, style: body(context, CupertinoColors.secondaryLabel).copyWith(fontSize: 15)),
          const SizedBox(height: 18),
        ],
      ]);
}

/// The rules, from Settings.
class RulesScreen extends StatelessWidget {
  const RulesScreen({super.key});
  @override
  Widget build(BuildContext context) =>
      Screen(
        heading: 'Rules and Safety',
        child: SingleChildScrollView(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            const RulesText(),
            const CopyAddress(),
          ]),
        ),
      );
}

class CopyAddress extends StatelessWidget {
  const CopyAddress({super.key});
  @override
  Widget build(BuildContext context) => CupertinoButton(
      padding: EdgeInsets.zero,
      onPressed: () async {
        await Clipboard.setData(const ClipboardData(text: contactAddress));
        HapticFeedback.selectionClick();
      },
      child: const Text('Copy Address'));
}

/// The terms or the privacy policy.
class LegalScreen extends StatelessWidget {
  const LegalScreen.terms({super.key}) : heading = 'Terms of Service', text = terms;
  const LegalScreen.privacy({super.key}) : heading = 'Privacy Policy', text = privacy;
  final String heading, text;

  @override
  Widget build(BuildContext context) {
    final plain = body(context, CupertinoColors.secondaryLabel).copyWith(fontSize: 15);
    final strong = TextStyle(fontWeight: FontWeight.w600, color: shade(context, CupertinoColors.label));
    // Every other part between ** is strong.
    Widget words(String s) => Text.rich(
        TextSpan(children: [
          for (final (i, part) in s.split('**').indexed) TextSpan(text: part, style: i.isOdd ? strong : null),
        ]),
        style: plain);
    return Screen(
      heading: heading,
      child: SingleChildScrollView(
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final line in text.split('\n'))
            if (line.startsWith('## '))
              Padding(
                  padding: const EdgeInsets.only(top: 12, bottom: 4),
                  child: Semantics(
                      header: true,
                      child: Text(line.substring(3), style: body(context).copyWith(fontWeight: FontWeight.w600))))
            else if (line.startsWith('- '))
              Padding(
                  padding: const EdgeInsets.only(bottom: 6),
                  child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                    ExcludeSemantics(child: SizedBox(width: 16, child: Text('•', style: plain))),
                    Expanded(child: words(line.substring(2))),
                  ]))
            else if (line.isNotEmpty)
              Padding(padding: const EdgeInsets.only(bottom: 8), child: words(line)),
          const CopyAddress(),
        ]),
      ),
    );
  }
}

/// Links to both agreements, side by side.
class LegalLinks extends StatelessWidget {
  const LegalLinks({super.key});
  @override
  Widget build(BuildContext context) {
    Widget link(String label, Widget to) => CupertinoButton(
        padding: const EdgeInsets.symmetric(horizontal: 10),
        minimumSize: const Size(44, 36),
        onPressed: () => push(context, to),
        child: Text(label, style: const TextStyle(fontSize: 13)));
    return Wrap(alignment: WrapAlignment.center, children: [
      link('Terms of Service', const LegalScreen.terms()),
      link('Privacy Policy', const LegalScreen.privacy()),
    ]);
  }
}

/// Shown before a PIN can be chosen.
class AgreeScreen extends StatelessWidget {
  const AgreeScreen({super.key, required this.onAgree});
  final VoidCallback onAgree;
  @override
  Widget build(BuildContext context) => Screen(
        child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
          Expanded(
            child: SingleChildScrollView(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                const SizedBox(height: 16),
                const Logo(size: 56),
                const SizedBox(height: 12),
                Text('Before You Start', style: title(context)),
                const SizedBox(height: 20),
                const RulesText(),
              ]),
            ),
          ),
          const SizedBox(height: 10),
          Text('By continuing you accept these rules and the Terms of Service.',
              textAlign: TextAlign.center, style: small(context)),
          const LegalLinks(),
          const SizedBox(height: 4),
          Button('Agree and Continue', onTap: onAgree),
        ]),
      );
}
