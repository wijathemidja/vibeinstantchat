import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

/// The first is free, the rest come with the Icon & Colour Pack.
const colours = <String, Color>{
  'Blue': CupertinoColors.systemBlue,
  'Indigo': CupertinoColors.systemIndigo,
  'Purple': CupertinoColors.systemPurple,
  'Pink': CupertinoColors.systemPink,
  'Orange': CupertinoColors.systemOrange,
  'Green': CupertinoColors.systemGreen,
  'Graphite': CupertinoColors.systemGrey,
};

/// The colour in use. Set by AppState, which then rebuilds the app.
Color tint = CupertinoColors.systemBlue;
const danger = CupertinoColors.systemRed;

CupertinoThemeData get vibeinstantchatTheme => CupertinoThemeData(primaryColor: tint);

Color shade(BuildContext c, Color color) => CupertinoDynamicColor.resolve(color, c);

/// Text styles follow Apple's sizes: title 2, body and footnote.
TextStyle title(BuildContext c) => TextStyle(
    fontSize: 22,
    fontWeight: FontWeight.w600,
    letterSpacing: -.3,
    color: shade(c, CupertinoColors.label));
TextStyle body(BuildContext c, [Color color = CupertinoColors.label]) =>
    TextStyle(fontSize: 17, height: 1.3, letterSpacing: -.4, color: shade(c, color));
TextStyle small(BuildContext c, [Color color = CupertinoColors.secondaryLabel]) =>
    TextStyle(fontSize: 13, height: 1.35, letterSpacing: -.1, color: shade(c, color));

/// Full-width button. The main action is filled, the rest are tinted.
class Button extends StatelessWidget {
  const Button(this.label, {super.key, this.onTap, this.filled = true, this.color});
  final String label;
  final VoidCallback? onTap;
  final bool filled;
  final Color? color;

  @override
  Widget build(BuildContext context) {
    final c = shade(context, color ?? tint);
    final child = Text(label,
        textAlign: TextAlign.center,
        style: const TextStyle(fontSize: 17, fontWeight: FontWeight.w600, letterSpacing: -.4));
    return SizedBox(
      width: double.infinity,
      child: filled
          ? CupertinoButton.filled(
              color: c,
              foregroundColor: onTap == null
                  ? shade(context, CupertinoColors.tertiaryLabel)
                  : CupertinoColors.white,
              onPressed: onTap, child: child)
          : CupertinoButton.tinted(color: c, foregroundColor: c, onPressed: onTap, child: child),
    );
  }
}

class IconAction extends StatelessWidget {
  const IconAction(this.icon, this.label, this.onTap, {super.key, this.color, this.size = 24});
  final IconData icon;
  final String label;
  final VoidCallback? onTap;
  final Color? color;
  final double size;
  @override
  Widget build(BuildContext context) => CupertinoButton(
      padding: EdgeInsets.zero,
      minimumSize: const Size.square(44),
      onPressed: onTap,
      child: Icon(icon, semanticLabel: label, size: size, color: shade(context, color ?? tint)));
}

/// Screen with a standard navigation bar and side margins.
class Screen extends StatelessWidget {
  const Screen({super.key, this.heading, this.trailing, required this.child});
  final String? heading;
  final Widget? trailing;
  final Widget child;

  @override
  Widget build(BuildContext context) => CupertinoPageScaffold(
        navigationBar: heading == null
            ? null
            : CupertinoNavigationBar(middle: Text(heading!), trailing: trailing),
        child: SafeArea(
          child: Padding(padding: const EdgeInsets.fromLTRB(20, 16, 20, 16), child: child),
        ),
      );
}

Future<void> push(BuildContext c, Widget w) =>
    Navigator.of(c).push(CupertinoPageRoute<void>(builder: (_) => w));

/// For the name someone is given on this phone.
class NameField extends StatelessWidget {
  const NameField(this.controller, {super.key, this.autofocus = false, this.onSubmitted});
  final TextEditingController controller;
  final bool autofocus;
  final void Function(String)? onSubmitted;

  @override
  Widget build(BuildContext context) => CupertinoTextField(
        controller: controller,
        autofocus: autofocus,
        onSubmitted: onSubmitted,
        placeholder: 'Name (optional)',
        style: body(context),
        textCapitalization: TextCapitalization.words,
        textInputAction: TextInputAction.done,
        clearButtonMode: OverlayVisibilityMode.editing,
        // Keep the keyboard from learning who this phone's owner knows.
        autocorrect: false,
        enableSuggestions: false,
        enableIMEPersonalizedLearning: false,
        autofillHints: null,
        inputFormatters: [LengthLimitingTextInputFormatter(30)],
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
        decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: shade(context, CupertinoColors.tertiarySystemFill)),
      );
}

Future<bool> confirm(BuildContext c, String heading, String detail, String action) async =>
    await showCupertinoDialog<bool>(
        context: c,
        builder: (d) => CupertinoAlertDialog(title: Text(heading), content: Text(detail), actions: [
              CupertinoDialogAction(
                  isDefaultAction: true, onPressed: () => Navigator.pop(d, false), child: const Text('Cancel')),
              CupertinoDialogAction(
                  isDestructiveAction: true, onPressed: () => Navigator.pop(d, true), child: Text(action)),
            ])) ??
    false;

/// The logo: an i with a coloured dot.
class Logo extends StatelessWidget {
  const Logo({super.key, this.size = 72});
  final double size;
  @override
  Widget build(BuildContext context) => CustomPaint(
      size: Size.square(size),
      painter: LogoPainter(shade(context, CupertinoColors.label), shade(context, tint)));
}

/// Same shape as branding/build.py draws.
class LogoPainter extends CustomPainter {
  const LogoPainter(this.color, this.dot, {this.glow = false});
  final Color color, dot;
  final bool glow;
  @override
  void paint(Canvas canvas, Size s) {
    final u = s.width / 100;
    final stem = Path()
      ..moveTo(50 * u, 47 * u)
      ..lineTo(50 * u, 77 * u);
    void draw(MaskFilter? blur) {
      canvas
        ..drawPath(
            stem,
            Paint()
              ..style = PaintingStyle.stroke
              ..strokeCap = StrokeCap.round
              ..strokeJoin = StrokeJoin.round
              ..strokeWidth = (glow ? 10 : 15) * u
              ..maskFilter = blur
              ..color = color)
        ..drawCircle(
            Offset(50 * u, 23 * u),
            9 * u,
            Paint()
              ..maskFilter = blur
              ..color = dot);
    }

    if (glow) draw(MaskFilter.blur(BlurStyle.normal, 7 * u));
    draw(null);
  }

  @override
  bool shouldRepaint(LogoPainter old) => old.color != color || old.dot != dot || old.glow != glow;
}

/// App icons, named as on the home screen. The first two are free.
class IconLook {
  const IconLook(this.name, this.back, this.stem, this.dot, {this.glow = false, this.free = false});
  final String name;
  final Color back, stem, dot;
  final bool glow, free;
}

const iconLooks = [
  IconLook('Night', Color(0xFF0B0B0F), Color(0xFFFFFFFF), Color(0xFF0A84FF), free: true),
  IconLook('Day', Color(0xFFFFFFFF), Color(0xFF0B0B0F), Color(0xFF007AFF), free: true),
  IconLook('Neon', Color(0xFF07070B), Color(0xFF3DF5FF), Color(0xFFFF3DF2), glow: true),
  IconLook('Ember', Color(0xFFFF5A36), Color(0xFFFFFFFF), Color(0xFF2B0A02)),
  IconLook('Forest', Color(0xFF0F3D2E), Color(0xFFEAF7EF), Color(0xFF5BE49B)),
  IconLook('Violet', Color(0xFF5B3DF5), Color(0xFFFFFFFF), Color(0xFFFFD84D)),
  IconLook('Mono', Color(0xFF1C1C1E), Color(0xFF8E8E93), Color(0xFFFFFFFF)),
];

/// The names are never shown. Screen readers speak them.
const avatarNames = {
  '🦊': 'Fox', '🐙': 'Octopus', '🦉': 'Owl', '🐝': 'Bee', '🐢': 'Turtle', '🦋': 'Butterfly', //
  '🐳': 'Whale', '🦩': 'Flamingo', '🐸': 'Frog', '🐼': 'Panda', '🦔': 'Hedgehog', '🐞': 'Ladybird',
  '🌵': 'Cactus', '🍄': 'Mushroom', '🌙': 'Moon', '⚡': 'Lightning', '🔥': 'Fire', '🌊': 'Wave',
  '🍋': 'Lemon', '🍒': 'Cherries', '🎈': 'Balloon', '🎲': 'Dice', '🚀': 'Rocket', '🪐': 'Planet',
};

/// The symbol is private to this phone. [accent] recolours the backdrop, and
/// every phone in a chat derives the same new one each time.
class Avatar extends StatelessWidget {
  /// For pictures drawn without a phone's own emoji.
  @visibleForTesting
  static String? font;

  const Avatar(this.symbol, {super.key, this.accent, this.size = 56});

  /// Null for someone in a group whom this phone has never met.
  final String? symbol;
  final int? accent;
  final double size;

  @override
  Widget build(BuildContext context) {
    final a = accent;
    final dark = CupertinoTheme.brightnessOf(context) == Brightness.dark;
    Color c(double shift) =>
        HSLColor.fromAHSL(1, ((a ?? 0) + shift) % 360, .7, dark ? .36 : .72).toColor();
    return Container(
      width: size,
      height: size,
      alignment: Alignment.center,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        color: shade(context, CupertinoColors.tertiarySystemFill),
        gradient: a == null
            ? null
            : LinearGradient(
                begin: Alignment.topLeft, end: Alignment.bottomRight, colors: [c(0), c(50)]),
      ),
      child: symbol == null
          ? Icon(CupertinoIcons.person_fill,
              size: size * .55, color: shade(context, CupertinoColors.label).withValues(alpha: .6))
          : Text(symbol!, style: TextStyle(fontFamily: font, fontSize: size * .52, height: 1.2)),
    );
  }
}

/// Up to four overlapping avatars.
class AvatarRow extends StatelessWidget {
  const AvatarRow(this.children, {super.key, this.size = 34});
  final List<Avatar> children;
  final double size;
  @override
  Widget build(BuildContext context) {
    final shown = children.take(4).toList();
    final more = children.length - shown.length;
    return Row(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        height: size,
        width: shown.isEmpty ? 0 : size + (shown.length - 1) * size * .7,
        child: Stack(children: [
          for (final (i, a) in shown.indexed) Positioned(left: i * size * .7, child: a),
        ]),
      ),
      if (more > 0) Padding(padding: const EdgeInsets.only(left: 6), child: Text('+$more', style: small(context))),
    ]);
  }
}
