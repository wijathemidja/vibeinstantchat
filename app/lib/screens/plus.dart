import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/foundation.dart';
import 'package:vibeinstantchat_core/vibeinstantchat_core.dart';

import '../app_state.dart';
import '../store.dart';
import '../theme.dart';
import 'rules.dart';

/// Buying and restoring. Prices come from Apple or Google.
class PlusScreen extends StatefulWidget {
  const PlusScreen({super.key});
  @override
  State<PlusScreen> createState() => _PlusScreenState();
}

class _PlusScreenState extends State<PlusScreen> {
  bool _busy = false;
  String? _note;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final p = AppScope.read(context).purchases;
      // First what is owned, so that nobody is offered it again.
      unawaited(p.refresh().then((_) => p.loadPrices()));
    });
  }

  Future<void> _run(Future<String?> Function() work) async {
    setState(() {
      _busy = true;
      _note = null;
    });
    final note = await work();
    if (mounted) {
      setState(() {
        _busy = false;
        _note = note;
      });
    }
  }

  Widget _item(Purchases p, String id, String name, String detail, bool owned) {
    final price = p.prices[id];
    return CupertinoListSection.insetGrouped(
      hasLeading: false,
      footer: Text(detail, style: small(context)),
      children: [
        CupertinoListTile(
          title: Text(name),
          trailing: owned
              ? Icon(CupertinoIcons.checkmark_alt, semanticLabel: 'Bought', color: shade(context, tint))
              : CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: _busy || price == null ? null : () => _run(() => p.buy(id)),
                  child: Text(price ?? 'Not available', style: const TextStyle(fontWeight: FontWeight.w600))),
        ),
      ],
    );
  }

  /// One row for each amount: what it makes a day, and what is left to pay.
  Widget _tiers(Purchases p, String name, String detail) => CupertinoListSection.insetGrouped(
        hasLeading: false,
        header: Text(name),
        footer: Text(detail, style: small(context)),
        children: [
          for (var n = 1; n <= Purchases.mostPlus; n++) _tier(p, n),
        ],
      );

  Widget _tier(Purchases p, int n) {
    final id = n > p.level ? p.wayTo(n) : null, price = p.prices[id], full = p.fullPrice(n);
    final reduced = p.plus && price != null && full != null && full != price;
    return CupertinoListTile(
      title: Text('${Quota.base + Quota.perUpgrade * n} messages a day'),
      subtitle: Text('${Quota.perUpgrade * (n - (n > p.level ? p.level : 0))} more${p.plus && n > p.level ? ' than now' : ''}'),
      trailing: n <= p.level
          ? Icon(CupertinoIcons.checkmark_alt, semanticLabel: 'Bought', color: shade(context, tint))
          : Row(mainAxisSize: MainAxisSize.min, spacing: 8, children: [
              if (reduced)
                Semantics(
                    label: 'instead of $full',
                    excludeSemantics: true,
                    child: Text(full, style: small(context).copyWith(decoration: TextDecoration.lineThrough))),
              CupertinoButton(
                  padding: EdgeInsets.zero,
                  onPressed: _busy || price == null ? null : () => _run(() => p.buy(id!)),
                  child: Text(price ?? 'Not available', style: const TextStyle(fontWeight: FontWeight.w600))),
            ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final p = AppScope.of(context).purchases;
    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(middle: Text('instantchat Plus')),
      child: SafeArea(
        child: ListView(children: [
          _tiers(p, 'instantchat Plus',
              'With any of these, up to ${WaitLimits.plus.messages} messages can wait for people who are away, instead of ${WaitLimits.free.messages}, and for a week instead of a day. '
                  'Pay once, keep it forever.${p.plus && p.level < Purchases.mostPlus ? ' You only pay the difference to what you have.' : ''}'),
          _item(p, Purchases.looksId, 'Icon & Colour Pack',
              'Five more app icons and six more colours. Pay once, keep them forever.', p.looks),
          CupertinoListSection.insetGrouped(
            hasLeading: false,
            footer: Text(
                _note ??
                    '${defaultTargetPlatform == TargetPlatform.iOS ? 'Everything here also unlocks in minute and minutex on this iPhone. ' : ''}'
                        'Paid once through your app store, which also handles refunds. Not a subscription. '
                        'instantchat has no accounts and never learns who bought what.',
                style: small(context)),
            children: [
              CupertinoListTile(
                  title: Text('Restore Purchases', style: TextStyle(color: shade(context, tint))),
                  trailing: _busy ? const CupertinoActivityIndicator() : null,
                  onTap: _busy ? null : () => _run(p.restore)),
            ],
          ),
          const LegalLinks(),
        ]),
      ),
    );
  }
}

class LookScreen extends StatelessWidget {
  const LookScreen({super.key});

  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    if (app.gate != Gate.open) return const SizedBox();
    final all = app.purchases.looks;
    final icon = app.icon?.replaceFirst('Icon', '') ?? iconLooks.first.name;
    final colour = all ? app.data.look ?? colours.keys.first : colours.keys.first;

    Widget pick(String name, Widget art, bool chosen, bool open, VoidCallback onTap) => CupertinoButton(
          padding: EdgeInsets.zero,
          onPressed: open ? onTap : () => push(context, const PlusScreen()),
          child: Semantics(
            selected: chosen,
            child: Column(mainAxisSize: MainAxisSize.min, spacing: 6, children: [
              Container(
                padding: const EdgeInsets.all(3),
                decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(19),
                    border: Border.all(
                        width: 2, color: chosen ? shade(context, tint) : const Color(0x00000000))),
                child: Opacity(opacity: open ? 1 : .55, child: art),
              ),
              Row(mainAxisSize: MainAxisSize.min, spacing: 3, children: [
                if (!open)
                  Icon(CupertinoIcons.lock_fill, size: 10, color: shade(context, CupertinoColors.secondaryLabel)),
                Flexible(
                    child: Text(name,
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: small(context, chosen ? CupertinoColors.label : CupertinoColors.secondaryLabel))),
              ]),
            ]),
          ),
        );

    Widget grid(List<Widget> children) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 16, horizontal: 6),
        child: GridView.count(
            crossAxisCount: 4,
            shrinkWrap: true,
            physics: const NeverScrollableScrollPhysics(),
            childAspectRatio: .8,
            children: children));

    return CupertinoPageScaffold(
      backgroundColor: CupertinoColors.systemGroupedBackground,
      navigationBar: const CupertinoNavigationBar(middle: Text('Icon and Colour')),
      child: SafeArea(
        child: ListView(children: [
          CupertinoListSection.insetGrouped(hasLeading: false, header: const Text('App Icon'), children: [
            grid([
              for (final l in iconLooks)
                pick(
                    l.name,
                    Container(
                        width: 56,
                        height: 56,
                        alignment: Alignment.center,
                        decoration: BoxDecoration(
                            color: l.back,
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(width: .5, color: shade(context, CupertinoColors.separator))),
                        child: CustomPaint(
                            size: const Size.square(38), painter: LogoPainter(l.stem, l.dot, glow: l.glow))),
                    icon == l.name,
                    all || l.free,
                    () => unawaited(app.setIcon(l.name))),
            ]),
          ]),
          CupertinoListSection.insetGrouped(hasLeading: false, header: const Text('Colour'), children: [
            grid([
              for (final e in colours.entries)
                pick(
                    e.key,
                    Container(
                        width: 56,
                        height: 56,
                        decoration: BoxDecoration(
                            color: shade(context, e.value), borderRadius: BorderRadius.circular(14))),
                    colour == e.key,
                    all || e.key == colours.keys.first,
                    () => unawaited(app.setLook(e.key))),
            ]),
          ]),
        ]),
      ),
    );
  }
}
