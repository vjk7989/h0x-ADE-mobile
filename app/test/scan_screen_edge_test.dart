import 'dart:async';
import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:go_router/go_router.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/panel_connection.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/conn/ssh/ssh_keys.dart';
import 'package:hyperox/data/panel_machines_repo.dart';
import 'package:hyperox/screens/scan_screen.dart';
import 'package:hyperox/state/connections.dart';
import 'package:hyperox/state/ssh.dart';
import 'package:hyperox/theme/theme_controller.dart';
import 'package:hyperox/theme/themes.dart';
import 'package:material_ui/material_ui.dart';
import 'package:shared_preferences/shared_preferences.dart';

class _Store implements SecretStore {
  final map = <String, String>{};

  /// Keys whose write throws, to fail a save part-way.
  final failWrites = <String>{};
  @override
  Future<String?> read(String key) async => map[key];
  @override
  Future<void> write(String key, String value) async {
    if (failWrites.contains(key)) throw StateError('keystore write');
    map[key] = value;
  }
  @override
  Future<void> delete(String key) async => map.remove(key);
}

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _link = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';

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

PanelPairing _pairing() => const PanelPairing(
  secrets: PanelSecrets(token: 'tok', deviceKey: 'a2V5'),
  device: 'HyperOx phone',
);

Future<(ProviderContainer, _Store)> _pump(
  WidgetTester tester,
  _Cam cam, {
  PanelPairer? pair,
  Map<String, Object> stored = const {},
}) async {
  SharedPreferences.setMockInitialValues(stored);
  final prefs = await SharedPreferences.getInstance();
  final store = _Store();
  final c = ProviderContainer(
    overrides: [
      sharedPrefsProvider.overrideWithValue(prefs),
      secretStoreProvider.overrideWithValue(store),
      connectionsProvider.overrideWithValue(const <MachineConnection>[]),
    ],
  );
  addTearDown(c.dispose);
  final router = GoRouter(
    initialLocation: '/machines/scan',
    routes: [
      GoRoute(path: '/machines', builder: (_, _) => const Text('MACHINES')),
      GoRoute(
        path: '/machines/scan',
        builder: (_, _) => ScanScreen(camera: cam.build, pair: pair ?? (l, {required label}) async => _pairing()),
      ),
    ],
  );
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
      ),
    ),
  );
  await tester.pumpAndSettle();
  return (c, store);
}

Future<void> _scan(WidgetTester tester, _Cam cam, String raw) async {
  cam.feed!(raw);
  await tester.pumpAndSettle();
}

Future<void> _confirm(WidgetTester tester) async {
  await tester.tap(find.text('Pair this phone'));
  await tester.pumpAndSettle();
}

void main() {
  group('scan screen edges', () {
    testWidgets('edge: whitespace, a non-ascii host, a query, an over-long text and a bad port are refused', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam);
      for (final raw in [
        ' \t\n ',
        'https://bücher.example:8377/#pair=a&fp=b',
        'https://pc.ts.net/?pair=a&fp=b',
        'https://pc.ts.net/?x=1#pair=a&fp=b',
        'x' * 100000,
        'https://pc.ts.net:65536/#pair=a&fp=b',
        'https://pc.ts.net:0/#pair=a&fp=b',
        'mailto:a@b.c',
      ]) {
        await _scan(tester, cam, raw);
        expect(find.text('Not a HyperOx pairing QR'), findsOneWidget, reason: raw.length > 60 ? 'long' : raw);
        expect(find.text('Pair with this computer?'), findsNothing);
      }
      expect(c.read(panelMachinesProvider), isEmpty);
      expect(store.map, isEmpty);
    });

    testWidgets('edge: an http hostname link is refused as not private', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      await _scan(tester, cam, 'http://pc.tail1234.ts.net:8377/');
      expect(find.text('This link is not private to your network'), findsOneWidget);
    });

    testWidgets('edge: a missing code is named, then a missing key on the next scan', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      await _scan(tester, cam, 'https://pc.ts.net/#fp=$_fp');
      expect(find.text('This QR has no pairing code'), findsOneWidget);
      await _scan(tester, cam, 'https://pc.ts.net/#pair=a&fp=');
      expect(find.text('This QR has no computer key'), findsOneWidget);
      expect(find.text('This QR has no pairing code'), findsNothing);
      expect(find.text('Pair with this computer?'), findsNothing);
    });

    testWidgets('edge: a punycode host, a port of 65535 and a very long code ask to confirm', (tester) async {
      for (final raw in [
        'https://xn--bcher-kva.example:8377/#pair=a&fp=b',
        'https://pc.ts.net:65535/#pair=a&fp=b',
        'https://pc.ts.net/#pair=${'A' * 4000}&fp=b',
      ]) {
        final cam = _Cam();
        await _pump(tester, cam);
        await _scan(tester, cam, raw);
        expect(find.text('Pair with this computer?'), findsOneWidget, reason: raw.substring(0, raw.length < 40 ? raw.length : 40));
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('edge: the confirm shows the computer, never the one-time pairing code', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      await _scan(tester, cam, 'https://pc.tail1234.ts.net:8377/#pair=SECRETPAIRCODE42&fp=$_fp');
      expect(find.text('Pair with this computer?'), findsOneWidget);
      expect(find.text('pc.tail1234.ts.net'), findsOneWidget);
      expect(find.textContaining('SECRETPAIRCODE42'), findsNothing);
    });

    testWidgets('edge: an IPv6 QR is saved with a bracketed base url', (tester) async {
      final cam = _Cam();
      final (c, _) = await _pump(tester, cam);
      await _scan(tester, cam, 'https://[fd7a:115c:a1e0::1]:8377/#pair=CODE&fp=$_fp');
      await _confirm(tester);
      final saved = c.read(panelMachinesProvider).single;
      expect(saved.baseUrl, 'https://[fd7a:115c:a1e0::1]:8377');
      expect(Uri.parse(saved.baseUrl).host, 'fd7a:115c:a1e0::1');
    });

    testWidgets('edge: an upper-case host with :443 replaces the pairing saved without a port', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: {
        'panel.machines': '[{"id":"old","name":"pc","baseUrl":"https://pc.tail1234.ts.net","fp":"OLDFP"}]',
      });
      store.map['hyperox.panel.old.token.v1'] = 'oldtok';
      store.map['hyperox.panel.old.key.v1'] = 'oldkey';
      await _scan(tester, cam, 'HTTPS://PC.TAIL1234.TS.NET:443/#pair=CODE&fp=$_fp');
      await _confirm(tester);
      final all = c.read(panelMachinesProvider);
      expect(all, hasLength(1));
      expect((all.single.baseUrl, all.single.fp), ('https://pc.tail1234.ts.net', _fp));
      expect(store.map.keys.where((k) => k.contains('.old.')), isEmpty);
    });

    testWidgets('edge: a failed re-scan of a paired computer keeps the old pairing', (tester) async {
      for (final error in <Object>[
        const PanelPairException('wrong or used pairing code'),
        TimeoutException('x'),
      ]) {
        final cam = _Cam();
        final (c, store) = await _pump(
          tester,
          cam,
          pair: (l, {required label}) async => throw error,
          stored: {
            'panel.machines':
                '[{"id":"old","name":"pc","baseUrl":"https://pc.tail1234.ts.net:8377","fp":"OLDFP"}]',
          },
        );
        store.map['hyperox.panel.old.token.v1'] = 'oldtok';
        store.map['hyperox.panel.old.key.v1'] = 'oldkey';
        await _scan(tester, cam, _link);
        await _confirm(tester);
        expect(c.read(panelMachinesProvider).single.id, 'old', reason: '$error');
        expect(store.map['hyperox.panel.old.token.v1'], 'oldtok');
        expect(store.map['hyperox.panel.old.key.v1'], 'oldkey');
      }
    });

    testWidgets('edge: while pairing, further codes are ignored and nothing is asked twice', (tester) async {
      final cam = _Cam();
      final gate = Completer<PanelPairing>();
      var pairs = 0;
      final (c, _) = await _pump(tester, cam, pair: (l, {required label}) {
        pairs++;
        return gate.future;
      });
      await _scan(tester, cam, _link);
      await tester.tap(find.text('Pair this phone'));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Pairing…'), findsOneWidget);
      cam.feed!('https://other.tail1234.ts.net/#pair=B&fp=$_fp');
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.text('Pair with this computer?'), findsNothing);
      gate.complete(_pairing());
      await tester.pumpAndSettle();
      expect(pairs, 1);
      expect(c.read(panelMachinesProvider).single.baseUrl, 'https://pc.tail1234.ts.net:8377');
    });

    testWidgets('edge: permission denied twice shows one message; after Try again a scan asks to confirm', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      final denied = cam.denied!;
      denied();
      denied();
      await tester.pumpAndSettle();
      expect(find.text('Camera access is off'), findsOneWidget);
      expect(cam.built, 1, reason: 'no camera while the permission is off');
      await tester.tap(find.text('Try again'));
      await tester.pumpAndSettle();
      expect(cam.built, 2);
      await _scan(tester, cam, _link);
      expect(find.text('Pair with this computer?'), findsOneWidget);
    });

    testWidgets('edge: the error banner never shows the pairing code', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam, pair: (l, {required label}) async => throw StateError('socket failed'));
      await _scan(tester, cam, 'https://pc.tail1234.ts.net:8377/#pair=SECRETPAIRCODE42&fp=$_fp');
      await _confirm(tester);
      expect(find.text('Could not reach the computer'), findsOneWidget);
      expect(find.textContaining('SECRETPAIRCODE42'), findsNothing);
    });
  });

  group('EP-M1 private http and tunnel links', () {
    const neutral = 'Pairs with the computer whose key is in this QR';
    const notPrivate = 'This link is not private to your network';
    const notPrivateHint = 'Use Tailscale or Cloudflare on the computer.';

    testWidgets('edge: trycloudflare and own-domain links show the neutral key line, ts.net does not', (tester) async {
      for (final (raw, line) in [
        ('https://quiet-river-1234.trycloudflare.com/#pair=CODE&fp=$_fp', true),
        ('https://panel.my-own.example:9443/#pair=CODE&fp=$_fp', true),
        ('https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp', false),
        ('https://PC.TAIL1234.TS.NET/#pair=CODE&fp=$_fp', false),
      ]) {
        final cam = _Cam();
        await _pump(tester, cam);
        await _scan(tester, cam, raw);
        expect(find.text('Pair with this computer?'), findsOneWidget, reason: raw);
        expect(find.text(neutral), line ? findsOneWidget : findsNothing, reason: raw);
        expect(find.textContaining('Not a Tailscale address'), findsNothing, reason: 'the old warning is gone');
        await tester.tap(find.text('Cancel'));
        await tester.pumpAndSettle();
      }
    });

    testWidgets('edge: a private http IP asks to confirm, shows the neutral line and saves an http base url', (tester) async {
      PanelLink? asked;
      final cam = _Cam();
      final (c, _) = await _pump(tester, cam, pair: (l, {required label}) async {
        asked = l;
        return _pairing();
      });
      await _scan(tester, cam, '  http://192.168.1.20:8377/#pair=CODE&fp=$_fp \n');
      expect(find.text('Pair with this computer?'), findsOneWidget);
      expect(find.text('192.168.1.20'), findsOneWidget);
      expect(find.text('Port 8377'), findsOneWidget);
      expect(find.text(neutral), findsOneWidget);
      await _confirm(tester);
      expect(asked!.baseUrl, 'http://192.168.1.20:8377');
      expect(asked!.fp, _fp);
      expect(c.read(panelMachinesProvider).single.baseUrl, 'http://192.168.1.20:8377');
    });

    testWidgets('edge: a ULA IPv6 http link in bracket form asks to confirm', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      await _scan(tester, cam, 'http://[fd00::1]:8377/#pair=CODE&fp=$_fp');
      expect(find.text('Pair with this computer?'), findsOneWidget);
      expect(find.text('fd00::1'), findsOneWidget);
      expect(find.text(neutral), findsOneWidget);
    });

    testWidgets('edge: public, link-local, mapped, out-of-range and port-less http links show the not-private message', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam);
      for (final raw in [
        'http://8.8.8.8:8377/#pair=CODE&fp=$_fp',
        'http://169.254.10.1:8377/#pair=CODE&fp=$_fp',
        'http://172.32.0.1:8377/#pair=CODE&fp=$_fp',
        'http://100.128.0.1:8377/#pair=CODE&fp=$_fp',
        'http://[fe80::1]:8377/#pair=CODE&fp=$_fp',
        'http://[::ffff:10.0.0.1]:8377/#pair=CODE&fp=$_fp',
        'http://10.0.0.1/#pair=CODE&fp=$_fp',
        'http://localhost:8377/#pair=CODE&fp=$_fp',
        'http://pc.local:8377/#pair=CODE&fp=$_fp',
      ]) {
        await _scan(tester, cam, raw);
        expect(find.text(notPrivate), findsOneWidget, reason: raw);
        expect(find.text(notPrivateHint), findsOneWidget, reason: raw);
        expect(find.text('Pair with this computer?'), findsNothing, reason: raw);
      }
      expect(c.read(panelMachinesProvider), isEmpty);
      expect(store.map, isEmpty);
    });

    testWidgets('edge: a private http link without a code or key names what is missing', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      await _scan(tester, cam, 'http://10.0.0.1:8377/#pair=&fp=$_fp');
      expect(find.text('This QR has no pairing code'), findsOneWidget);
      await _scan(tester, cam, 'http://10.0.0.1:8377/#pair=CODE&fp=');
      expect(find.text('This QR has no computer key'), findsOneWidget);
      expect(find.text('Pair with this computer?'), findsNothing);
    });

    testWidgets('edge: userinfo or a query on a private http link is not a pairing QR', (tester) async {
      final cam = _Cam();
      await _pump(tester, cam);
      for (final raw in [
        'http://u:p@10.0.0.1:8377/#pair=CODE&fp=$_fp',
        'http://10.0.0.1:8377/?x=1#pair=CODE&fp=$_fp',
        'ws://10.0.0.1:8377/#pair=CODE&fp=$_fp',
      ]) {
        await _scan(tester, cam, raw);
        expect(find.text('Not a HyperOx pairing QR'), findsOneWidget, reason: raw);
        expect(find.text('Pair with this computer?'), findsNothing);
      }
    });
  });
  // REPAIR-SAME: a computer whose key (fp) is already on the panel list is
  // updated in place (same id, same position) instead of adding a row.
  group('REPAIR-SAME same key at a new address', () {
    const newUrl = 'https://pc.tail1234.ts.net:8377';
    const newHost = 'pc.tail1234.ts.net';
    String row(String id, String url, String fp, {String? name}) =>
        '{"id":"$id","name":"${name ?? Uri.parse(url).host}","baseUrl":"$url","fp":"$fp"}';
    Map<String, Object> rows(List<String> r) => {'panel.machines': '[${r.join(',')}]'};
    void secrets(_Store s, List<String> ids) {
      for (final id in ids) {
        s.map['hyperox.panel.$id.token.v1'] = '${id}tok';
        s.map['hyperox.panel.$id.key.v1'] = '${id}key';
      }
    }

    String updates(String host) => 'Updates $host to the new address';
    const keyChanged = "This computer's security key changed";

    Future<void> tapVisible(WidgetTester tester, String label) async {
      await tester.ensureVisible(find.text(label));
      await tester.pumpAndSettle();
      await tester.tap(find.text(label));
      await tester.pumpAndSettle();
    }

    List<String> savedIds(ProviderContainer c) => [
      for (final m in jsonDecode(c.read(sharedPrefsProvider).getString('panel.machines')!) as List<Object?>)
        (m! as Map<String, Object?>)['id']! as String,
    ];

    testWidgets('edge: two rows with the same key collapse into the first, at its position, '
        'and the duplicate secrets are removed', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('x', 'https://x.example', 'OTHER'),
        row('a', 'https://a.trycloudflare.com', _fp),
        row('y', 'https://y.example', 'OTHER2'),
        row('b', 'https://b.trycloudflare.com', _fp),
      ]));
      secrets(store, ['x', 'a', 'y', 'b']);
      await _scan(tester, cam, _link);
      // Only the first same-key host is named, and the key did not change.
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      expect(find.text(updates('b.trycloudflare.com')), findsNothing);
      expect(find.text(keyChanged), findsNothing);
      await tapVisible(tester, 'Pair this phone');
      final all = c.read(panelMachinesProvider);
      expect(all.map((m) => m.id), ['x', 'a', 'y']);
      expect((all[1].baseUrl, all[1].name, all[1].fp, all[1].label), (newUrl, newHost, _fp, 'HyperOx phone'));
      expect(savedIds(c), ['x', 'a', 'y']);
      expect(store.map['hyperox.panel.a.token.v1'], 'tok');
      expect(store.map['hyperox.panel.a.key.v1'], 'a2V5');
      expect(store.map.keys.where((k) => k.contains('.b.')), isEmpty);
      for (final id in ['x', 'y']) {
        expect(store.map['hyperox.panel.$id.token.v1'], '${id}tok', reason: id);
        expect(store.map['hyperox.panel.$id.key.v1'], '${id}key', reason: id);
      }
    });

    testWidgets('edge: a same-key duplicate already at the new address is folded into the first row', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp),
        row('b', newUrl, _fp),
      ]));
      secrets(store, ['a', 'b']);
      await _scan(tester, cam, _link);
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      expect(find.text(keyChanged), findsNothing);
      await tapVisible(tester, 'Pair this phone');
      final m = c.read(panelMachinesProvider).single;
      expect((m.id, m.baseUrl), ('a', newUrl));
      expect(store.map.keys.where((k) => k.contains('.b.')), isEmpty);
      expect(store.map['hyperox.panel.a.token.v1'], 'tok');
    });

    testWidgets('edge: a renamed row is named by its old host on the sheet and takes the new name', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp, name: 'Work PC'),
      ]));
      secrets(store, ['a']);
      await _scan(tester, cam, _link);
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      expect(find.textContaining('Updates Work PC'), findsNothing);
      await tapVisible(tester, 'Pair this phone');
      final m = c.read(panelMachinesProvider).single;
      expect((m.id, m.name, m.baseUrl), ('a', newHost, newUrl));
    });

    testWidgets('edge: the key compares exactly, a case difference is another computer', (tester) async {
      final cam = _Cam();
      final lower = _fp.toLowerCase();
      expect(lower, isNot(_fp));
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', lower),
      ]));
      secrets(store, ['a']);
      await _scan(tester, cam, _link);
      expect(find.textContaining('Updates '), findsNothing);
      await tapVisible(tester, 'Pair this phone');
      final all = c.read(panelMachinesProvider);
      expect(all, hasLength(2));
      expect((all.first.id, all.first.baseUrl, all.first.fp), ('a', 'https://a.trycloudflare.com', lower));
      expect(all.last.id, isNot('a'));
      expect(store.map['hyperox.panel.a.token.v1'], 'atok');
    });

    testWidgets('edge: spaces around the key in the link are trimmed, so it still matches', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp),
      ]));
      secrets(store, ['a']);
      await _scan(tester, cam, '$newUrl/#pair=CODE&fp=%20$_fp%09');
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      await tapVisible(tester, 'Pair this phone');
      final m = c.read(panelMachinesProvider).single;
      expect((m.id, m.baseUrl, m.fp), ('a', newUrl, _fp));
    });

    testWidgets('edge: a same-key row and another key at the new address: both warnings, one row left', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp),
        row('y', 'https://y.example', 'OTHER2'),
        row('b', newUrl, 'OTHER'),
      ]));
      secrets(store, ['a', 'y', 'b']);
      await _scan(tester, cam, _link);
      expect(find.text(keyChanged), findsOneWidget);
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      await tapVisible(tester, 'Pair this phone');
      final all = c.read(panelMachinesProvider);
      expect(all.map((m) => m.id), ['a', 'y']);
      expect((all.first.baseUrl, all.first.fp), (newUrl, _fp));
      expect(store.map.keys.where((k) => k.contains('.b.')), isEmpty);
      expect(store.map['hyperox.panel.a.token.v1'], 'tok');
      expect(store.map['hyperox.panel.y.token.v1'], 'ytok');
    });

    testWidgets('edge: cancelling at the sheet changes nothing and does not pair', (tester) async {
      final cam = _Cam();
      var pairs = 0;
      final (c, store) = await _pump(
        tester,
        cam,
        pair: (l, {required label}) async {
          pairs++;
          return _pairing();
        },
        stored: rows([
          row('a', 'https://a.trycloudflare.com', _fp),
          row('b', 'https://b.trycloudflare.com', _fp),
        ]),
      );
      secrets(store, ['a', 'b']);
      final before = [for (final m in c.read(panelMachinesProvider)) m.toJson()];
      final secretsBefore = Map.of(store.map);
      await _scan(tester, cam, _link);
      expect(find.text(updates('a.trycloudflare.com')), findsOneWidget);
      await tapVisible(tester, 'Cancel');
      expect(pairs, 0);
      expect([for (final m in c.read(panelMachinesProvider)) m.toJson()], before);
      expect(store.map, secretsBefore);
    });

    testWidgets('edge: a refused pairing leaves both same-key rows and all their secrets', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(
        tester,
        cam,
        pair: (l, {required label}) async => throw const PanelPairException('wrong or used pairing code'),
        stored: rows([
          row('a', 'https://a.trycloudflare.com', _fp),
          row('b', 'https://b.trycloudflare.com', _fp),
        ]),
      );
      secrets(store, ['a', 'b']);
      final secretsBefore = Map.of(store.map);
      await _scan(tester, cam, _link);
      await tapVisible(tester, 'Pair this phone');
      expect(find.text('The computer refused to pair'), findsOneWidget);
      expect(c.read(panelMachinesProvider).map((m) => (m.id, m.baseUrl)), [
        ('a', 'https://a.trycloudflare.com'),
        ('b', 'https://b.trycloudflare.com'),
      ]);
      expect(store.map, secretsBefore);
    });

    testWidgets('edge: the first secret write failing on update keeps the list and every secret', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp),
        row('b', 'https://b.trycloudflare.com', _fp),
      ]));
      secrets(store, ['a', 'b']);
      final secretsBefore = Map.of(store.map);
      store.failWrites.add('hyperox.panel.a.token.v1');
      await _scan(tester, cam, _link);
      await tapVisible(tester, 'Pair this phone');
      expect(find.text('Could not save the pairing'), findsOneWidget);
      expect(c.read(panelMachinesProvider).map((m) => (m.id, m.baseUrl)), [
        ('a', 'https://a.trycloudflare.com'),
        ('b', 'https://b.trycloudflare.com'),
      ]);
      expect(savedIds(c), ['a', 'b']);
      expect(store.map, secretsBefore);
    });

    testWidgets('edge: the device key write failing on update keeps the old token and key together', (tester) async {
      final cam = _Cam();
      final (c, store) = await _pump(tester, cam, stored: rows([
        row('a', 'https://a.trycloudflare.com', _fp),
        row('b', 'https://b.trycloudflare.com', _fp),
      ]));
      secrets(store, ['a', 'b']);
      final secretsBefore = Map.of(store.map);
      store.failWrites.add('hyperox.panel.a.key.v1');
      await _scan(tester, cam, _link);
      await tapVisible(tester, 'Pair this phone');
      // The screen promises "Any earlier pairing was kept".
      expect(find.text('Could not save the pairing'), findsOneWidget);
      expect(c.read(panelMachinesProvider).map((m) => (m.id, m.baseUrl)), [
        ('a', 'https://a.trycloudflare.com'),
        ('b', 'https://b.trycloudflare.com'),
      ]);
      expect(store.map, secretsBefore, reason: 'a half-written update must not leave the new token with the old key');
    });
  });
}
