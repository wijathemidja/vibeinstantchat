import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'camera.dart';
import 'nudity.dart';
import 'pair.dart';
import 'viewer.dart';

/// Someone in a group may be a stranger, who gets a colour instead of a picture.
Avatar memberAvatar(AppState app, Thread t, Peer p, double size) => Avatar(
    p.contact == null ? null : app.avatarOf(p.contact),
    accent: t.isGroup ? p.seat * 67 + t.id.codeUnits.fold(0, (a, b) => a + b) : null,
    size: size);

String _name(ChatMessage m) => m.kind == ChatKind.photo ? 'Photo' : 'Video';

/// What the list of chats says about a message.
String previewOf(ChatMessage m, {bool group = false}) => switch (m.kind) {
      ChatKind.notice => '${m.mine ? 'You' : group ? 'Someone' : 'They'} ${m.text}',
      ChatKind.photo || ChatKind.video => '${m.mine ? 'You: ' : ''}${_name(m)}',
      _ => '${m.mine ? 'You: ' : ''}${m.text}',
    };

class ThreadScreen extends StatefulWidget {
  const ThreadScreen(this.id, {super.key});
  final String id;
  @override
  State<ThreadScreen> createState() => _ThreadScreenState();
}

class _ThreadScreenState extends State<ThreadScreen> {
  final _input = TextEditingController();
  String? _error;
  late final AppState _app = AppScope.read(context);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _app.viewing = widget.id;
  }

  @override
  void dispose() {
    if (_app.viewing == widget.id) _app.viewing = null;
    if (widget.id == practiceId) _app.stopPractice();
    _input
      ..clear()
      ..dispose();
    super.dispose();
  }

  Future<void> _send(Thread t) async {
    final text = _input.text.trim();
    if (text.isEmpty) return;
    _input.clear();
    final e = await _app.sendText(t, text);
    if (!mounted) return;
    setState(() => _error = e);
    if (e != null && _input.text.isEmpty) _input.text = text;
  }

  Future<void> _camera(Thread t) async {
    FocusScope.of(context).unfocus();
    final person = _app.contactOf(t);
    final taken = await Navigator.of(context).push(CupertinoPageRoute<Captured>(
        fullscreenDialog: true,
        builder: (_) => CameraScreen(
            video: _app.chatsOf(t.id)!.canSend(t, MediaKind.video),
            allow: _app.allowsNudity(person),
            ask: () => _app.askAboutNudity(person))));
    if (taken == null || !mounted) return;
    final e = await _app.sendMedia(t, taken.kind, taken.bytes);
    if (mounted) setState(() => _error = e);
  }

  Future<void> _open(Threads c, Thread t, ChatMessage m) async {
    final nav = Navigator.of(context), bytes = await c.openMedia(m);
    if (bytes == null || !nav.mounted) return;
    FocusManager.instance.primaryFocus?.unfocus();
    final person = _app.contactOf(t);
    await nav.push(CupertinoPageRoute<void>(
        fullscreenDialog: true,
        builder: (_) => MediaScreen(m.mediaKind, bytes,
            allow: _app.allowsNudity(person),
            checked: m.checked,
            onChecked: () => unawaited(c.setChecked(t, m)),
            onRefused: () => unawaited(c.refuse(t, m)),
            ask: () => _app.askAboutNudity(person))));
    bytes.fillRange(0, bytes.length, 0);
  }

  void _options(Threads c, Thread t, ChatMessage m) {
    showCupertinoModalPopup<void>(
      context: context,
      builder: (sheet) => CupertinoActionSheet(
        actions: [
          if (m.mine && m.state(DateTime.now()) == ChatState.failed)
            CupertinoActionSheetAction(
                onPressed: () {
                  Navigator.pop(sheet);
                  unawaited(c.resend(t, m));
                },
                child: const Text('Try Again')),
          CupertinoActionSheetAction(
              isDestructiveAction: true,
              onPressed: () {
                Navigator.pop(sheet);
                unawaited(c.delete(t, m));
              },
              child: const Text('Delete on This Phone')),
        ],
        cancelButton:
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(sheet), child: const Text('Cancel')),
      ),
    );
  }

  /// A photo or video never appears in the list itself.
  Widget _media(ChatMessage m, Color color) {
    final photo = m.kind == ChatKind.photo, name = _name(m);
    final sending = m.mine && m.state(DateTime.now()) == ChatState.sending;
    final text = m.gone
        ? '$name removed'
        : !m.complete || sending && m.progress > 0
            ? '${m.mine ? 'Sending' : 'Receiving'} ${name.toLowerCase()} · ${(m.progress * 100).round()}%'
            : m.mine
                ? name
                : 'Tap to view ${name.toLowerCase()}';
    return Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
      Icon(m.gone ? CupertinoIcons.eye_slash : photo ? CupertinoIcons.photo : CupertinoIcons.videocam,
          size: 20, color: color),
      Flexible(child: Text(text, style: body(context).copyWith(color: color))),
    ]);
  }

  Widget _bubble(Threads c, Thread t, ChatMessage m, bool latest) {
    final ink = shade(context, m.mine ? CupertinoColors.white : CupertinoColors.label);
    final from = m.mine ? null : t.peer(m.seat!);
    if (m.kind == ChatKind.notice) {
      return Padding(
          padding: const EdgeInsets.symmetric(vertical: 10),
          child: Row(mainAxisAlignment: MainAxisAlignment.center, spacing: 6, children: [
            if (from != null) memberAvatar(_app, t, from, 20),
            Flexible(
                child: Text(m.mine ? 'You ${m.text}' : t.isGroup ? m.text : previewOf(m),
                    textAlign: TextAlign.center, style: small(context))),
          ]));
    }
    final state = m.mine ? m.state(DateTime.now()) : null;
    final below = switch (state) {
      ChatState.failed => 'Not delivered. Hold to try again.',
      ChatState.sending when latest => _app.online || t.id == practiceId ? 'Sending' : 'Sends when you are online',
      ChatState.waiting when latest => 'Sent',
      ChatState.delivered when latest => 'Delivered',
      _ => null,
    };
    return Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
      if (t.isGroup && from != null)
        if (_app.givenName(from.contact) case final name?)
          Padding(padding: const EdgeInsets.fromLTRB(40, 6, 6, 0), child: Text(name, style: small(context))),
      Row(
          textDirection: m.mine ? TextDirection.rtl : TextDirection.ltr,
          crossAxisAlignment: CrossAxisAlignment.end,
          children: [
            if (t.isGroup && from != null)
              Padding(
                  padding: const EdgeInsets.only(right: 6, bottom: 3), child: memberAvatar(_app, t, from, 28)),
            Flexible(
              child: GestureDetector(
                  onTap: m.isMedia ? () => unawaited(_open(c, t, m)) : null,
                  onLongPress: () => _options(c, t, m),
                  child: Container(
                margin: const EdgeInsets.symmetric(vertical: 3),
                padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
                decoration: BoxDecoration(
                    color: shade(context, m.mine ? tint : CupertinoColors.secondarySystemFill),
                    borderRadius: BorderRadius.circular(19)),
                child: m.isMedia
                    ? _media(m, ink)
                    : Text(m.text, textDirection: TextDirection.ltr, style: body(context).copyWith(color: ink)),
              )),
            ),
            const SizedBox(width: 55),
          ]),
      if (below != null)
        Padding(
            padding: const EdgeInsets.fromLTRB(6, 0, 6, 4),
            child: Text(below,
                textAlign: TextAlign.right,
                style: small(context, state == ChatState.failed ? danger : CupertinoColors.secondaryLabel))),
    ]);
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), c = app.chatsOf(widget.id), t = c?[widget.id];
    if (c == null || t == null || t.leaving) return const CupertinoPageScaffold(child: SizedBox());
    if (t.all.any((m) => !m.mine && !m.read && m.complete) && (ModalRoute.of(context)?.isCurrent ?? true)) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && identical(app.chatsOf(widget.id), c)) c.markRead(t);
      });
    }
    final messages = t.messages.toList().reversed.toList();
    final name = t.isGroup ? null : app.givenName(t.contact);
    final latest = messages.indexWhere((m) => m.mine && m.kind != ChatKind.notice);
    final practice = t.id == practiceId;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        transitionBetweenRoutes: false,
        middle: Semantics(
          label: practice ? 'Practice' : name == null ? 'Chat details' : '$name, chat details',
          button: !practice,
          child: GestureDetector(
            behavior: HitTestBehavior.opaque,
            onTap: practice ? null : () => push(context, DetailsScreen(t.id)),
            child: ExcludeSemantics(
                child: Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
              AvatarRow([for (final p in t.here) memberAvatar(app, t, p, 34)]),
              if (name != null) Flexible(child: Text(name, maxLines: 1, overflow: TextOverflow.ellipsis)),
            ])),
          ),
        ),
      ),
      child: SafeArea(
        child: Column(children: [
          Expanded(
            child: messages.isEmpty
                ? Center(child: Text('Only your two phones will have what you write here.', style: small(context)))
                : ListView.builder(
                    reverse: true,
                    padding: const EdgeInsets.fromLTRB(14, 12, 14, 6),
                    itemCount: messages.length,
                    itemBuilder: (_, i) => KeyedSubtree(
                        key: ValueKey(messages[i].id), child: _bubble(c, t, messages[i], i == latest))),
          ),
          if (_error != null)
            Padding(
                padding: const EdgeInsets.fromLTRB(16, 6, 16, 0),
                child: Text(_error!, textAlign: TextAlign.center, style: small(context, danger))),
          Padding(
            padding: const EdgeInsets.fromLTRB(4, 8, 14, 10),
            child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
              IconAction(CupertinoIcons.camera_fill, 'Camera', () => _camera(t)),
              Expanded(child: CupertinoTextField(
              controller: _input,
              style: body(context),
              placeholder: t.timer > Duration.zero ? 'Disappears after ${Threads.spell(t.timer)}' : 'Message',
              minLines: 1,
              maxLines: 5,
              onSubmitted: (_) => unawaited(_send(t)),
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
                    onPressed: () => unawaited(_send(t)),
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

/// The person or group behind a chat, and what can be changed about it.
class DetailsScreen extends StatelessWidget {
  const DetailsScreen(this.id, {super.key});
  final String id;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), chats = app.chats, t = chats?[id];
    if (chats == null || t == null || t.leaving) return const CupertinoPageScaffold(child: SizedBox());
    final c = app.contactOf(t);
    TextStyle row(Color color) => TextStyle(color: shade(context, color));
    void home() => Navigator.of(context).popUntil((r) => r.isFirst);
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(),
      child: SafeArea(
        child: ListView(children: [
          const SizedBox(height: 12),
          Center(
              child: Semantics(
                  label: t.isGroup ? 'Group' : app.nameOf(t.contact),
                  excludeSemantics: true,
                  child: t.isGroup
                      ? Wrap(spacing: 10, runSpacing: 10, alignment: WrapAlignment.center, children: [
                          for (final p in t.here) memberAvatar(app, t, p, 72),
                        ])
                      : Avatar(app.avatarOf(t.contact), size: 120))),
          if (c?.name case final name?)
            Padding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 0),
                child: ExcludeSemantics(child: Text(name, textAlign: TextAlign.center, style: title(context)))),
          const SizedBox(height: 16),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text(
                'Counts from when a message is read, on both phones. Either of you can change it. '
                'It cannot stop anyone from keeping a copy in another way.',
                style: small(context)),
            children: [
              CupertinoListTile(
                  title: const Text('Disappearing Messages'),
                  additionalInfo: Text(t.timer == Duration.zero ? 'Off' : Threads.spell(t.timer)),
                  trailing: const CupertinoListTileChevron(),
                  onTap: () => push(context, TimerScreen(id))),
            ],
          ),
          if (c != null)
            CupertinoListSection.insetGrouped(
                hasLeading: false,
                footer: Text('Only you see the name and avatar.', style: small(context)),
                children: [
              CupertinoListTile(
                  title: Text(c.name == null ? 'Add Name' : 'Change Name', style: row(tint)),
                  onTap: () => push(context, NameScreen(c))),
              CupertinoListTile(
                  title: Text('Change Avatar', style: row(tint)),
                  onTap: () => push(
                      context,
                      Screen(
                          heading: 'Avatar',
                          child: AvatarPicker(onPick: (a) {
                            app.setAvatar(c, a);
                            Navigator.pop(context);
                          })))),
            ]),
          // Only for those who were asked, so that it suggests nothing.
          if (c?.nudity case final allowed? when !app.isMinor)
            CupertinoListSection.insetGrouped(
              hasLeading: false,
              footer: Text(
                  '${allowed && (c!.nudityFrom?.isAfter(DateTime.now()) ?? false) ? 'Starts 24 hours after you turned it on. ' : ''}'
                  'They are never told what you choose.',
                  style: small(context)),
              children: [
                CupertinoListTile(
                  title: const Text('Allow Nudity'),
                  trailing: CupertinoSwitch(
                      value: allowed,
                      onChanged: (on) => on ? offerNudity(context, c!) : app.setNudity(c!, false)),
                ),
              ],
            ),
          CupertinoListSection.insetGrouped(hasLeading: false, children: [
            CupertinoListTile(
                title: Text('Delete Messages', style: row(danger)),
                onTap: () async {
                  if (await confirm(context, 'Delete Messages?',
                      'They are deleted from this phone only.', 'Delete')) {
                    await chats.clear(t);
                  }
                }),
            if (c != null)
              CupertinoListTile(
                  title: Text('Remove', style: row(danger)),
                  onTap: () async {
                    if (await confirm(context, 'Remove This Person?',
                        'This deletes your chat. You will have to meet again to add them back.', 'Remove')) {
                      if (context.mounted) home();
                      await app.removeContact(c);
                    }
                  }),
            if (t.isGroup)
              CupertinoListTile(
                  title: Text('Leave Group', style: row(danger)),
                  onTap: () async {
                    if (await confirm(
                        context, 'Leave This Group?', 'This deletes the chat. The others are told.', 'Leave')) {
                      if (context.mounted) home();
                      await chats.remove(t);
                    }
                  }),
          ]),
        ]),
      ),
    );
  }
}

/// Names someone, on this phone only.
class NameScreen extends StatefulWidget {
  const NameScreen(this.contact, {super.key});
  final Contact contact;
  @override
  State<NameScreen> createState() => _NameScreenState();
}

class _NameScreenState extends State<NameScreen> {
  late final _name = TextEditingController(text: widget.contact.name);

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  void _save() {
    unawaited(AppScope.read(context).setName(widget.contact, _name.text));
    Navigator.pop(context);
  }

  @override
  Widget build(BuildContext context) => Screen(
      heading: 'Name',
      trailing: CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: _save,
          child: const Text('Save', style: TextStyle(fontWeight: FontWeight.w600))),
      child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
        NameField(_name, autofocus: true, onSubmitted: (_) => _save()),
        const SizedBox(height: 12),
        Text('It stays on this phone. They are not told. Leave it empty for no name.', style: small(context)),
      ]));
}

class TimerScreen extends StatelessWidget {
  const TimerScreen(this.id, {super.key});
  final String id;

  static const _choices = [
    Duration.zero,
    Duration(minutes: 5),
    Duration(hours: 1),
    Duration(days: 1),
    Duration(days: 7),
    Duration(days: 28),
  ];

  @override
  Widget build(BuildContext context) {
    final chats = AppScope.of(context).chats, t = chats?[id];
    if (chats == null || t == null) return const CupertinoPageScaffold(child: SizedBox());
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(middle: Text('Disappearing Messages')),
      child: SafeArea(
        child: ListView(children: [
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text('Applies to new messages, for everyone in this chat.', style: small(context)),
            children: [
              for (final d in _choices)
                CupertinoListTile(
                    title: Text(d == Duration.zero ? 'Off' : Threads.spell(d)),
                    trailing: d == t.timer
                        ? Icon(CupertinoIcons.checkmark_alt, semanticLabel: 'Chosen', color: shade(context, tint))
                        : null,
                    onTap: () => unawaited(chats.setTimer(t, d))),
            ],
          ),
        ]),
      ),
    );
  }
}
