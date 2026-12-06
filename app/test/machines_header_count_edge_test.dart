import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/panel_connection.dart' show KeyChanged, ScanAgain;
import 'package:hyperox/data/ssh_gateway.dart';
import 'package:hyperox/data/ssh_machines_repo.dart' show SshMachine;
import 'package:hyperox/screens/machines_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_gateway.dart';
import 'support/golden.dart';
import 'support/machines_fixture.dart';

// MOB-PAIR-FIXES AC3 edges: the header "N online" equals the rows shown
// online, for SSH and QR machines, in every panel state, and while the live
// state changes.

Map<String, Object> _stored({required List<String> panelIds, List<SshMachine> ssh = const []}) => {
  'panel.machines': jsonEncode([
    for (final id in panelIds)
      {'id': id, 'name': '$id.tail1234.ts.net', 'baseUrl': 'https://$id.tail1234.ts.net:8377', 'fp': 'AB'},
  ]),
  if (ssh.isNotEmpty) ...storedMachines(ssh),
};

/// Pumps the Machines screen with QR machines whose live state streams are
/// [panel]. No settle: a connecting row may animate for ever.
Future<void> _pump(
  WidgetTester tester, {
  required Map<String, Stream<ConnState>> panel,
  List<SshMachine> ssh = const [],
  Map<String, FakeBehavior> sshByHost = const {},
  Frame frame = Frame.phone,
  bool tall = false,
}) async {
  await pumpGolden(
    tester,
    const Scaffold(body: MachinesScreen()),
    frame: frame,
    settle: false,
    stored: _stored(panelIds: panel.keys.toList(), ssh: ssh),
    overrides: <Override>[
      sshGatewayProvider.overrideWithValue(FakeGateway(byHost: sshByHost, fallback: FakeBehavior())),
      connectionsProvider.overrideWithValue(const <MachineConnection>[]),
      for (final e in panel.entries) panelStateProvider(e.key).overrideWith((ref) => e.value),
    ],
  );
  // Many rows: a tall phone so every row is built and can be counted.
  if (tall) tester.view.physicalSize = const Size(360, 2400);
  await _frames(tester);
}

Future<void> _frames(WidgetTester tester) async {
  for (var i = 0; i < 6; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

final _header = RegExp(r'^(\d+) machines? · (\d+) online$');

/// The header's (machines, online) numbers; fails when there is no header.
(int, int) _headerCounts() {
  final texts = [
    for (final e in find.byType(Text).evaluate())
      if ((e.widget as Text).data case final String d when _header.hasMatch(d)) d,
  ];
  expect(texts, hasLength(1), reason: 'exactly one Machines header count');
  final m = _header.firstMatch(texts.single)!;
  return (int.parse(m.group(1)!), int.parse(m.group(2)!));
}

int get _onlineRows => find.text('online').evaluate().length;

void main() {
  group('Machines header count edges (AC3)', () {
    testWidgets('edge: a QR computer still connecting does not count', (tester) async {
      await _pump(tester, panel: {'p1': Stream.value(const Connecting())});
      expect(find.text('connecting'), findsWidgets);
      expect(find.text('1 machine · 0 online'), findsOneWidget);
    });

    testWidgets('edge: a QR computer with no live state yet (empty stream) is connecting, not online', (tester) async {
      await _pump(tester, panel: {'p1': const Stream<ConnState>.empty()});
      expect(find.text('connecting'), findsWidgets);
      expect(find.text('1 machine · 0 online'), findsOneWidget);
    });

    testWidgets('edge: a QR computer whose key changed does not count', (tester) async {
      await _pump(tester, panel: {'p1': Stream.value(const KeyChanged())});
      expect(find.text('key changed'), findsWidgets);
      expect(find.text('1 machine · 0 online'), findsOneWidget);
    });

    testWidgets('edge: approval and new-host-key states read connecting, not online', (tester) async {
      await _pump(
        tester,
        panel: {
          'p1': Stream.value(const NeedsApproval('1234')),
          'p2': Stream.value(const HostKeyNew('SHA256:abc')),
        },
      );
      expect(find.text('2 machines · 0 online'), findsOneWidget);
      expect(_onlineRows, 0);
    });

    testWidgets('edge: a live state stream that errors: header equals the rows shown online', (tester) async {
      await _pump(tester, panel: {'p1': Stream<ConnState>.error(StateError('boom'))});
      final (machines, online) = _headerCounts();
      expect(machines, 1);
      expect(online, _onlineRows);
    });

    testWidgets('every panel state and SSH machines together: header equals the online rows', (tester) async {
      await _pump(
        tester,
        panel: {
          'p1': Stream.value(const Ready()),
          'p2': Stream.value(const Connecting()),
          'p3': Stream.value(const ScanAgain()),
          'p4': Stream.value(const Failed('lost')),
          'p5': Stream.value(const KeyChanged()),
          'p6': Stream.value(const Ready()),
        },
        ssh: [devbox, raspi],
        sshByHost: {devbox.host: FakeBehavior(end: const Failed('cannot connect: down'))},
        tall: true,
      );
      // p1, p6 and raspi are online; devbox and the other QR computers are not.
      expect(_onlineRows, 3);
      expect(find.text('8 machines · 3 online'), findsOneWidget);
    });

    testWidgets('edge: only SSH machines, one offline: header equals the online rows', (tester) async {
      await _pump(
        tester,
        panel: const {},
        ssh: [devbox, raspi, gcp],
        sshByHost: {gcp.host: FakeBehavior(end: const Failed('cannot connect: x'))},
      );
      expect(_onlineRows, 2);
      expect(find.text('3 machines · 2 online'), findsOneWidget);
    });

    testWidgets('edge: the header follows the live state: connecting, ready, lost, scan again, ready', (tester) async {
      final live = StreamController<ConnState>();
      addTearDown(live.close);
      await _pump(tester, panel: {'p1': live.stream}, ssh: [devbox]);
      Future<void> step(ConnState s, int online) async {
        live.add(s);
        await _frames(tester);
        expect(find.text('2 machines · $online online'), findsOneWidget, reason: '$s');
        expect(_onlineRows, online, reason: '$s');
      }

      await step(const Connecting(), 1);
      await step(const Ready(), 2);
      await step(const Failed('lost'), 1);
      await step(const ScanAgain(), 1);
      await step(const Ready(), 2);
      await step(const KeyChanged(), 1);
    });

    testWidgets('edge: no machines at all shows no count', (tester) async {
      await _pump(tester, panel: const {});
      expect(find.textContaining(' online'), findsNothing);
    });

    testWidgets('edge: wide layout: the detail pane of an online QR computer agrees with its row', (tester) async {
      // Two-pane layout: the first machine (the QR one) is shown in the detail
      // pane. Its state word must match the row and the header.
      await _pump(tester, panel: {'p1': Stream.value(const Ready())}, frame: Frame.tablet);
      expect(find.text('1 machine · 1 online'), findsOneWidget);
      expect(find.text('offline'), findsNothing);
      expect(find.text('not reachable'), findsNothing);
    });
  });
}
