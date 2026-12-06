import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/e2e.dart' show PanelFingerprintMismatch;
import 'package:hyperox/conn/panel/panel_connection.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/conn/ssh/ssh_keys.dart';
import 'package:hyperox/data/panel_machines_repo.dart';
import 'package:hyperox/router.dart';
import 'package:hyperox/screens/scan_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/ssh.dart' show secretStoreProvider;
import 'package:hyperox/theme/theme_controller.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:hyperox/widgets/code_rain.dart';
import 'package:hyperox/widgets/hx.dart' show HxBanner;
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// MOB-PAIR-FIXES edges (AC1, AC2): a pairing link on a warm start opens the
// confirm sheet once per link, and nothing ever pairs without the Pair tap.
// Same test-local router as pair_link_confirm_test.dart.

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _link = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';
const _other = 'https://other.tail1234.ts.net:8377/#pair=C2&fp=$_fp';
const _ask = 'Pair with this computer?';
const _pairTap = 'Pair this phone';

/// A cold start: the path-only form Flutter hands the router at launch.
final _cold = '/?link=${Uri.encodeComponent(_link)}';

String _wrap(String link) => 'hyperox://pair?link=${Uri.encodeComponent(link)}';

typedef _Pairer = Future<PanelPairing> Function(PanelLink link);

Future<PanelPairing> _ok(PanelLink _) async => const PanelPairing(
  secrets: PanelSecrets(token: 'tok', deviceKey: 'a2V5'),
  device: 'HyperOx phone',
);

class _Run {
  _Run(this.container, this.router);
  final ProviderContainer container;
  final GoRouter router;
  final pairs = <PanelLink>[];
  _Pairer pairWith = _ok;

  /// What Flutter does for onNewIntent: a route update from the platform.
  Future<void> push(WidgetTester tester, String location) async {
    await router.routeInformationProvider.didPushRouteInformation(
      RouteInformation(uri: Uri.parse(location)),
    );
    await tester.pumpAndSettle();
  }

  String get path => router.routerDelegate.currentConfiguration.uri.path;
}

Future<_Run> _pump(WidgetTester tester, {required String initial}) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final c = ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      secretStoreProvider.overrideWithValue(_Store()),
      connectionsProvider.overrideWithValue(const <MachineConnection>[]),
      codeRainAnimateProvider.overrideWithValue(false),
    ],
  );
  addTearDown(c.dispose);
  late final _Run run;
  final router = GoRouter(
    initialLocation: initial,
    redirect: (_, state) =>
        deepLinkTarget(state.uri) ??
        redirectFor(location: state.uri.path, signedIn: false, sshMachines: 0, accountMode: false),
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('ROOT')),
      GoRoute(path: '/machines', builder: (_, _) => const Text('MACHINES')),
      GoRoute(
        path: '/machines/scan',
        builder: (_, state) {
          final link = state.uri.queryParameters['link'];
          return ScanScreen(
            key: ValueKey(link),
            camera: (context, onCode, onDenied) => const SizedBox.expand(),
            initialLink: link,
            pair: (l, {required label}) {
              run.pairs.add(l);
              return run.pairWith(l);
            },
          );
        },
      ),
    ],
  );
  run = _Run(c, router);
  addTearDown(router.dispose);
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(theme: themeData(themeById(kDefaultLightTheme)), routerConfig: router),
    ),
  );
  await tester.pumpAndSettle();
  return run;
}

class _Store implements SecretStore {
  final map = <String, String>{};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async => map[key] = value;
  @override
  Future<void> delete(String key) async => map.remove(key);
}

/// Sends the app to the background and back, in the order the platform does.
Future<void> _pauseResume(WidgetTester tester) async {
  for (final s in const [
    AppLifecycleState.inactive,
    AppLifecycleState.hidden,
    AppLifecycleState.paused,
    AppLifecycleState.hidden,
    AppLifecycleState.inactive,
    AppLifecycleState.resumed,
  ]) {
    tester.binding.handleAppLifecycleStateChanged(s);
    await tester.pump();
  }
  await tester.pumpAndSettle();
}

void main() {
  group('warm start (AC1)', () {
    testWidgets('edge: the path-only forms Flutter may deliver also open the sheet', (tester) async {
      for (final loc in [
        '/?link=${Uri.encodeComponent(_link)}',
        '/pair?link=${Uri.encodeComponent(_link)}',
      ]) {
        final run = await _pump(tester, initial: '/machines');
        await run.push(tester, loc);
        expect(run.path, '/machines/scan', reason: loc);
        expect(find.text(_ask), findsOneWidget, reason: loc);
        expect(run.pairs, isEmpty, reason: loc);
      }
    });

    testWidgets('edge: the same link arriving twice while the sheet is open shows one sheet', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      expect(find.text(_ask), findsOneWidget);
      await run.push(tester, _wrap(_link));
      expect(find.text(_ask), findsOneWidget);
      expect(find.text(_pairTap), findsOneWidget);
      expect(run.pairs, isEmpty);
    });

    testWidgets('edge: the same link on a cold start and again warm shows one sheet', (tester) async {
      final run = await _pump(tester, initial: _cold);
      expect(find.text(_ask), findsOneWidget);
      await run.push(tester, _wrap(_link));
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
    });

    testWidgets('edge: a second link while the first sheet is open asks once, for the new computer', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      await run.push(tester, _wrap(_other));
      expect(find.text('other.tail1234.ts.net'), findsOneWidget);
      // One question on screen, for the new computer: no stale sheet for the
      // first link stays underneath.
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('pc.tail1234.ts.net'), findsNothing);
      expect(run.pairs, isEmpty);
    });

    testWidgets('edge: three links in a row while sheets are open never throw', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      await run.push(tester, _wrap(_other));
      await run.push(tester, _wrap(_other));
      await run.push(tester, _wrap(_link));
      expect(tester.takeException(), isNull);
      expect(find.text(_ask), findsWidgets);
      expect(run.pairs, isEmpty);
    });
  });

  group('never pairs without the Pair tap (AC2)', () {
    testWidgets('edge: a second link while the sheet is open does not pair the first, and Pair pairs only the new one', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      await run.push(tester, _wrap(_other));
      expect(run.pairs, isEmpty);
      // The topmost sheet is the new link's.
      await tester.tap(find.text(_pairTap).last);
      await tester.pumpAndSettle();
      expect(run.pairs.map((l) => l.baseUrl), ['https://other.tail1234.ts.net:8377']);
      expect(run.container.read(panelMachinesProvider).map((m) => m.baseUrl), ['https://other.tail1234.ts.net:8377']);
    });

    testWidgets('edge: after the second link is cancelled, nothing left on screen can pair the first', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      await run.push(tester, _wrap(_other));
      await tester.tap(find.text('Cancel').last);
      await tester.pumpAndSettle();
      // If a sheet for the first link is still showing, tapping its Pair
      // must not pair either.
      for (var i = 0; i < 3 && find.text(_pairTap).evaluate().isNotEmpty; i++) {
        await tester.tap(find.text(_pairTap).first);
        await tester.pumpAndSettle();
      }
      expect(run.pairs, isEmpty);
      expect(run.container.read(panelMachinesProvider), isEmpty);
    });

    testWidgets('edge: pausing and resuming the app with the sheet open does not pair', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      expect(find.text(_ask), findsOneWidget);
      await _pauseResume(tester);
      await tester.pump(const Duration(seconds: 10));
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
      expect(run.container.read(panelMachinesProvider), isEmpty);
    });

    testWidgets('edge: pause and resume after Cancel neither re-asks nor pairs', (tester) async {
      final run = await _pump(tester, initial: _cold);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      await _pauseResume(tester);
      expect(find.text(_ask), findsNothing);
      expect(run.pairs, isEmpty);
      expect(run.container.read(panelMachinesProvider), isEmpty);
    });

    testWidgets('edge: Back and a tap outside on a warm-start sheet never pair', (tester) async {
      for (final dismiss in <Future<void> Function()>[
        () => tester.binding.handlePopRoute(),
        () => tester.tapAt(const Offset(180, 20)),
      ]) {
        final run = await _pump(tester, initial: '/machines');
        await run.push(tester, _wrap(_link));
        expect(find.text(_ask), findsOneWidget);
        await dismiss();
        await tester.pumpAndSettle();
        expect(find.text(_ask), findsNothing);
        expect(run.pairs, isEmpty);
        expect(run.container.read(panelMachinesProvider), isEmpty);
      }
    });

    testWidgets('edge: a double tap on Pair pairs once', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap(_link));
      await tester.tap(find.text(_pairTap));
      await tester.pump();
      if (find.text(_pairTap).evaluate().isNotEmpty) {
        await tester.tap(find.text(_pairTap), warnIfMissed: false);
      }
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(run.pairs, hasLength(1));
      expect(run.container.read(panelMachinesProvider), hasLength(1));
    });

    testWidgets('edge: a new link while the first is pairing does not pair the new one', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      final hold = Completer<PanelPairing>();
      run.pairWith = (_) => hold.future;
      await run.push(tester, _wrap(_link));
      await tester.tap(find.text(_pairTap));
      await tester.pump();
      expect(run.pairs, hasLength(1));
      await run.router.routeInformationProvider.didPushRouteInformation(
        RouteInformation(uri: Uri.parse(_wrap(_other))),
      );
      await tester.pump();
      await tester.pump(const Duration(seconds: 1));
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('other.tail1234.ts.net'), findsOneWidget);
      hold.complete(await _ok(run.pairs.single));
      await tester.pumpAndSettle();
      // The first link was agreed to; the second was not tapped.
      expect(run.pairs.map((l) => l.baseUrl), ['https://pc.tail1234.ts.net:8377']);
      expect(
        run.container.read(panelMachinesProvider).map((m) => m.baseUrl),
        isNot(contains('https://other.tail1234.ts.net:8377')),
      );
    });
  });

  group('bad links on a warm start', () {
    testWidgets('edge: a non-pair or malformed hyperox link neither crashes nor asks nor navigates', (tester) async {
      final enc = Uri.encodeComponent(_link);
      for (final loc in [
        'hyperox://pair',
        'hyperox://pair?link=',
        'hyperox://pair?other=$enc',
        'hyperox://evil?link=$enc',
        'hyperox://pair?link=%FF',
        'hyperox://pair?link=%C3%28',
      ]) {
        final run = await _pump(tester, initial: '/machines');
        await run.push(tester, loc);
        expect(tester.takeException(), isNull, reason: loc);
        expect(find.text(_ask), findsNothing, reason: loc);
        expect(run.path, '/machines', reason: loc);
        expect(find.text('MACHINES'), findsOneWidget, reason: loc);
        expect(run.pairs, isEmpty, reason: loc);
      }
    });

    testWidgets('edge: a pair link whose inner link is not a pairing link shows the error, no sheet', (tester) async {
      for (final inner in [
        'not a link',
        'https://pc.tail1234.ts.net:8377/',
        'hyperox://pair?link=${Uri.encodeComponent(_link)}',
      ]) {
        final run = await _pump(tester, initial: '/machines');
        await run.push(tester, _wrap(inner));
        expect(tester.takeException(), isNull, reason: inner);
        expect(find.text(_ask), findsNothing, reason: inner);
        expect(find.byType(HxBanner), findsOneWidget, reason: inner);
        expect(run.pairs, isEmpty, reason: inner);
      }
    });

    // Any https host is a pairing link by design (a Cloudflare tunnel or the person's own domain,
    // panel_link.dart): the sheet warns it is not a tailnet address, and only the tap pairs.
    testWidgets('edge: a public https pairing link asks with the not-tailnet warning and pairs only on the tap', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      await run.push(tester, _wrap('https://example.com/#pair=CODE&fp=$_fp'));
      expect(tester.takeException(), isNull);
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('Pairs with the computer whose key is in this QR'), findsOneWidget);
      expect(run.pairs, isEmpty);
      await tester.tap(find.text(_pairTap));
      await tester.pumpAndSettle();
      expect(run.pairs, hasLength(1));
    });

    testWidgets('edge: a link with no computer key (fp) shows the existing error and never pairs', (tester) async {
      for (final inner in [
        'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=',
        'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=%20',
        'https://pc.tail1234.ts.net:8377/#pair=CODE',
      ]) {
        final run = await _pump(tester, initial: '/machines');
        await run.push(tester, _wrap(inner));
        expect(find.text(_ask), findsNothing, reason: inner);
        expect(find.text('This QR has no computer key'), findsOneWidget, reason: inner);
        expect(run.pairs, isEmpty, reason: inner);
        expect(run.container.read(panelMachinesProvider), isEmpty, reason: inner);
      }
    });

    testWidgets('edge: a link whose fp the computer does not match shows the mismatch error and saves nothing', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      run.pairWith = (_) async => throw const PanelFingerprintMismatch();
      await run.push(tester, _wrap('https://pc.tail1234.ts.net:8377/#pair=CODE&fp=WRONGWRONGWRONG'));
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
      await tester.tap(find.text(_pairTap));
      await tester.pumpAndSettle();
      expect(run.pairs, hasLength(1));
      expect(find.text('The computer key does not match'), findsOneWidget);
      expect(run.container.read(panelMachinesProvider), isEmpty);
      expect(run.path, '/machines/scan');
    });
  });
}
