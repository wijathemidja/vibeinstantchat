import 'dart:async';

import 'package:cupertino_ui/cupertino_ui.dart';
import 'package:flutter/services.dart';

import 'app_state.dart';
import 'screens/home.dart';
import 'screens/lock.dart';
import 'screens/tutorial.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations([DeviceOrientation.portraitUp]);
  final state = AppState();
  runApp(InstantchatApp(state));
  await state.load();
}

class InstantchatApp extends StatefulWidget {
  const InstantchatApp(this.state, {super.key});
  final AppState state;
  @override
  State<InstantchatApp> createState() => _InstantchatAppState();
}

class _InstantchatAppState extends State<InstantchatApp> with WidgetsBindingObserver {
  final _nav = GlobalKey<NavigatorState>();
  bool _covered = false;
  late Gate _place = widget.state.gate;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    widget.state.addListener(_onState);
  }

  /// Locking must not leave another page sitting on top.
  void _onState() {
    final now = widget.state.gate;
    if (now != _place) {
      _place = now;
      _nav.currentState?.popUntil((r) => r.isFirst);
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState s) {
    setState(() => _covered = s != AppLifecycleState.resumed);
    // Leaving the app locks it: close the chats, drop the keys.
    if (s == AppLifecycleState.resumed) {
      unawaited(widget.state.checkPhone());
      unawaited(widget.state.purchases.refresh()); // Something may have been bought in another of our apps.
    }
    if (s == AppLifecycleState.paused || s == AppLifecycleState.detached) widget.state.lock();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    widget.state.removeListener(_onState);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => AppScope(
        state: widget.state,
        child: CupertinoApp(
          title: 'instantchat',
          debugShowCheckedModeBanner: false,
          theme: vibeinstantchatTheme,
          navigatorKey: _nav,
          home: const _Root(),
          builder: (context, child) {
            final captured = AppScope.of(context).captured;
            return Stack(fit: StackFit.expand, children: [
              child!,
              if (_covered || captured)
                ColoredBox(
                    color: shade(context, CupertinoColors.systemBackground),
                    child: Center(
                        child: captured
                            ? Text('Stop recording your screen to continue.',
                                textAlign: TextAlign.center, style: body(context).copyWith(decoration: TextDecoration.none))
                            : const Logo())),
            ]);
          },
        ),
      );
}

class _Root extends StatelessWidget {
  const _Root();
  @override
  Widget build(BuildContext context) {
    final app = AppScope.of(context);
    return switch (app.gate) {
      Gate.loading => const CupertinoPageScaffold(child: Center(child: Logo())),
      Gate.unsafe => const UnsafeScreen(),
      Gate.setup || Gate.locked => const LockScreen(),
      Gate.open => app.data.newcomer ? const TutorialScreen(first: true) : const HomeScreen(),
    };
  }
}
