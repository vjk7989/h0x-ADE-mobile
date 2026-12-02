import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/auth/app_lock.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/panel_connection.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/conn/ssh/ssh_keys.dart';
import 'package:hyperox/data/panel_machines_repo.dart';
import 'package:hyperox/router.dart';
import 'package:hyperox/screens/scan_screen.dart';
import 'package:hyperox/screens/unlock_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/ssh.dart';
import 'package:hyperox/theme/theme_controller.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:hyperox/widgets/code_rain.dart';
import 'package:hyperox/widgets/hx.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

// EP-M2 (Paste link) and EP-M6 (hyperox://pair deep link) on the scan screen.

class _Store implements SecretStore {
  final map = <String, String>{};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async => map[key] = value;
  @override
  Future<void> delete(String key) async => map.remove(key);
}

class _Cam {
  void Function(String)? feed;
  VoidCallback? denied;
  int built = 0;

  Widget build(BuildContext context, void Function(String) onCode, VoidCallback onDenied) {
    feed = onCode;
    denied = onDenied;
    built++;
    return Container(color: const Color(0xFF111111));
  }
}

/// A biometric prompt the test answers.
class _Gate implements BiometricGate {
  final answer = Completer<bool>();
  @override
  Future<bool> available() async => true;
  @override
  Future<bool> authenticate(String reason) => answer.future;
}

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _link = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';
const _ask = 'Pair with this computer?';
const _notQr = 'Not a HyperOx pairing QR';
const _notPrivate = 'This link is not private to your network';
const _noCode = 'This QR has no pairing code';
const _noKey = 'This QR has no computer key';

String _wrap(String link) => 'hyperox://pair?link=${Uri.encodeComponent(link)}';

PanelPairing _pairing() => const PanelPairing(
  secrets: PanelSecrets(token: 'tok', deviceKey: 'a2V5'),
  device: 'HyperOx phone',
);

class _Run {
  _Run(this.container, this.store, this.cam);
  final ProviderContainer container;
  final _Store store;
  final _Cam cam;
  final pairs = <PanelLink>[];
  int clipboardReads = 0;
}

/// Pumps the scan screen behind a router whose redirect and scan route are
/// wired like the app's (deepLinkTarget, then redirectFor; the scan route
/// hands `link` to [ScanScreen.initialLink]).
Future<_Run> _pump(
  WidgetTester tester, {
  String initial = '/machines/scan',
  bool account = false,
  PanelPairer? pair,
  BiometricGate? lock,
  bool settle = true,
}) async {
  SharedPreferences.setMockInitialValues({if (lock != null) 'lock.enabled': true});
  final prefs = await SharedPreferences.getInstance();
  final store = _Store();
  final c = ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      secretStoreProvider.overrideWithValue(store),
      connectionsProvider.overrideWithValue(const <MachineConnection>[]),
      codeRainAnimateProvider.overrideWithValue(false),
      if (lock != null) biometricGateProvider.overrideWithValue(lock),
    ],
  );
  addTearDown(c.dispose);
  final run = _Run(c, store, _Cam());
  final router = GoRouter(
    initialLocation: initial,
    redirect: (_, state) =>
        deepLinkTarget(state.uri) ??
        redirectFor(location: state.uri.path, signedIn: false, sshMachines: 0, accountMode: account),
    routes: [
      GoRoute(path: '/', builder: (_, _) => const Text('ROOT')),
      GoRoute(path: '/sign-in', builder: (_, _) => const Text('SIGN IN')),
      GoRoute(path: '/machines', builder: (_, _) => const Text('MACHINES')),
      GoRoute(
        path: '/machines/scan',
        builder: (_, state) => ScanScreen(
          camera: run.cam.build,
          initialLink: state.uri.queryParameters['link'],
          pair: pair ??
              (l, {required label}) async {
                run.pairs.add(l);
                return _pairing();
              },
        ),
      ),
    ],
  );
  addTearDown(router.dispose);
  tester.view.physicalSize = const Size(360, 800);
  tester.view.devicePixelRatio = 1.0;
  addTearDown(tester.view.reset);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: c,
      child: MaterialApp.router(
        debugShowCheckedModeBanner: false,
        theme: themeData(themeById(kDefaultLightTheme)),
        routerConfig: router,
        builder: lock == null ? null : (_, child) => AppLockScope(child: child!),
      ),
    ),
  );
  if (settle) {
    await tester.pumpAndSettle();
  } else {
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
  }
  return run;
}

/// Makes the clipboard hold [data]: a `{'text': ...}` map, or null for an
/// empty system clipboard.
void _clip(WidgetTester tester, _Run run, Map<String, Object?>? data) {
  tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, (call) async {
    if (call.method == 'Clipboard.getData') {
      run.clipboardReads++;
      return data;
    }
    return null;
  });
  addTearDown(
    () => tester.binding.defaultBinaryMessenger.setMockMethodCallHandler(SystemChannels.platform, null),
  );
}

Future<void> _paste(WidgetTester tester) async {
  await tester.tap(find.text('Paste link'));
  await tester.pumpAndSettle();
}

Future<void> _pasteText(WidgetTester tester, _Run run, String text) async {
  _clip(tester, run, {'text': text});
  await _paste(tester);
}

void _nothingSaved(_Run run) {
  expect(run.pairs, isEmpty);
  expect(run.container.read(panelMachinesProvider), isEmpty);
  expect(run.store.map, isEmpty);
}

void main() {
  group('Paste link button', () {
    testWidgets('edge: one Paste link button beside the camera; Try again stays unique when the camera is off', (tester) async {
      final run = await _pump(tester);
      expect(find.text('Paste link'), findsOneWidget);
      expect(find.widgetWithText(HxButton, 'Paste link'), findsOneWidget);
      expect(find.text('Try again'), findsNothing);
      run.cam.denied!();
      await tester.pumpAndSettle();
      expect(find.text('Camera access is off'), findsOneWidget);
      expect(find.widgetWithText(HxButton, 'Try again'), findsOneWidget);
      expect(find.widgetWithText(HxButton, 'Paste link'), findsOneWidget);
      _clip(tester, run, {'text': _link});
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(run.clipboardReads, 0, reason: 'Try again does not read the clipboard');
      expect(run.cam.built, 2);
    });

    testWidgets('edge: with the camera off, a pasted link still asks to confirm', (tester) async {
      final run = await _pump(tester);
      run.cam.denied!();
      await tester.pumpAndSettle();
      await _pasteText(tester, run, _link);
      expect(run.clipboardReads, 1);
      expect(find.text(_ask), findsOneWidget);
    });
  });

  group('a pasted link (AC1)', () {
    testWidgets('a valid link goes through the same confirm and pairing as a scan', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, _link);
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('pc.tail1234.ts.net'), findsOneWidget);
      expect(run.pairs, isEmpty, reason: 'nothing pairs before the Pair tap');
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      final want = parsePanelLink(_link);
      expect(run.pairs.single.baseUrl, want.baseUrl);
      expect(run.pairs.single.code, want.code);
      expect(run.pairs.single.fp, _fp);
      final saved = run.container.read(panelMachinesProvider).single;
      expect((saved.baseUrl, saved.fp), ('https://pc.tail1234.ts.net:8377', _fp));
    });

    testWidgets('edge: whitespace and newlines around the pasted link are ignored', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, '\n  $_link \r\n\t');
      expect(find.text(_ask), findsOneWidget);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.fp, _fp);
    });

    testWidgets('edge: an empty clipboard, a null clipboard and a null text show the banner, no sheet', (tester) async {
      for (final data in <Map<String, Object?>?>[
        {'text': ''},
        {'text': ' \n\t '},
        null,
      ]) {
        final run = await _pump(tester);
        _clip(tester, run, data);
        await _paste(tester);
        expect(tester.takeException(), isNull, reason: '$data');
        expect(find.text(_notQr), findsOneWidget, reason: '$data');
        expect(find.text(_ask), findsNothing, reason: '$data');
        _nothingSaved(run);
      }
    });

    testWidgets('edge: invalid pasted links show the same named banners as a scan', (tester) async {
      final run = await _pump(tester);
      for (final (raw, title) in [
        ('http://8.8.8.8:8377/#pair=CODE&fp=$_fp', _notPrivate),
        ('http://10.0.0.1/#pair=CODE&fp=$_fp', _notPrivate),
        ('https://pc.ts.net/#fp=$_fp', _noCode),
        ('https://pc.ts.net/#pair=CODE&fp=', _noKey),
        ('https://u:p@pc.ts.net/#pair=CODE&fp=$_fp', _notQr),
        ('https://pc.ts.net/?x=1#pair=CODE&fp=$_fp', _notQr),
        (r'C:\Users\me\pair.txt', _notQr),
        ('x' * 100000, _notQr),
      ]) {
        await _pasteText(tester, run, raw);
        expect(find.text(title), findsOneWidget, reason: raw.length > 60 ? 'long' : raw);
        expect(find.text(_ask), findsNothing);
      }
      _nothingSaved(run);
    });

    testWidgets('edge: the same bad text pasted twice reads the clipboard twice and shows the error again', (tester) async {
      final run = await _pump(tester);
      const bad = 'http://8.8.8.8:8377/#pair=CODE&fp=$_fp';
      await _pasteText(tester, run, bad);
      expect(find.text(_notPrivate), findsOneWidget);
      await _paste(tester);
      expect(run.clipboardReads, 2);
      expect(find.text(_notPrivate), findsOneWidget);
      // Another error in between: the same paste brings its banner back.
      run.cam.feed!('https://pc.ts.net/#fp=$_fp');
      await tester.pumpAndSettle();
      expect(find.text(_noCode), findsOneWidget);
      expect(find.text(_notPrivate), findsNothing);
      await _paste(tester);
      expect(find.text(_notPrivate), findsOneWidget);
      expect(find.text(_noCode), findsNothing);
    });

    testWidgets('edge: a valid paste then Cancel saves nothing; pasting again asks again', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, _link);
      expect(find.text(_ask), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(find.text(_ask), findsNothing);
      _nothingSaved(run);
      await _paste(tester);
      expect(find.text(_ask), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      _nothingSaved(run);
    });

    testWidgets('edge: a paste while pairing is ignored', (tester) async {
      final gate = Completer<PanelPairing>();
      var pairs = 0;
      final run = await _pump(tester, pair: (l, {required label}) {
        pairs++;
        return gate.future;
      });
      await _pasteText(tester, run, _link);
      await tester.tap(find.text('Pair this phone'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Pairing…'), findsOneWidget);
      _clip(tester, run, {'text': 'https://other.tail1234.ts.net/#pair=B&fp=$_fp'});
      await tester.tap(find.text('Paste link'));
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text(_ask), findsNothing);
      gate.complete(_pairing());
      await tester.pumpAndSettle();
      expect(pairs, 1);
      expect(run.container.read(panelMachinesProvider).single.baseUrl, 'https://pc.tail1234.ts.net:8377');
    });

    testWidgets('edge: a very long valid code pasted asks to confirm', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, 'https://pc.ts.net/#pair=${'A' * 4000}&fp=$_fp');
      expect(find.text(_ask), findsOneWidget);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.code, 'A' * 4000);
    });
  });

  group('hyperox://pair?link= pasted or scanned (AC2)', () {
    testWidgets('a pasted hyperox link pairs with the inner link and its fp', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, '  ${_wrap(_link)}\n');
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('pc.tail1234.ts.net'), findsOneWidget);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect((run.pairs.single.baseUrl, run.pairs.single.fp), ('https://pc.tail1234.ts.net:8377', _fp));
    });

    testWidgets('a scanned hyperox QR asks to confirm like a panel QR', (tester) async {
      final run = await _pump(tester);
      run.cam.feed!(_wrap('http://192.168.1.20:8377/#pair=CODE&fp=$_fp'));
      await tester.pumpAndSettle();
      expect(find.text(_ask), findsOneWidget);
      expect(find.text('192.168.1.20'), findsOneWidget);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.baseUrl, 'http://192.168.1.20:8377');
    });

    testWidgets('edge: bad hyperox links show the same named banners', (tester) async {
      final run = await _pump(tester);
      final enc = Uri.encodeComponent(_link);
      for (final (raw, title) in [
        ('hyperox://pair', _notQr),
        ('hyperox://pair?link=', _notQr),
        ('hyperox://pair?other=$enc', _notQr),
        ('hyperox://evil?link=$enc', _notQr),
        ('hyperoxx://pair?link=$enc', _notQr),
        ('hyperox://pair?link=${Uri.encodeComponent(enc)}', _notQr),
        (_wrap('http://8.8.8.8:8377/#pair=CODE&fp=$_fp'), _notPrivate),
        (_wrap('https://u:p@pc.ts.net/#pair=CODE&fp=$_fp'), _notQr),
        (_wrap('https://pc.ts.net/#fp=$_fp'), _noCode),
        (_wrap('x' * 100000), _notQr),
      ]) {
        await _pasteText(tester, run, raw);
        expect(find.text(title), findsOneWidget, reason: raw.length > 80 ? 'long' : raw);
        expect(find.text(_ask), findsNothing);
      }
      _nothingSaved(run);
    });

    testWidgets('edge: an upper-case HYPEROX scheme asks to confirm', (tester) async {
      final run = await _pump(tester);
      await _pasteText(tester, run, 'HYPEROX://pair?link=${Uri.encodeComponent(_link)}');
      expect(find.text(_ask), findsOneWidget);
    });

    testWidgets('edge: malformed UTF-8 in a hyperox link shows a banner, not a crash', (tester) async {
      final run = await _pump(tester);
      for (final raw in ['hyperox://pair?link=%FF', 'hyperox://pair?link=%C3%28']) {
        run.cam.feed!(raw);
        await tester.pumpAndSettle();
        expect(tester.takeException(), isNull, reason: 'scanned $raw');
        expect(find.text(_notQr), findsOneWidget, reason: 'scanned $raw');
        await _pasteText(tester, run, raw);
        expect(tester.takeException(), isNull, reason: raw);
        expect(find.text(_notQr), findsOneWidget, reason: raw);
      }
      _nothingSaved(run);
    });
  });

  group('deep link (AC3, AC4)', () {
    final deep = '/?link=${Uri.encodeComponent(_link)}';

    testWidgets('a deep link opens the confirm sheet and never pairs before the Pair tap', (tester) async {
      final run = await _pump(tester, initial: deep);
      expect(find.text(_ask), findsOneWidget);
      await tester.pump(const Duration(seconds: 5));
      expect(run.pairs, isEmpty);
      expect(run.container.read(panelMachinesProvider), isEmpty);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect((run.pairs.single.baseUrl, run.pairs.single.fp), ('https://pc.tail1234.ts.net:8377', _fp));
      expect(run.container.read(panelMachinesProvider).single.fp, _fp);
    });

    testWidgets('edge: the /pair path form of the deep link opens the sheet too', (tester) async {
      final run = await _pump(tester, initial: '/pair?link=${Uri.encodeComponent(_link)}');
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
    });

    testWidgets('edge: deep link then system Back closes the sheet and pairs nothing', (tester) async {
      final run = await _pump(tester, initial: deep);
      expect(find.text(_ask), findsOneWidget);
      await tester.binding.handlePopRoute();
      await tester.pumpAndSettle();
      expect(find.text(_ask), findsNothing);
      _nothingSaved(run);
      await tester.tap(find.byTooltip('Back'));
      await tester.pumpAndSettle();
      expect(find.text('MACHINES'), findsOneWidget);
      _nothingSaved(run);
    });

    testWidgets('edge: deep link then Cancel saves nothing', (tester) async {
      final run = await _pump(tester, initial: deep);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      _nothingSaved(run);
    });

    testWidgets('edge: an invalid deep link shows the named banner and no sheet', (tester) async {
      for (final (inner, title) in [
        ('http://8.8.8.8:8377/#pair=CODE&fp=$_fp', _notPrivate),
        ('https://u:p@pc.ts.net/#pair=CODE&fp=$_fp', _notQr),
        ('https://pc.ts.net/#fp=$_fp', _noCode),
        (Uri.encodeComponent(_link), _notQr),
      ]) {
        final run = await _pump(tester, initial: '/?link=${Uri.encodeComponent(inner)}');
        expect(find.text(title), findsOneWidget, reason: inner);
        expect(find.text(_ask), findsNothing, reason: inner);
        _nothingSaved(run);
      }
    });

    testWidgets('edge: an expired deep link is refused by the computer with the same banner', (tester) async {
      final run = await _pump(
        tester,
        initial: deep,
        pair: (l, {required label}) async => throw const PanelPairException('wrong or used pairing code'),
      );
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(find.text('The computer refused to pair'), findsOneWidget);
      expect(run.container.read(panelMachinesProvider), isEmpty);
      expect(run.store.map, isEmpty);
    });

    testWidgets('edge: a hyperox link nested in the deep link is refused (decoded once)', (tester) async {
      final nested = Uri.encodeComponent(_wrap(_link));
      final run = await _pump(tester, initial: '/?link=$nested');
      expect(find.text(_ask), findsNothing);
      expect(find.text(_notQr), findsOneWidget);
      _nothingSaved(run);
    });

    testWidgets('edge: signed out in account mode the deep link reaches the sheet, not sign-in', (tester) async {
      final run = await _pump(tester, initial: deep, account: true);
      expect(find.text('SIGN IN'), findsNothing);
      expect(find.text(_ask), findsOneWidget);
      expect(run.pairs, isEmpty);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.fp, _fp);
    });

    testWidgets('edge: an empty link on the scan route opens no sheet and pairs nothing', (tester) async {
      final run = await _pump(tester, initial: '/machines/scan?link=');
      expect(find.text(_ask), findsNothing);
      _nothingSaved(run);
    });

    testWidgets('edge: with the app locked the deep link waits, then asks after unlock', (tester) async {
      final gate = _Gate();
      final run = await _pump(tester, initial: deep, lock: gate, settle: false);
      expect(find.text('Welcome back'), findsOneWidget);
      expect(find.text(_ask), findsNothing, reason: 'nothing is shown or tappable while locked');
      expect(run.pairs, isEmpty);
      gate.answer.complete(true);
      await tester.pumpAndSettle();
      expect(find.text('Welcome back'), findsNothing);
      expect(find.text(_ask), findsOneWidget, reason: 'the link survives the lock');
      expect(run.pairs, isEmpty);
      await tester.tap(find.text('Pair this phone'));
      await tester.pumpAndSettle();
      expect(run.pairs.single.fp, _fp);
    });
  });
}
