import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/data/ssh_gateway.dart';
import 'package:hyperox/screens/sessions_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/inbox.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/theme/theme_controller.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'support/fake_gateway.dart';
import 'support/golden.dart';
import 'support/machines_fixture.dart';

/// The scan-QR icon at the top right of Sessions and Machines, and the
/// primary "Scan QR code" button in the empty Sessions state.

const _icon = ValueKey('scan-qr-action');
const _emptyButton = ValueKey('scan-qr-empty');

Future<void> _sessionsWithRouter(WidgetTester t) async {
  SharedPreferences.setMockInitialValues({});
  final prefs = await SharedPreferences.getInstance();
  final router = GoRouter(
    initialLocation: '/sessions',
    routes: [
      GoRoute(path: '/sessions', builder: (_, _) => const SessionsScreen()),
      GoRoute(path: '/machines/scan', builder: (_, _) => const Text('SCAN')),
    ],
  );
  t.view.physicalSize = const Size(411, 919);
  t.view.devicePixelRatio = 1.0;
  addTearDown(t.view.reset);
  await t.pumpWidget(
    ProviderScope(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        connectionsProvider.overrideWithValue(const <MachineConnection>[]),
        inboxPollProvider.overrideWithValue(null),
      ],
      child: MaterialApp.router(theme: themeData(themeById('paper')), routerConfig: router),
    ),
  );
  await t.pumpAndSettle();
}

void main() {
  group('scan QR entry points', () {
    testWidgets('Sessions: the icon is there and opens the scan screen', (t) async {
      await _sessionsWithRouter(t);
      expect(find.byKey(_icon), findsOneWidget);
      expect(find.byTooltip('Scan QR code'), findsOneWidget);
      await t.tap(find.byKey(_icon));
      await t.pumpAndSettle();
      expect(find.text('SCAN'), findsOneWidget);
    });

    testWidgets('Sessions with no machine: the empty state has a Scan QR code button', (t) async {
      await _sessionsWithRouter(t);
      expect(find.byKey(_emptyButton), findsOneWidget);
      expect(find.text('Scan QR code'), findsOneWidget);
      await t.tap(find.byKey(_emptyButton));
      await t.pumpAndSettle();
      expect(find.text('SCAN'), findsOneWidget);
    });

    testWidgets('Machines: the icon is in the header', (t) async {
      await pumpShellGolden(
        t,
        '/machines',
        stored: storedMachines(const [devbox]),
        overrides: [
          connectionsProvider.overrideWithValue(const <MachineConnection>[]),
          sshGatewayProvider.overrideWithValue(FakeGateway(fallback: FakeBehavior())),
          inboxPollProvider.overrideWithValue(null),
        ],
      );
      await t.pumpAndSettle();
      expect(find.byKey(_icon), findsOneWidget);
      expect(find.byTooltip('Scan QR code'), findsOneWidget);
    });
  });
}
