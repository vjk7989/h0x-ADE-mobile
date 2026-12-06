import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_riverpod/misc.dart' show Override;
import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/panel_connection.dart' show ScanAgain;
import 'package:hyperox/data/ssh_gateway.dart';
import 'package:hyperox/screens/machines_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:material_ui/material_ui.dart';

import 'support/fake_gateway.dart';
import 'support/golden.dart';
import 'support/machines_fixture.dart';

// The Machines header counts "online" by the same rule as the rows: a QR-paired
// computer is online when its live connection is Ready.

Map<String, Object> _stored({required List<String> panelIds, bool ssh = false}) => {
  'panel.machines': jsonEncode([
    for (final id in panelIds)
      {'id': id, 'name': '$id.tail1234.ts.net', 'baseUrl': 'https://$id.tail1234.ts.net:8377', 'fp': 'AB'},
  ]),
  if (ssh) ...storedMachines([devbox]),
};

Future<void> _pump(
  WidgetTester tester, {
  required Map<String, ConnState> panel,
  bool ssh = false,
}) => pumpGolden(
  tester,
  const Scaffold(body: MachinesScreen()),
  stored: _stored(panelIds: panel.keys.toList(), ssh: ssh),
  overrides: <Override>[
    sshGatewayProvider.overrideWithValue(FakeGateway(fallback: FakeBehavior())),
    connectionsProvider.overrideWithValue(const <MachineConnection>[]),
    for (final e in panel.entries) panelStateProvider(e.key).overrideWith((ref) => Stream.value(e.value)),
  ],
);

void main() {
  group('Machines header count', () {
    testWidgets('a QR-paired online computer counts as online', (tester) async {
      await _pump(tester, panel: {'p1': const Ready()});
      expect(find.text('online'), findsOneWidget);
      expect(find.text('1 machine · 1 online'), findsOneWidget);
    });

    testWidgets('a QR-paired offline computer does not count', (tester) async {
      await _pump(tester, panel: {'p1': const Failed('lost')});
      expect(find.text('offline'), findsOneWidget);
      expect(find.text('1 machine · 0 online'), findsOneWidget);
    });

    testWidgets('a QR-paired computer that must be scanned again does not count', (tester) async {
      await _pump(tester, panel: {'p1': const ScanAgain()});
      expect(find.text('scan again'), findsOneWidget);
      expect(find.text('1 machine · 0 online'), findsOneWidget);
    });

    testWidgets('an SSH machine, an online and an offline QR computer: header equals the online rows', (tester) async {
      await _pump(tester, panel: {'p1': const Ready(), 'p2': const Failed('lost')}, ssh: true);
      expect(find.text('online'), findsNWidgets(2));
      expect(find.text('3 machines · 2 online'), findsOneWidget);
    });
  });
}
