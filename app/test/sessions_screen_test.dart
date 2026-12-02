import 'dart:async';
import 'dart:io';

import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/auth/app_lock.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/data/ssh_gateway.dart';
import 'package:hyperox/data/ssh_machines_repo.dart';
import 'package:hyperox/router.dart';
import 'package:hyperox/screens/agent_screen.dart';
import 'package:hyperox/screens/sessions_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/inbox.dart';
import 'package:hyperox/state/ssh.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:hyperox/widgets/hx.dart';
import 'package:hyperox/widgets/hx_refresh.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_connection.dart';
import 'support/fake_core.dart';
import 'support/fake_gateway.dart';
import 'support/golden.dart';
import 'support/golden_expect.dart';
import 'support/machines_fixture.dart';

/// EP-M3: the Sessions tab (first tab, the target of '/'), its rows, groups,
/// empty state and answers, and the routes around it.

const _empty = 'No sessions yet — on the computer run `h0x --pair` or start an agent';

Session _s(String t, String agent, String folder, String status,
        {String? kind, String msg = '', bool live = true}) =>
    Session(
      terminal: t,
      name: t,
      agent: agent,
      folder: folder,
      status: status,
      live: live,
      blockedKind: kind,
      message: msg,
    );

/// One permission (needs you), one working, one done.
Map<String, Session> _studioSessions() => {
      'a': _s('a', 'claude', '/home/me/acme-web', 'blocked',
          kind: 'permission', msg: 'Allow edit to README.md?'),
      'b': _s('b', 'opencode', '/home/me/api-server', 'working', msg: 'Running tests (34/120)…'),
      'c': _s('c', 'codex', '/home/me/acme-web', 'done', msg: 'Done: 3 files changed'),
    };

_Spy _studio() => _Spy(id: 'studio', name: 'studio-pc', sessions: _studioSessions());

_Spy _box() => _Spy(id: 'box', name: 'box', sessions: {
      'd': _s('d', 'gemini', '/home/me/infra', 'working', msg: 'Planning the rollout'),
    });

/// Counts reads and answers; [reply] (when set) is what approve/deny give
/// instead of the fake's own answer; [gate] holds approve until completed.
class _Spy extends FakeConnection {
  _Spy({super.id, super.name, super.sessions});

  var reads = 0;
  final approves = <String>[];
  final denies = <String>[];
  Reply? reply;
  final gates = <Completer<Reply>>[];
  var hold = false;

  @override
  Future<List<Session>> sessions() {
    reads++;
    return super.sessions();
  }

  @override
  Future<Reply> approve(String terminal) {
    approves.add(terminal);
    if (hold) {
      final g = Completer<Reply>();
      gates.add(g);
      return g.future;
    }
    final r = reply;
    return r != null ? Future.value(r) : super.approve(terminal);
  }

  @override
  Future<Reply> deny(String terminal) {
    denies.add(terminal);
    final r = reply;
    return r != null ? Future.value(r) : super.deny(terminal);
  }
}

class _Gate implements BiometricGate {
  @override
  Future<bool> available() async => true;

  @override
  Future<bool> authenticate(String reason) async => true;
}

List<Override> _plain(List<FakeConnection> conns) => [
      connectionsProvider.overrideWithValue(<MachineConnection>[...conns]),
      inboxPollProvider.overrideWithValue(null),
    ];

List<Override> _shell(List<FakeConnection> conns) => [
      connectionsProvider.overrideWithValue(<MachineConnection>[...conns]),
      sshGatewayProvider.overrideWithValue(FakeGateway(fallback: FakeBehavior())),
      inboxPollProvider.overrideWithValue(null),
      secretStoreProvider.overrideWithValue(MemSecrets()),
      biometricGateProvider.overrideWithValue(_Gate()),
    ];

Future<void> _show(WidgetTester t, List<FakeConnection> conns,
    {double scale = 1, Brightness b = Brightness.light}) async {
  await pumpGolden(t, const SessionsScreen(),
      textScale: scale, brightness: b, overrides: _plain(conns));
  await t.pumpAndSettle();
}

/// The real router at [at], with [machines] stored (they count as known).
Future<void> _route(WidgetTester t, String at, List<FakeConnection> conns,
    {List<SshMachine> machines = const [devbox], Frame frame = Frame.phone}) async {
  await pumpShellGolden(
    t,
    at,
    frame: frame,
    stored: machines.isEmpty ? const {} : storedMachines(machines),
    overrides: _shell(conns),
  );
  await t.pumpAndSettle();
}

/// A live terminal may animate for ever: frames by hand.
Future<void> _frames(WidgetTester t, [int n = 10]) async {
  for (var i = 0; i < n; i++) {
    await t.pump(const Duration(milliseconds: 100));
  }
}

String _path(WidgetTester t) => GoRouter.of(t.element(find.byType(Scaffold).first))
    .routerDelegate
    .currentConfiguration
    .uri
    .path;

double _y(WidgetTester t, Finder f) => t.getTopLeft(f).dy;

/// Follows redirects from [start] until none; fails on a loop.
String _settle(String start, {bool signedIn = false, int ssh = 0, bool account = true}) {
  var at = start;
  final seen = <String>{at};
  for (var i = 0; i < 10; i++) {
    final next = redirectFor(location: at, signedIn: signedIn, sshMachines: ssh, accountMode: account);
    if (next == null) return at;
    expect(seen.add(next), isTrue, reason: 'redirect loop from $start: $seen -> $next');
    at = next;
  }
  fail('no stop after 10 redirects from $start');
}

void main() {
  group('redirectFor (AC1)', () {
    test("SSH-only: '/' goes to /sessions from one machine up, /machines at zero", () {
      expect(redirectFor(location: '/', signedIn: false, sshMachines: 0, accountMode: false), '/machines');
      expect(redirectFor(location: '/', signedIn: false, sshMachines: 1, accountMode: false), '/sessions');
      expect(redirectFor(location: '/', signedIn: false, sshMachines: 999, accountMode: false), '/sessions');
    });

    test("account mode: '/' goes to /sessions when signed in or a machine is known, else sign-in", () {
      expect(redirectFor(location: '/', signedIn: false, sshMachines: 0, accountMode: true), '/sign-in');
      expect(redirectFor(location: '/', signedIn: true, sshMachines: 0, accountMode: true), '/sessions');
      expect(redirectFor(location: '/', signedIn: false, sshMachines: 1, accountMode: true), '/sessions');
      expect(redirectFor(location: '/', signedIn: true, sshMachines: 3, accountMode: true), '/sessions');
    });

    test('/sessions itself never redirects once known (no loop back to /)', () {
      expect(redirectFor(location: '/sessions', signedIn: false, sshMachines: 1, accountMode: false), isNull);
      expect(redirectFor(location: '/sessions', signedIn: true, sshMachines: 0, accountMode: true), isNull);
      expect(redirectFor(location: '/sessions', signedIn: false, sshMachines: 1, accountMode: true), isNull);
    });

    test('deep link to /sessions with no machines: SSH-only stays, account mode signs in', () {
      expect(redirectFor(location: '/sessions', signedIn: false, sshMachines: 0, accountMode: false), isNull);
      expect(redirectFor(location: '/sessions', signedIn: false, sshMachines: 0, accountMode: true), '/sign-in');
    });

    test('no redirect loop between /, /sessions and /sign-in in either mode', () {
      for (final account in [false, true]) {
        for (final signedIn in [false, true]) {
          for (final ssh in [0, 1]) {
            for (final start in ['/', '/sessions', '/sign-in', '/inbox', '/machines']) {
              final end = _settle(start, signedIn: signedIn, ssh: ssh, account: account);
              expect(end, isNot('/'), reason: '$start in account=$account ssh=$ssh signedIn=$signedIn');
              final known = signedIn || ssh > 0;
              if (start == '/') {
                expect(end, known ? '/sessions' : (account ? '/sign-in' : '/machines'));
              }
            }
          }
        }
      }
    });
  });

  group('routes (AC1, AC4, AC5)', () {
    testWidgets("'/' with a stored machine lands on Sessions, the first tab", (t) async {
      await _route(t, '/', [_studio()]);
      expect(_path(t), '/sessions');
      expect(find.byType(SessionsScreen), findsOneWidget);
      final sessions = t.getCenter(find.text('Sessions').last);
      final inbox = t.getCenter(find.text('Inbox').last);
      expect(sessions.dx, lessThan(inbox.dx), reason: 'Sessions is left of Inbox in the bar');
    });

    testWidgets("'/' with no machine (SSH-only) lands on Machines, not Sessions", (t) async {
      await _route(t, '/', const [], machines: const []);
      expect(_path(t), '/machines');
    });

    testWidgets('deep link to /sessions with no machines: empty state, no Start agent', (t) async {
      await _route(t, '/sessions', const [], machines: const []);
      expect(_path(t), '/sessions');
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Start agent'), findsNothing);
      expect(t.takeException(), isNull);
    });

    testWithSemantics('the needs-you badge sits on Sessions, not on Inbox', (t) async {
      // _studio: one permission row needs the person.
      await _route(t, '/inbox', [_studio()]);
      expect(find.bySemanticsLabel('Sessions, 1 needs you'), findsOneWidget);
      expect(find.bySemanticsLabel(RegExp(r'^Inbox.*needs you')), findsNothing);
      expect(find.bySemanticsLabel(RegExp(r'^Inbox, selected$')), findsOneWidget);
    });

    testWidgets('Inbox stays a tab: tapping it from Sessions goes to /inbox', (t) async {
      await _route(t, '/sessions', [_studio()]);
      await t.tap(find.text('Inbox').last);
      await t.pumpAndSettle();
      expect(_path(t), '/inbox');
    });

    testWidgets('tapping a row opens /agent/:machine/:terminal (AC3)', (t) async {
      await _route(t, '/sessions', [_studio()]);
      await t.tap(find.text('Running tests (34/120)…'));
      await _frames(t);
      final agent = t.widget<AgentScreen>(find.byType(AgentScreen));
      expect(agent.machineId, 'studio');
      expect(agent.terminal, 'b');
      // A pushed page does not change the router's base location (it stays
      // '/sessions'); the agent page's own state holds its path.
      expect(GoRouterState.of(t.element(find.byType(AgentScreen))).uri.path, '/agent/studio/b');
    });

    testWidgets('back from an agent opened from Sessions returns to Sessions', (t) async {
      await _route(t, '/sessions', [_studio()]);
      await t.tap(find.text('Running tests (34/120)…'));
      await _frames(t);
      await t.tap(find.byTooltip('Back'));
      await _frames(t);
      expect(_path(t), '/sessions');
      expect(find.byType(AgentScreen), findsNothing);
    });

    testWidgets("back from a deep-linked agent (nothing to pop) goes '/' -> /sessions (AC4)", (t) async {
      await _route(t, '/agent/studio/b', [_studio()]);
      await _frames(t);
      expect(find.byType(AgentScreen), findsOneWidget);
      await t.tap(find.byTooltip('Back'));
      await _frames(t);
      expect(_path(t), '/sessions');
    });

    testWidgets("a machine row on the phone opens '/' -> /sessions (AC4)", (t) async {
      await _route(t, '/machines', [FakeConnection(id: devbox.id, name: devbox.name)]);
      await t.tap(find.text('devbox').first);
      await t.pumpAndSettle();
      expect(_path(t), '/sessions');
    });

    testWidgets('explicit "Open inbox" on the tablet machine pane still goes to /inbox (AC4)', (t) async {
      await _route(t, '/machines', [FakeConnection(id: devbox.id, name: devbox.name)],
          frame: Frame.tablet);
      final open = find.text('Open inbox');
      if (open.evaluate().isEmpty) {
        // The pane shows the selected machine: select it first.
        await t.tap(find.text('devbox').first);
        await t.pumpAndSettle();
      }
      await t.tap(find.text('Open inbox').first);
      await t.pumpAndSettle();
      expect(_path(t), '/inbox');
    });

    // Terminal ids are opaque: a slash, a space, unicode or a percent sign
    // must reach the agent screen unchanged.
    for (final id in ['w/1', 'tëst 1', '50%', 'αβγ']) {
      testWidgets('a terminal id "$id" survives the route to the agent screen', (t) async {
        final conn = _Spy(id: 'studio', name: 'studio-pc', sessions: {
          id: _s(id, 'claude', '/srv/x', 'working', msg: 'odd id row'),
        });
        await _route(t, '/sessions', [conn]);
        await t.tap(find.text('odd id row'));
        await _frames(t);
        expect(t.takeException(), isNull);
        final agent = t.widget<AgentScreen>(find.byType(AgentScreen));
        expect(agent.machineId, 'studio');
        expect(agent.terminal, id);
      });
    }

    testWidgets('Start agent (some machine online, no sessions) goes to /spaces', (t) async {
      await _route(t, '/sessions', [_Spy(id: 'studio', name: 'studio-pc', sessions: {})]);
      expect(find.text(_empty), findsOneWidget);
      await t.tap(find.text('Start agent'));
      await t.pumpAndSettle();
      expect(_path(t), '/spaces');
    });
  });

  group('SessionsScreen list (AC2)', () {
    testWidgets('needs-you group first, then the rest', (t) async {
      await _show(t, [_studio(), _box()]);
      expect(find.text('Sessions'), findsOneWidget);
      expect(find.text('1 need you'), findsOneWidget);
      final needs = find.text('NEEDS YOU');
      final working = find.text('WORKING');
      final done = find.text('DONE');
      expect(needs, findsOneWidget);
      expect(_y(t, needs), lessThan(_y(t, working)));
      expect(_y(t, working), lessThan(_y(t, done)));
      expect(_y(t, find.text('Allow edit to README.md?')),
          lessThan(_y(t, find.text('Running tests (34/120)…'))));
    });

    testWidgets('only needs-you rows: one group, no empty state', (t) async {
      final a = _Spy(id: 'm', name: 'm', sessions: {
        'p': _s('p', 'claude', '/a', 'blocked', kind: 'permission', msg: 'Allow rm?'),
        'q': _s('q', 'codex', '/b', 'blocked', kind: 'question', msg: 'Which branch?'),
      });
      await _show(t, [a]);
      expect(find.text('NEEDS YOU'), findsOneWidget);
      expect(find.text('WORKING'), findsNothing);
      expect(find.text('2 need you'), findsOneWidget);
      expect(find.text(_empty), findsNothing);
      expect(find.text('Approve'), findsOneWidget, reason: 'only the permission has it');
    });

    testWidgets('no needs-you rows: no needs-you group, "0 need you"', (t) async {
      await _show(t, [_box()]);
      expect(find.text('NEEDS YOU'), findsNothing);
      expect(find.text('WORKING'), findsOneWidget);
      expect(find.text('0 need you'), findsOneWidget);
      expect(find.text('Approve'), findsNothing);
    });

    testWidgets('zero machines: empty text, no Start agent, no subtitle', (t) async {
      await _show(t, []);
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Start agent'), findsNothing);
      expect(find.textContaining('need you'), findsNothing);
      expect(find.text('all machines offline'), findsNothing);
    });

    testWidgets('one online machine with no sessions: empty text with Start agent', (t) async {
      await _show(t, [_Spy(id: 'm', name: 'm', sessions: {})]);
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Start agent'), findsOneWidget);
    });

    testWidgets('all machines offline, never read: empty text, no Start agent', (t) async {
      final a = _Spy(id: 'm', name: 'm', sessions: {})..setState(const Failed('timed out'));
      final b = _Spy(id: 'n', name: 'n', sessions: {})..setState(const Failed('timed out'));
      await _show(t, [a, b]);
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Start agent'), findsNothing);
      expect(find.text('all machines offline'), findsOneWidget);
    });

    testWidgets('all offline with last-known rows: dimmed, "offline" tag, no Approve, no Start', (t) async {
      final a = _studio();
      await _show(t, [a]);
      a.setState(const Failed('lost'));
      await t.pumpAndSettle();
      expect(find.text('Allow edit to README.md?'), findsOneWidget, reason: 'last known rows stay');
      expect(find.text('all machines offline'), findsOneWidget);
      expect(find.text('Approve'), findsNothing);
      expect(find.text('Start agent'), findsNothing);
      final muted = t.element(find.byType(SessionsScreen)).hx.colors.muted;
      final tags = t.widgetList<HxTag>(find.byType(HxTag)).where((w) => w.word == 'offline').toList();
      expect(tags.length, 3);
      expect(tags.every((w) => w.color == muted), isTrue, reason: 'offline rows are dimmed');
    });

    testWidgets('mixed online and offline: only the offline rows are tagged', (t) async {
      final a = _studio();
      final b = _box();
      await _show(t, [a, b]);
      b.setState(const Failed('lost'));
      await t.pumpAndSettle();
      final offline = t.widgetList<HxTag>(find.byType(HxTag)).where((w) => w.word == 'offline');
      expect(offline.length, 1, reason: 'the box row only');
      expect(find.text('Approve'), findsOneWidget, reason: 'studio is online');
      expect(find.text('all machines offline'), findsNothing);
      expect(find.text('1 need you'), findsOneWidget);
      expect(find.text(_empty), findsNothing);
    });

    testWidgets('loading: a spinner and "syncing…", no empty text', (t) async {
      final a = _studio()..setState(const Connecting());
      await pumpGolden(t, const SessionsScreen(), overrides: _plain([a]), settle: false);
      expect(find.text('syncing…'), findsOneWidget);
      expect(find.byType(CircularProgressIndicator), findsOneWidget);
      expect(find.text(_empty), findsNothing);
    });

    testWidgets('pull-to-refresh calls refresh (every ready machine is read again)', (t) async {
      final a = _studio();
      await _show(t, [a]);
      final before = a.reads;
      await t.widget<HxRefresh>(find.byType(HxRefresh)).onRefresh();
      await t.pumpAndSettle();
      expect(a.reads, before + 1);
    });

    testWidgets('pull-to-refresh with no machines completes and does nothing', (t) async {
      await _show(t, []);
      await t.widget<HxRefresh>(find.byType(HxRefresh)).onRefresh();
      await t.pumpAndSettle();
      expect(find.text(_empty), findsOneWidget);
    });

    testWidgets('many rows scroll; the last one is reachable', (t) async {
      final a = _Spy(id: 'm', name: 'm', sessions: {
        for (var i = 0; i < 40; i++) 'j$i': _s('j$i', 'claude', '/w/$i', 'working', msg: 'job $i'),
      });
      await _show(t, [a]);
      expect(find.text('job 39'), findsNothing, reason: 'below the fold');
      await t.scrollUntilVisible(
        find.text('job 39'),
        300,
        scrollable: find.descendant(of: find.byType(ListView), matching: find.byType(Scrollable)).first,
      );
      expect(find.text('job 39'), findsOneWidget);
      expect(t.takeException(), isNull);
    });

    testWidgets('a machine removed while on screen takes its rows away, no crash', (t) async {
      await _show(t, [_studio(), _box()]);
      expect(find.text('Allow edit to README.md?'), findsOneWidget);
      // The connections change under the screen (the machine was removed).
      await pumpGolden(t, const SessionsScreen(), overrides: _plain([_box()]));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Allow edit to README.md?'), findsNothing);
      expect(find.text('Planning the rollout'), findsOneWidget);
    });

    testWidgets('the last machine removed while on screen: empty state', (t) async {
      await _show(t, [_studio()]);
      await pumpGolden(t, const SessionsScreen(), overrides: _plain(const []));
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text(_empty), findsOneWidget);
      expect(find.text('Start agent'), findsNothing);
    });

    for (final b in Brightness.values) {
      testWidgets('text scale 2 on a narrow phone: no overflow ($b)', (t) async {
        await _show(t, [_studio(), _box()], scale: 2, b: b);
        t.view.physicalSize = const Size(280, 800);
        await t.pumpAndSettle();
        expect(t.takeException(), isNull);
        expect(find.text('Approve'), findsOneWidget);
        expect(find.text('Deny'), findsOneWidget);
      });
    }

    testWidgets('text scale 2, narrow, empty state with Start agent: no overflow', (t) async {
      await _show(t, [_Spy(id: 'm', name: 'm', sessions: {})], scale: 2);
      t.view.physicalSize = const Size(280, 800);
      await t.pumpAndSettle();
      expect(t.takeException(), isNull);
      expect(find.text('Start agent'), findsOneWidget);
    });
  });

  group('answers (AC3)', () {
    testWidgets('Approve and Deny call the connection for that terminal, like the Inbox', (t) async {
      final a = _studio();
      await _show(t, [a]);
      await t.tap(find.text('Approve'));
      await t.pumpAndSettle();
      expect(a.approves, ['a']);
      expect(a.log, contains('keys a enter'));
      await t.tap(find.text('Deny'));
      await t.pumpAndSettle();
      expect(a.denies, ['a']);
      expect(a.log, contains('keys a esc'));
    });

    testWidgets('an answer re-reads the sessions', (t) async {
      final a = _studio();
      await _show(t, [a]);
      final before = a.reads;
      await t.tap(find.text('Approve'));
      await t.pumpAndSettle();
      expect(a.reads, greaterThan(before));
    });

    testWidgets('approve on a locked computer: the error shows, the row stays', (t) async {
      final a = _studio()..reply = const Locked();
      await _show(t, [a]);
      await t.tap(find.text('Approve'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('The computer is locked.'), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('Allow edit to README.md?'), findsOneWidget);
      expect(find.text('Approve'), findsOneWidget);
    });

    testWidgets('approve after the prompt changed (hash mismatch): the error shows, the row stays',
        (t) async {
      const msg = 'The prompt changed. Look again before answering.';
      final a = _studio()..reply = const ReplyFailed(msg);
      await _show(t, [a]);
      await t.tap(find.text('Approve'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text(msg), findsOneWidget);
      await t.pumpAndSettle();
      expect(find.text('Approve'), findsOneWidget);
    });

    testWidgets('deny rate-limited: the error shows', (t) async {
      final a = _studio()..reply = const RateLimited(7);
      await _show(t, [a]);
      await t.tap(find.text('Deny'));
      await t.pump();
      await t.pump(const Duration(milliseconds: 300));
      expect(find.text('Too many requests. Try again in 7 s.'), findsOneWidget);
    });

    testWidgets('a double tap on Approve answers once', (t) async {
      final a = _studio()..hold = true;
      await _show(t, [a]);
      await t.tap(find.text('Approve'));
      await t.pump(const Duration(milliseconds: 50));
      await t.tap(find.text('Approve'), warnIfMissed: false);
      await t.pump(const Duration(milliseconds: 50));
      for (final g in a.gates) {
        if (!g.isCompleted) g.complete(const Done());
      }
      await t.pumpAndSettle();
      expect(a.approves.length, 1, reason: 'the second tap must not send a second Enter');
    });
  });

  test('AC6: the Sessions screen uses theme tokens only (no literal colours)', () {
    final src = File('lib/screens/sessions_screen.dart').readAsStringSync();
    expect(RegExp(r'Color\(0x').hasMatch(src), isFalse);
    expect(RegExp(r'\bColors\.').hasMatch(src), isFalse);
    expect(RegExp(r'Color\.fromA?RGBO?\(').hasMatch(src), isFalse);
  });
}
