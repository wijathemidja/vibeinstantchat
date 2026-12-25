import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../theme.dart';
import 'nudity.dart';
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
              largeTitle: const Text('vibeinstantchat'),
              leading: Align(
                  widthFactor: 1,
                  child: IconAction(
                      CupertinoIcons.gear, 'Settings', () => push(context, const SettingsScreen()))),
              trailing: IconAction(CupertinoIcons.add, 'Add', () => _add(context)),
            ),
            PeopleGrid(
              ids: [for (final c in app.contacts) c.id],
              onTap: (id) => push(context, ContactScreen(app.contacts.firstWhere((c) => c.id == id))),
            ),
            if (app.contacts.isEmpty)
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

/// Everyone as large avatars, without names.
class PeopleGrid extends StatelessWidget {
  const PeopleGrid({super.key, required this.ids, required this.onTap, this.selected});
  final List<String> ids;
  final void Function(String id) onTap;

  /// Null if a tap opens someone, otherwise the ones that are ticked.
  final Set<String>? selected;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return SliverPadding(
      padding: const EdgeInsets.fromLTRB(16, 20, 16, 20),
      sliver: SliverGrid.extent(
        maxCrossAxisExtent: 130,
        mainAxisSpacing: 20,
        crossAxisSpacing: 12,
        children: [
          for (final id in ids)
            Semantics(
              // Only spoken, for people who cannot see the avatar.
              label: app.nameOf(id),
              button: true,
              selected: selected?.contains(id),
              child: CupertinoButton(
                key: ValueKey(id),
                padding: EdgeInsets.zero,
                onPressed: () => onTap(id),
                child: Stack(clipBehavior: Clip.none, children: [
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
              ),
            ),
        ],
      ),
    );
  }
}

class ContactScreen extends StatelessWidget {
  const ContactScreen(this.contact, {super.key});
  final Contact contact;

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context), c = contact;
    if (app.gate != Gate.open) return const SizedBox();
    final id = c.id, ready = app.online;
    TextStyle row(Color color) => TextStyle(color: shade(context, color));
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(),
      child: SafeArea(
        child: ListView(children: [
          const SizedBox(height: 12),
          Center(
              child: Semantics(
                  label: app.nameOf(id), excludeSemantics: true, child: Avatar(app.avatarOf(id), size: 120))),
          const SizedBox(height: 16),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: ready ? null : Text('You are offline.', style: small(context)),
            children: [
              CupertinoListTile(
                  title: Text('Start Conversation', style: row(ready ? tint : CupertinoColors.tertiaryLabel)),
                  onTap: ready ? () => app.call(id) : null),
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
            ],
          ),
          // Only for those who were asked, so that it suggests nothing.
          if (c.nudity case final allowed? when !app.isMinor)
            CupertinoListSection.insetGrouped(
              hasLeading: false,
              footer: Text(
                  '${allowed && (c.nudityFrom?.isAfter(DateTime.now()) ?? false) ? 'Starts 24 hours after you turned it on. ' : ''}'
                  'They are never told what you choose.',
                  style: small(context)),
              children: [
                CupertinoListTile(
                  title: const Text('Allow Nudity'),
                  trailing: CupertinoSwitch(
                      value: allowed,
                      onChanged: (on) => on ? offerNudity(context, c) : app.setNudity(c, false)),
                ),
              ],
            ),
          CupertinoListSection.insetGrouped(hasLeading: false, children: [
              CupertinoListTile(
                  title: Text('Remove', style: row(danger)),
                  onTap: () async {
                    if (await confirm(context, 'Remove This Person?',
                        'You will have to meet again to add them back.', 'Remove')) {
                      if (context.mounted) Navigator.pop(context);
                      await app.removeContact(c);
                    }
                  }),
            ]),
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
            onPressed: _picked.length > 1 && app.online ? () => app.callGroup(_picked.toList()) : null,
            child: const Text('Start', style: TextStyle(fontWeight: FontWeight.w600))),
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
                    : 'Choose at least two people. They do not need to know each other. '
                        'The group ends when you leave.',
                style: small(context)),
          )),
        ]),
      ),
    );
  }
}
