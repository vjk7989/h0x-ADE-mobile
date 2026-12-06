import 'package:flutter/semantics.dart' show SemanticsNode;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/auth/app_lock.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/data/ssh_gateway.dart';
import 'package:hyperox/data/ssh_machines_repo.dart';
import 'package:hyperox/screens/machines_screen.dart';
import 'package:hyperox/screens/sessions_screen.dart';
import 'package:hyperox/screens/unlock_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/inbox.dart';
import 'package:hyperox/theme/theme_controller.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:hyperox/widgets/code_rain.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_connection.dart';
import 'support/fake_gateway.dart';
import 'support/machines_fixture.dart';

/// SCAN-ICON edge cases: the scan-QR icon on Sessions and Machines and the
/// empty-state "Scan QR code" button: when the button shows, small phones at
/// text scale 2, what a screen reader gets, double taps, and the app lock.

const _icon = ValueKey('scan-qr-action');
const _emptyButton = ValueKey('scan-qr-empty');
const _label = 'Scan QR code';

/// The biometric prompt always fails: a locked app stays locked.
class _Deny implements BiometricGate {
  @override
  Future<bool> available() async => true;

  @override
  Future<bool> authenticate(String reason) async => false;
}

/// [at] ('/sessions' or '/machines') in a router that has a stub scan screen
/// at /machines/scan. [conns] feed Sessions, [machines] are stored (Machines).
Future<GoRouter> _pump(
  WidgetTester t,
  String at, {
  List<MachineConnection> conns = const [],
  List<SshMachine> machines = const [],
  Size size = const Size(411, 919),
  double scale = 1.0,
  bool locked = false,
}) async {
  SharedPreferences.setMockInitialValues({
    ...storedMachines(machines),
    if (locked) 'lock.enabled': true,
  });
  final prefs = await SharedPreferences.getInstance();
  final router = GoRouter(
    initialLocation: at,
    routes: [
      GoRoute(path: '/sessions', builder: (_, _) => const SessionsScreen()),
      // The app puts this screen in the navigation's Scaffold.
      GoRoute(path: '/machines', builder: (_, _) => const Scaffold(body: MachinesScreen())),
      GoRoute(
        path: '/machines/scan',
        builder: (_, _) => const Scaffold(body: Center(child: Text('SCAN'))),
      ),
    ],
  );
  t.view.physicalSize = size;
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        codeRainAnimateProvider.overrideWithValue(false),
        connectionsProvider.overrideWithValue(<MachineConnection>[...conns]),
        inboxPollProvider.overrideWithValue(null),
        sshGatewayProvider.overrideWithValue(FakeGateway(fallback: FakeBehavior())),
        biometricGateProvider.overrideWithValue(_Deny()),
      ],
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: themeData(themeById('paper')),
        routerConfig: router,
        // Same wrapping as the app: the lock covers every route.
        builder: (context, app) => MediaQuery(
          data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
          child: AppLockScope(child: app!),
        ),
      ),
    ),
  );
  // The unlock screen may animate: frames by hand, then settle when open.
  for (var i = 0; i < 6; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
  if (!locked) await t.pumpAndSettle();
  return router;
}

/// The location on top of the stack. `currentConfiguration.uri` is not it: a
/// `push` leaves that at the screen underneath, only the last match moves.
String _path(GoRouter r) => r.routerDelegate.currentConfiguration.last.matchedLocation;

/// The icon glyph: its nearest semantics node is the button's.
Finder _glyph() => find.descendant(of: find.byKey(_icon), matching: find.byType(RichText)).first;

/// Any semantics node a screen reader would announce as "Scan QR code".
FinderBase<SemanticsNode> _spoken() =>
    find.semantics.byPredicate((n) => n.label == _label || n.tooltip == _label);

FakeConnection _offline(String id) =>
    FakeConnection(id: id, name: id, sessions: {})..setState(const Failed('timed out'));

FakeConnection _onlineNoSessions(String id) => FakeConnection(id: id, name: id, sessions: {});

void main() {
  group('empty-state button only with no machine paired', () {
    testWidgets('zero machines: the button shows, next to the icon', (t) async {
      await _pump(t, '/sessions');
      expect(find.byKey(_emptyButton), findsOneWidget);
      expect(find.byKey(_icon), findsOneWidget);
    });

    testWidgets('one offline machine: no button, the icon stays', (t) async {
      await _pump(t, '/sessions', conns: [_offline('m')]);
      expect(find.text('all machines offline'), findsOneWidget, reason: 'the empty state is shown');
      expect(find.byKey(_emptyButton), findsNothing);
      expect(find.byKey(_icon), findsOneWidget);
    });

    testWidgets('several machines, all offline: no button', (t) async {
      await _pump(t, '/sessions', conns: [_offline('m'), _offline('n')]);
      expect(find.byKey(_emptyButton), findsNothing);
      expect(find.byKey(_icon), findsOneWidget);
    });

    testWidgets('one online machine with no sessions: Start agent, no scan button', (t) async {
      await _pump(t, '/sessions', conns: [_onlineNoSessions('m')]);
      expect(find.text('Start agent'), findsOneWidget);
      expect(find.byKey(_emptyButton), findsNothing);
      expect(find.byKey(_icon), findsOneWidget);
    });

    testWidgets('mixed online and offline with no sessions: no button', (t) async {
      await _pump(t, '/sessions', conns: [_onlineNoSessions('m'), _offline('n')]);
      expect(find.byKey(_emptyButton), findsNothing);
    });

    testWidgets('machines with sessions (no empty state): no button, the icon stays', (t) async {
      await _pump(t, '/sessions', conns: [FakeConnection(id: 'm', name: 'm')]);
      expect(find.byKey(_emptyButton), findsNothing);
      expect(find.byKey(_icon), findsOneWidget);
    });

    testWidgets('the Machines screen never shows the Sessions empty button', (t) async {
      await _pump(t, '/machines');
      expect(find.byKey(_emptyButton), findsNothing);
      expect(find.byKey(_icon), findsOneWidget);
    });
  });

  group('the icon sits top right', () {
    for (final at in ['/sessions', '/machines']) {
      testWidgets('$at: right half, top of the screen', (t) async {
        await _pump(t, at, machines: const [devbox], conns: [FakeConnection(id: 'm', name: 'm')]);
        final c = t.getCenter(find.byKey(_icon));
        expect(c.dx, greaterThan(411 * 0.6));
        expect(c.dy, lessThan(919 * 0.15));
      });
    }
  });

  group('small phone at text scale 2', () {
    const small = Size(320, 640);
    for (final at in ['/sessions', '/machines']) {
      for (final paired in [false, true]) {
        testWidgets('$at (${paired ? 'one machine' : 'no machine'}): no overflow, icon reachable',
            (t) async {
          final router = await _pump(
            t,
            at,
            size: small,
            scale: 2.0,
            machines: paired ? const [devbox] : const [],
            conns: paired ? [FakeConnection(id: 'm', name: 'm')] : const [],
          );
          expect(t.takeException(), isNull);
          final icon = find.byKey(_icon).hitTestable();
          expect(icon, findsOneWidget);
          final r = t.getRect(find.byKey(_icon));
          expect(r.left, greaterThanOrEqualTo(0));
          expect(r.right, lessThanOrEqualTo(small.width));
          expect(r.top, greaterThanOrEqualTo(0));
          expect(r.width, greaterThanOrEqualTo(48), reason: 'tap target at least 48 dp');
          expect(r.height, greaterThanOrEqualTo(48), reason: 'tap target at least 48 dp');
          await t.tap(icon);
          await t.pumpAndSettle();
          expect(t.takeException(), isNull);
          expect(_path(router), '/machines/scan');
          expect(find.text('SCAN'), findsOneWidget);
        });
      }
    }

    testWidgets('/sessions empty button at scale 2 on 320 wide: no overflow, tappable', (t) async {
      final router = await _pump(t, '/sessions', size: small, scale: 2.0);
      expect(t.takeException(), isNull);
      await t.ensureVisible(find.byKey(_emptyButton));
      await t.pumpAndSettle();
      await t.tap(find.byKey(_emptyButton));
      await t.pumpAndSettle();
      expect(_path(router), '/machines/scan');
      expect(find.text('SCAN'), findsOneWidget);
    });
  });

  group('semantics', () {
    for (final at in ['/sessions', '/machines']) {
      testWidgets('$at: the icon is a button announced exactly "$_label"', (t) async {
        final h = t.ensureSemantics();
        // A paired machine with sessions, so the empty-state button is absent.
        await _pump(t, at, machines: const [devbox], conns: [FakeConnection(id: 'm', name: 'm')]);
        final node = t.getSemantics(_glyph());
        expect(node, containsSemantics(isButton: true, hasTapAction: true));
        final names = {node.label, node.tooltip}..remove('');
        expect(names, {_label}, reason: 'label "${node.label}", tooltip "${node.tooltip}"');
        expect(_spoken(), findsOneWidget, reason: 'one node only, no duplicate announcement');
        h.dispose();
      });
    }
  });

  group('navigation', () {
    testWidgets('Machines: tapping the icon reaches /machines/scan', (t) async {
      final router = await _pump(t, '/machines', machines: const [devbox]);
      await t.tap(find.byKey(_icon));
      await t.pumpAndSettle();
      expect(_path(router), '/machines/scan');
      expect(find.text('SCAN'), findsOneWidget);
    });

    testWidgets('Machines with no machine: the icon reaches /machines/scan', (t) async {
      final router = await _pump(t, '/machines');
      await t.tap(find.byKey(_icon));
      await t.pumpAndSettle();
      expect(_path(router), '/machines/scan');
      expect(find.text('SCAN'), findsOneWidget);
    });

    testWidgets('scan is pushed: back returns to the screen it came from', (t) async {
      final router = await _pump(t, '/machines', machines: const [devbox]);
      await t.tap(find.byKey(_icon));
      await t.pumpAndSettle();
      router.pop();
      await t.pumpAndSettle();
      expect(_path(router), '/machines');
      expect(find.byKey(_icon), findsOneWidget);
    });

    for (final at in ['/sessions', '/machines']) {
      testWidgets('$at: two quick taps on the icon push the scan screen once', (t) async {
        final router = await _pump(t, at, machines: const [devbox], conns: [FakeConnection(id: 'm', name: 'm')]);
        await t.tap(find.byKey(_icon));
        await t.tap(find.byKey(_icon), warnIfMissed: false);
        await t.pumpAndSettle();
        expect(find.text('SCAN', skipOffstage: false), findsOneWidget,
            reason: 'a second scan page under the first means a double push');
        router.pop();
        await t.pumpAndSettle();
        expect(_path(router), at, reason: 'one back returns to $at');
      });
    }

    testWidgets('Sessions: two quick taps on the empty button push the scan screen once', (t) async {
      final router = await _pump(t, '/sessions');
      await t.tap(find.byKey(_emptyButton));
      await t.tap(find.byKey(_emptyButton), warnIfMissed: false);
      await t.pumpAndSettle();
      expect(find.text('SCAN', skipOffstage: false), findsOneWidget);
      router.pop();
      await t.pumpAndSettle();
      expect(_path(router), '/sessions');
    });
  });

  group('app lock', () {
    for (final at in ['/sessions', '/machines']) {
      testWidgets('$at locked: the icon is not in the semantics tree nor tappable', (t) async {
        final h = t.ensureSemantics();
        final router = await _pump(t, at,
            machines: const [devbox], conns: [FakeConnection(id: 'm', name: 'm')], locked: true);
        expect(_spoken(), findsNothing);
        expect(find.byKey(_icon, skipOffstage: false).hitTestable(), findsNothing);
        await t.tap(find.byKey(_icon, skipOffstage: false), warnIfMissed: false);
        await t.pump(const Duration(milliseconds: 500));
        expect(_path(router), at, reason: 'a tap under the lock does nothing');
        expect(find.text('SCAN', skipOffstage: false), findsNothing);
        h.dispose();
      });

      testWidgets('$at unlocked (control): the icon is in the semantics tree', (t) async {
        final h = t.ensureSemantics();
        await _pump(t, at, machines: const [devbox], conns: [FakeConnection(id: 'm', name: 'm')]);
        expect(_spoken(), findsOneWidget);
        h.dispose();
      });
    }

    testWidgets('/sessions locked with no machine: the empty button is hidden too', (t) async {
      final h = t.ensureSemantics();
      await _pump(t, '/sessions', locked: true);
      expect(_spoken(), findsNothing);
      expect(find.byKey(_emptyButton, skipOffstage: false).hitTestable(), findsNothing);
      h.dispose();
    });
  });
}
