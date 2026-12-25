import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'camera.dart';
import 'viewer.dart';

/// Covers calling, being called and connecting. Laid out like a phone call.
class CallScreen extends StatelessWidget {
  const CallScreen({super.key});

  Widget _round(BuildContext context, IconData icon, String label, Color color, VoidCallback onTap) =>
      Column(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
        CupertinoButton(
            padding: EdgeInsets.zero,
            minimumSize: const Size.square(72),
            borderRadius: BorderRadius.circular(36),
            color: shade(context, color),
            onPressed: onTap,
            child: Icon(icon, semanticLabel: label, size: 32, color: CupertinoColors.white)),
        ExcludeSemantics(child: Text(label, style: small(context, CupertinoColors.label))),
      ]);

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), m = app.active!;
    final incoming = m.state == CallState.incoming;
    return Screen(
        child: Column(children: [
      const SizedBox(height: 48),
      Semantics(
        label: m.peers.map(app.nameOf).join(', '),
        excludeSemantics: true,
        child: m.peers.length > 1
            ? AvatarRow([for (final p in m.peers) Avatar(app.avatarOf(p), size: 88)], size: 88)
            : Avatar(app.avatarOf(m.peer), size: 128),
      ),
      const SizedBox(height: 24),
      Text(
          switch (m.state) {
            CallState.incoming => m.isGroup ? 'wants to chat in a group' : 'wants to chat',
            CallState.connecting => 'Connecting…',
            _ => 'Calling…',
          },
          style: body(context, CupertinoColors.secondaryLabel)),
      if (incoming && m.isGroup)
        Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text('There may be people here you have not met.', style: small(context))),
      const Spacer(),
      Row(mainAxisAlignment: MainAxisAlignment.spaceEvenly, children: [
        _round(context, CupertinoIcons.xmark, incoming ? 'Decline' : 'Cancel', danger, m.hangUp),
        if (incoming) _round(context, CupertinoIcons.checkmark, 'Accept', CupertinoColors.systemGreen, m.accept),
      ]),
      const SizedBox(height: 32),
    ]));
  }
}

class ChatScreen extends StatefulWidget {
  const ChatScreen({super.key});
  @override
  State<ChatScreen> createState() => _ChatScreenState();
}

class _ChatScreenState extends State<ChatScreen> {
  final _input = TextEditingController();
  Timer? _tick;
  String? _error;

  @override
  void initState() {
    super.initState();
    _tick = Timer.periodic(const Duration(milliseconds: 250), (_) => setState(() {}));
  }

  @override
  void dispose() {
    _tick?.cancel();
    _input
      ..clear()
      ..dispose();
    super.dispose();
  }

  void _send() {
    final t = _input.text.trim();
    if (t.isEmpty) return;
    final e = AppScope.read(context).sendText(t);
    setState(() => _error = e);
    if (e == null) _input.clear();
  }

  Future<void> _camera(Conversation c) async {
    FocusScope.of(context).unfocus();
    final app = AppScope.read(context);
    final taken = await Navigator.of(context).push(CupertinoPageRoute<Captured>(
        fullscreenDialog: true,
        builder: (_) => CameraScreen(
            video: c.canSend(MediaKind.video), allow: app.allowsNudity(c), ask: () => app.askAboutNudity(c))));
    if (taken == null || !mounted) return;
    final e = app.sendMedia(taken.kind, taken.bytes);
    setState(() => _error = e);
  }

  void _open(Conversation c, Message m) {
    final bytes = c.openMedia(m);
    if (bytes == null) return;
    FocusScope.of(context).unfocus();
    final app = AppScope.read(context);
    Navigator.of(context).push(CupertinoPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => MediaScreen(m.media!.kind, bytes,
            allow: app.allowsNudity(c),
            checked: m.media!.checked,
            onChecked: () => m.media!.checked = true,
            onRefused: () => c.remove(m.media!),
            ask: () => app.askAboutNudity(c))));
  }

  /// A photo or video never appears in the list itself, only what happened.
  Widget _media(Message m, Color color) {
    final media = m.media!, photo = media.kind == MediaKind.photo;
    final name = photo ? 'Photo' : 'Video';
    final waiting = !m.mine && media.state == MediaState.ready && !media.seen;
    final text = switch (media.state) {
      MediaState.moving => '${m.mine ? 'Sending' : 'Receiving'} ${name.toLowerCase()} · ${(media.progress * 100).round()}%',
      MediaState.ready => m.mine ? '$name delivered' : 'Tap to view ${name.toLowerCase()}',
      MediaState.gone => '$name removed',
      MediaState.failed => m.mine ? '$name not sent' : '$name did not arrive',
    };
    return Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
      Icon(
          switch (media.state) {
            MediaState.gone => CupertinoIcons.eye_slash,
            MediaState.failed => CupertinoIcons.exclamationmark_circle,
            _ => photo ? CupertinoIcons.photo : CupertinoIcons.videocam,
          },
          size: 20,
          color: color),
      Flexible(
          child: Text(text,
              style: body(context).copyWith(color: color, fontWeight: waiting ? FontWeight.w600 : null))),
    ]);
  }

  Avatar _avatar(AppState app, Conversation c, int seat, double size) {
    final id = c.contactAt(seat);
    return Avatar(id == null ? null : app.avatarOf(id), accent: c.accent + seat * 67, size: size);
  }

  Widget _bubble(AppState app, Conversation c, Message m) {
    final ink = shade(context, m.mine ? CupertinoColors.white : CupertinoColors.label);
    if (m.notice) {
      return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 6, children: [
            if (!m.mine) _avatar(app, c, m.seat, 20),
            Text(m.mine ? 'You ${m.text}' : m.text, style: small(context)),
          ]));
    }
    return Row(
          textDirection: m.mine ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (c.group && !m.mine)
              Padding(padding: const EdgeInsets.only(right: 6, bottom: 3), child: _avatar(app, c, m.seat, 28)),
            Flexible(
              child: GestureDetector(
                  onTap: m.media == null ? null : () => _open(c, m),
                  child: Container(
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                decoration: BoxDecoration(
                    color: shade(context, m.mine ? tint : CupertinoColors.secondarySystemFill),
                    borderRadius: BorderRadius.circular(19)),
                child: m.media != null
                    ? _media(m, ink)
                    : Text(m.text, textDirection: TextDirection.ltr, style: body(context).copyWith(color: ink)),
              )),
            ),
            const SizedBox(width: 55),
          ]);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), m = app.active!, c = m.conversation!;
    final messages = c.messages;
    final waiting = m.ringing.length;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        automaticallyImplyLeading: false,
        transitionBetweenRoutes: false,
        leading: const SizedBox(width: 44),
        middle: AvatarRow([for (final s in c.others) _avatar(app, c, s, 34)]),
        trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: m.hangUp,
            child: Text(c.group && !c.isHost ? 'Leave' : 'End',
                style: TextStyle(color: shade(context, danger), fontSize: 17))),
      ),
      child: SafeArea(
        child: Column(children: [
          if (waiting > 0)
            Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Text('Waiting for $waiting more', style: small(context))),
          Expanded(
            child: messages.isEmpty
                    ? Center(child: Text('Messages are gone when you leave.', style: small(context)))
                    : ListView(
                        reverse: true,
                        padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                        children: [
                            for (final x in messages.reversed)
                              KeyedSubtree(key: ValueKey(x.id), child: _bubble(app, c, x))
                          ]),
          ),
          if (_error != null)
            Padding(padding: const EdgeInsets.only(top: 6), child: Text(_error!, style: small(context, danger))),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 14, 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconAction(CupertinoIcons.camera_fill, 'Camera', () => _camera(c)),
              Expanded(child: CupertinoTextField(
              controller: _input,
              style: body(context),
              placeholder: 'Message',
              minLines: 1,
              maxLines: 5,
              onSubmitted: (_) => _send(),
              textInputAction: TextInputAction.send,
              // Keep the keyboard from learning or suggesting from what is
              // typed, and keep messages off the clipboard.
              autocorrect: false,
              enableSuggestions: false,
              enableIMEPersonalizedLearning: false,
              smartDashesType: SmartDashesType.disabled,
              smartQuotesType: SmartQuotesType.disabled,
              autofillHints: null,
              enableInteractiveSelection: false,
              inputFormatters: [LengthLimitingTextInputFormatter(1000)],
              padding: const EdgeInsets.fromLTRB(14, 9, 4, 9),
              decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(21),
                  border: Border.all(color: shade(context, CupertinoColors.separator))),
              suffix: Padding(
                padding: const EdgeInsets.only(right: 4),
                child: CupertinoButton(
                    padding: EdgeInsets.zero,
                    minimumSize: const Size.square(34),
                    onPressed: _send,
                    child: Icon(CupertinoIcons.arrow_up_circle_fill,
                        semanticLabel: 'Send', size: 30, color: shade(context, tint))),
              ),
            ))]),
          ),
        ]),
      ),
    );
  }
}

