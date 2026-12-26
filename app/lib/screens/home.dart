import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'chat.dart';
import 'pair.dart';
import 'settings.dart';

class HomeScreen extends StatelessWidget {
  const HomeScreen({super.key});

  void _add(BuildContext context) {
    if (AppScope.read(context).contacts.length < 2) {
      push(context, const PairScreen());
      return;
    }
    Widget action(BuildContext sheet, String label, Widget screen) => CupertinoActionSheetAction(
        onPressed: () {
          Navigator.pop(sheet);
          push(context, screen);
        },
        child: Text(label));
    showCupertinoModalPopup<void>(
      context: context,
      builder: (sheet) => CupertinoActionSheet(
        actions: [
          action(sheet, 'Add Someone Nearby', const PairScreen()),
          action(sheet, 'New Group', const GroupScreen()),
        ],
        cancelButton:
            CupertinoActionSheetAction(onPressed: () => Navigator.pop(sheet), child: const Text('Cancel')),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return CupertinoPageScaffold(
      child: Column(children: [
        Expanded(
          child: CustomScrollView(slivers: [
            CupertinoSliverNavigationBar(
              largeTitle: const Text('instantchat'),
              leading: Align(
                  widthFactor: 1,
                  child: IconAction(
                      CupertinoIcons.gear, 'Settings', () => push(context, const SettingsScreen()))),
              trailing: IconAction(CupertinoIcons.add, 'Add', () => _add(context)),
            ),
            SliverList.list(children: [
              for (final t in app.chats?.list ?? const <Thread>[]) ChatRow(t, key: ValueKey(t.id)),
            ]),
            if (app.chats?.list.isEmpty ?? false)
              SliverFillRemaining(
                hasScrollBody: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(40, 0, 40, 60),
                  child: Column(mainAxisAlignment: MainAxisAlignment.center, children: [
                    Icon(CupertinoIcons.person_2, size: 56, color: shade(context, CupertinoColors.tertiaryLabel)),
                    const SizedBox(height: 14),
                    Text('Nobody Here Yet', style: title(context)),
                    const SizedBox(height: 6),
                    Text('To add someone, stand next to them.',
                        textAlign: TextAlign.center, style: body(context, CupertinoColors.secondaryLabel)),
                    const SizedBox(height: 10),
                    CupertinoButton(onPressed: () => _add(context), child: const Text('Add Someone')),
                  ]),
                ),
              ),
          ]),
        ),
        DecoratedBox(
          decoration: BoxDecoration(
              border: Border(top: BorderSide(width: 0, color: shade(context, CupertinoColors.separator)))),
          child: SafeArea(
            top: false,
            child: SizedBox(
              height: 44,
              child: Center(
                child: Text(
                    app.status,
                    style: small(context)),
              ),
            ),
          ),
        ),
      ]),
    );
  }
}

/// One chat in the list: who, what was last said, and when.
class ChatRow extends StatelessWidget {
  const ChatRow(this.thread, {super.key});
  final Thread thread;

  String _when(DateTime t) {
    final now = DateTime.now(), l = t.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    if (now.difference(l).inHours < 24 && now.day == l.day) return '${two(l.hour)}:${two(l.minute)}';
    return '${l.day}/${l.month}';
  }

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), t = thread, m = t.last, unread = t.unread;
    final name = t.isGroup ? null : app.givenName(t.contact);
    return CupertinoButton(
      padding: EdgeInsets.zero,
      onPressed: () => push(context, ThreadScreen(t.id)),
      child: Semantics(
        label: '${t.isGroup ? 'Group' : app.nameOf(t.contact)}${unread > 0 ? ', $unread new' : ''}',
        child: Padding(
          padding: const EdgeInsets.fromLTRB(16, 9, 16, 9),
          child: Row(spacing: 14, children: [
            ExcludeSemantics(
              child: SizedBox(
                width: 58,
                child: t.isGroup
                    ? Center(child: AvatarRow([for (final p in t.here.take(2)) memberAvatar(app, t, p, 34)], size: 34))
                    : Avatar(app.avatarOf(t.contact), size: 56),
              ),
            ),
            Expanded(
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, spacing: 2, children: [
                if (name != null)
                  Text(name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: body(context).copyWith(fontWeight: FontWeight.w600)),
                Text(m == null ? 'Say hello' : previewOf(m, group: t.isGroup),
                    maxLines: name == null ? 2 : 1,
                    overflow: TextOverflow.ellipsis,
                    style: body(context, unread > 0 ? CupertinoColors.label : CupertinoColors.secondaryLabel)
                        .copyWith(fontSize: 16, fontWeight: unread > 0 ? FontWeight.w600 : null)),
              ]),
            ),
            Column(crossAxisAlignment: CrossAxisAlignment.end, spacing: 5, children: [
              if (m != null) Text(_when(m.at), style: small(context)),
              if (unread > 0)
                Container(
                  constraints: const BoxConstraints(minWidth: 21),
                  padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 1),
                  decoration: BoxDecoration(color: shade(context, tint), borderRadius: BorderRadius.circular(11)),
                  child: Text('$unread',
                      textAlign: TextAlign.center,
                      style: small(context, CupertinoColors.white).copyWith(fontWeight: FontWeight.w600)),
                ),
            ]),
          ]),
        ),
      ),
    );
  }
}

/// Everyone as large avatars, with a name under those who were given one.
class PeopleGrid extends StatelessWidget {
  const PeopleGrid({super.key, required this.ids, required this.onTap, this.selected});
  final List<String> ids;
  final void Function(String id) onTap;

  /// Null if a tap opens someone, otherwise the ones that are ticked.
  final Set<String>? selected;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), named = ids.any((id) => app.givenName(id) != null);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
      sliver: SliverGrid(
        gridDelegate: SliverGridDelegateWithMaxCrossAxisExtent(
          maxCrossAxisExtent: 130,
          mainAxisSpacing: 20,
          crossAxisSpacing: 12,
          mainAxisExtent: named ? 92 + 4 + MediaQuery.textScalerOf(context).scale(22) : null,
        ),
        delegate: SliverChildListDelegate([
          for (final id in ids)
            Semantics(
              label: app.nameOf(id),
              button: true,
              selected: selected?.contains(id),
              child: CupertinoButton(
                key: ValueKey(id),
                padding: EdgeInsets.zero,
                onPressed: () => onTap(id),
                child: Column(mainAxisAlignment: MainAxisAlignment.center, spacing: 4, children: [
                 Stack(clipBehavior: Clip.none, children: [
                  ExcludeSemantics(child: Avatar(app.avatarOf(id), size: 92)),
                  if (selected?.contains(id) ?? false)
                    Positioned(
                      right: -2,
                      bottom: -2,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                            shape: BoxShape.circle, color: shade(context, CupertinoColors.systemBackground)),
                        child: Icon(CupertinoIcons.checkmark_circle_fill,
                            size: 30, color: shade(context, tint)),
                      ),
                    ),
                 ]),
                  if (named)
                    ExcludeSemantics(
                        child: Text(app.givenName(id) ?? '',
                            maxLines: 1, overflow: TextOverflow.ellipsis, style: small(context, CupertinoColors.label))),
                ]),
              ),
            ),
        ]),
      ),
    );
  }
}

/// Picks who to invite to a group.
class GroupScreen extends StatefulWidget {
  const GroupScreen({super.key});
  @override
  State<GroupScreen> createState() => _GroupScreenState();
}

class _GroupScreenState extends State<GroupScreen> {
  final _picked = <String>{};

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    final full = _picked.length >= maxGuests;
    return CupertinoPageScaffold(
      navigationBar: CupertinoNavigationBar(
        middle: const Text('New Group'),
        trailing: CupertinoButton(
            padding: EdgeInsets.zero,
            onPressed: _picked.length > 1
                ? () async {
                    final nav = Navigator.of(context), t = await app.newGroup(_picked.toList());
                    if (t != null && nav.mounted) {
                      unawaited(nav.pushReplacement(CupertinoPageRoute<void>(builder: (_) => ThreadScreen(t.id))));
                    }
                  }
                : null,
            child: const Text('Create', style: TextStyle(fontWeight: FontWeight.w600))),
      ),
      child: SafeArea(
        child: CustomScrollView(slivers: [
          PeopleGrid(
            ids: [for (final c in app.contacts) c.id],
            selected: _picked,
            onTap: (id) => setState(() {
              if (!_picked.remove(id) && !full) _picked.add(id);
            }),
          ),
          SliverToBoxAdapter(child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 14, 16, 0),
            child: Text(
                full
                    ? 'That is the most a group can hold.'
                    : 'Choose at least two people. They do not need to know each other, '
                        'but the others will see that you do.',
                style: small(context)),
          )),
        ]),
      ),
    );
  }
}
