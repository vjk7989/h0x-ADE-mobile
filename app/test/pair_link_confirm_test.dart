import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/conn/machine_connection.dart';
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
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// A pairing link, cold start or warm start, only ever opens the confirm sheet;
// the computer is asked to pair after the Pair tap and never before.

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _link = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';
const _ask = 'Pair with this computer?';

String _wrap(String link) => 'hyperox://pair?link=${Uri.encodeComponent(link)}';

class _Run {
  _Run(this.container, this.router);
  final ProviderContainer container;
  final GoRouter router;
  final pairs = <PanelLink>[];
}

/// A router wired like the app's (deepLinkTarget, then redirectFor; the scan
/// route hands `link` to [ScanScreen.initialLink] and keys the screen by it).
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
            pair: (l, {required label}) async {
              run.pairs.add(l);
              return const PanelPairing(
                secrets: PanelSecrets(token: 'tok', deviceKey: 'a2V5'),
                device: 'HyperOx phone',
              );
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

void main() {
  group('warm start', () {
    testWidgets('a link that arrives while the app runs opens the confirm sheet, then pairs on the tap', (tester) async {
      final run = await _pump(tester, initial: '/machines');
      expect(find.text('MACHINES'), findsOneWidget);
      // What Flutter does for onNewIntent: a route update from the platform.
      await run.router.routeInformationProvider.didPushRouteInformation(
        RouteInformation(uri: Uri.parse(_wrap(_link))),
      );
      await tester.pumpAndSettle();
      expect(run.router.routerDelegate.currentConfiguration.uri.path, '/machines/scan');
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.baseUrl, 'https://pc.tail1234.ts.net:8377');
    });

    testWidgets('a second link while the scan screen is open asks again, for the new link', (tester) async {
      final run = await _pump(tester, initial: '/machines/scan?link=${Uri.encodeComponent(_link)}');
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text(_ask), findsNothing);
      await run.router.routeInformationProvider.didPushRouteInformation(
        RouteInformation(uri: Uri.parse(_wrap('https://other.tail1234.ts.net:8377/#pair=C2&fp=$_fp'))),
      );
      await tester.pumpAndSettle();
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('other.tail1234.ts.net'), findsOneWidget);
      expect(run.pairs, isEmpty);
    });
  });

  group('cold start', () {
    final deep = '/?link=${Uri.encodeComponent(_link)}';

    testWidgets('the sheet shows and nothing pairs until the Pair tap', (tester) async {
      final run = await _pump(tester, initial: deep);
      expect(find.text(_ask), findsOneWidget);
      await tester.pump(const Duration(seconds: 10));
      expect(run.pairs, isEmpty);
      expect(run.container.read(panelMachinesProvider), isEmpty);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs, hasLength(1));
      expect(run.container.read(panelMachinesProvider), hasLength(1));
    });

    testWidgets('a sheet dismissed by Cancel, Back or a tap outside never pairs', (tester) async {
      for (final dismiss in <Future<void> Function()>[
        () => tester.tap(find.text('Cancel')),
        () => tester.binding.handlePopRoute(),
        () => tester.tapAt(const Offset(180, 20)),
      ]) {
        final run = await _pump(tester, initial: deep);
        expect(find.text(_ask), findsOneWidget);
        await dismiss();
        await tester.pumpAndSettle();
        expect(find.text(_ask), findsNothing);
        expect(run.pairs, isEmpty);
        expect(run.container.read(panelMachinesProvider), isEmpty);
      }
    });
  });
}
