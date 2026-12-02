import 'dart:async';
import 'dart:convert';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/conn/panel/e2e.dart';
import 'package:hyperox/conn/panel/panel_connection.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/data/panel_machines_repo.dart';

import 'fakes/fake_panel.dart';

// EP-M1 (ADR-138): http and tunnel links are protected by the fingerprint in
// the link. A relay between the phone and the computer (plain ws on a LAN, a
// Cloudflare tunnel) must not be able to swap the key or tamper with frames.

const _http = 'http://192.168.1.20:8377';
const _tunnel = 'https://quiet-river-1234.trycloudflare.com';

/// Sits between the phone and [inner]. [down] sees each frame the computer
/// sends (index 0 is the hello) and returns what the phone gets instead;
/// [up] does the same for what the phone sends. Every frame is recorded.
class _Relay implements PanelSocket {
  _Relay(this.inner, {this.down, this.up}) {
    messages = inner.messages.expand((d) {
      final i = _downCount++;
      final out = down == null ? [d] : down!(i, d);
      seenDown.add(d);
      return out;
    });
  }

  final PanelSocket inner;
  final List<Object?> Function(int i, Object? frame)? down;
  final Object? Function(int i, Object frame)? up;
  final seenDown = <Object?>[];
  final sentUp = <Object>[];
  var _downCount = 0;

  @override
  late final Stream<Object?> messages;

  @override
  void send(Object data) {
    sentUp.add(data);
    final i = sentUp.length - 1;
    final out = up == null ? data : up!(i, data);
    if (out != null) inner.send(out);
  }

  @override
  Future<void> close() => inner.close();
}

Uint8List _flip(Object? frame, int at) {
  final b = Uint8List.fromList(frame! as List<int>);
  final i = at < 0 ? b.length + at : at;
  b[i] ^= 0x01;
  return b;
}

/// The server hello with its static key replaced by another key's.
String _swapKey(Object? hello, String field, int keyByte) {
  final j = jsonDecode(hello! as String) as Map<String, dynamic>;
  j[field] = panelB64(FakePanel.pub(BigInt.parse(keyByte.toRadixString(16).padLeft(2, '0') * 32, radix: 16)));
  return jsonEncode(j);
}

PanelConnector _via(FakePanel panel, List<_Relay> relays, {
  List<Object?> Function(int i, Object? frame)? down,
  Object? Function(int i, Object frame)? up,
}) =>
    (u) async {
      final r = _Relay(await panel.connector(u), down: down, up: up);
      relays.add(r);
      return r;
    };

PanelMachineConnection _conn(FakePanel panel, PanelSecrets s, PanelConnector connect, {String base = _http}) =>
    PanelMachineConnection(
      panel: PanelMachine(id: 'p1', name: 'pc', baseUrl: base, fp: panel.fp),
      secrets: () async => s,
      connect: connect,
      delay: (d) => Future<void>.delayed(const Duration(milliseconds: 1)),
    );

Future<PanelSecrets> _pair(FakePanel panel, {String base = _http}) async => (await pairWithPanel(
  PanelLink(baseUrl: base, code: 'CODE', fp: panel.fp),
  label: 'phone',
  connect: panel.connector,
)).secrets;

Future<void> _until(bool Function() ok) async {
  for (var i = 0; i < 400 && !ok(); i++) {
    await Future<void>.delayed(const Duration(milliseconds: 5));
  }
  expect(ok(), isTrue, reason: 'condition not reached in time');
}

Iterable<Map<String, dynamic>> _cmds(FakePanel panel) => [
  for (final c in panel.conns) ...c.received.where((m) => m['name'] == 'command'),
];

Map<String, Object?> _notice(String excerpt) => {
  'terminal': 't1',
  'agent': 'claude',
  'folder': '/srv/a',
  'kind': 'done',
  'excerpt': excerpt,
};

void main() {
  group('ws for http, wss for https (AC3)', () {
    test('pairing a private http link dials ws:// and an https tunnel link dials wss://', () async {
      for (final (raw, want) in [
        ('http://192.168.1.20:8377/#pair=CODE&fp=', 'ws://192.168.1.20:8377/ws'),
        ('HTTP://10.0.0.1:65535/#pair=CODE&fp=', 'ws://10.0.0.1:65535/ws'),
        ('http://[fd00::1]:8377/#pair=CODE&fp=', 'ws://[fd00::1]:8377/ws'),
        ('https://quiet-river-1234.trycloudflare.com/#pair=CODE&fp=', 'wss://quiet-river-1234.trycloudflare.com/ws'),
        ('https://panel.my-own.example:9443/#pair=CODE&fp=', 'wss://panel.my-own.example:9443/ws'),
      ]) {
        final panel = FakePanel();
        final link = parsePanelLink('$raw${panel.fp}');
        await pairWithPanel(link, label: 'phone', connect: panel.connector);
        expect(panel.urls.single.toString(), want, reason: raw);
      }
    });

    test('a paired http machine connects and reconnects over ws://, never wss://', () async {
      final panel = FakePanel();
      final s = await _pair(panel);
      final c = _conn(panel, s, panel.connector);
      expect(await c.start(), isA<Ready>());
      await panel.dropAll();
      await _until(() => panel.connects >= 3 && c.machine.online);
      expect(panel.urls.map((u) => u.toString()).toSet(), {'ws://192.168.1.20:8377/ws'});
      await c.close();
    });

    test('a paired tunnel machine reconnects over wss:// only', () async {
      final panel = FakePanel();
      final s = await _pair(panel, base: _tunnel);
      final c = _conn(panel, s, panel.connector, base: _tunnel);
      expect(await c.start(), isA<Ready>());
      await panel.dropAll();
      await _until(() => panel.connects >= 3 && c.machine.online);
      expect(panel.urls.map((u) => u.toString()).toSet(), {'wss://quiet-river-1234.trycloudflare.com/ws'});
      await c.close();
    });
  });

  group('a server with another key than fp (AC5)', () {
    for (final base in [_http, _tunnel]) {
      test('pairing with an impostor on $base is refused and the code never leaves the phone', () async {
        final real = FakePanel();
        final impostor = FakePanel(keyByte: 0x22);
        final relays = <_Relay>[];
        await expectLater(
          pairWithPanel(
            PanelLink(baseUrl: base, code: 'CODE', fp: real.fp),
            label: 'p',
            connect: _via(impostor, relays),
          ),
          throwsA(isA<PanelFingerprintMismatch>()),
        );
        expect(relays.single.sentUp, hasLength(1), reason: 'only the client hello was sent');
        expect(relays.single.sentUp.single, isA<String>());
        expect(impostor.conns.single.received, isEmpty);
        expect(impostor.conns.single.closed, isTrue);
        expect(impostor.sessions, isEmpty);
      });
    }

    test('a relay that swaps the key in the hello is refused before the code is sent', () async {
      final panel = FakePanel();
      final relays = <_Relay>[];
      await expectLater(
        pairWithPanel(
          PanelLink(baseUrl: _http, code: 'CODE', fp: panel.fp),
          label: 'p',
          connect: _via(panel, relays, down: (i, f) => [if (i == 0) _swapKey(f, 's', 0x22) else f]),
        ),
        throwsA(isA<PanelFingerprintMismatch>()),
      );
      expect(relays.single.sentUp, hasLength(1));
      expect(panel.pairCode, 'CODE', reason: 'the code was not used up');
      expect(panel.sessions, isEmpty);
    });

    test('a relay that swaps the ephemeral key cannot complete pairing', () async {
      final panel = FakePanel();
      final relays = <_Relay>[];
      Object? error;
      try {
        await pairWithPanel(
          PanelLink(baseUrl: _http, code: 'CODE', fp: panel.fp),
          label: 'p',
          connect: _via(panel, relays, down: (i, f) => [if (i == 0) _swapKey(f, 'e', 0x33) else f]),
          timeout: const Duration(seconds: 2),
        );
      } catch (e) {
        error = e;
      }
      expect(error, isNotNull, reason: 'pairing must not succeed through the relay');
      expect(panel.pairCode, 'CODE', reason: 'the computer never read the code');
      expect(panel.sessions, isEmpty);
      expect(panel.conns.single.received, isEmpty);
    });

    test('after the key changes behind an http address, no auth and no command is sent', () async {
      final panel = FakePanel();
      final impostor = FakePanel(keyByte: 0x22);
      var target = panel;
      final s = await _pair(panel);
      final relays = <_Relay>[];
      final c = _conn(panel, s, (u) => _via(target, relays)(u));
      expect(await c.start(), isA<Ready>());
      final states = <ConnState>[];
      final sub = c.state.listen(states.add);
      target = impostor;
      await panel.dropAll();
      await _until(() => states.isNotEmpty && states.last is Failed && (states.last as Failed).retryIn == null);
      expect(await c.send('t1', 'rm -rf /'), isA<ReplyFailed>());
      expect(await c.kill('t1'), isA<ReplyFailed>());
      await Future<void>.delayed(const Duration(milliseconds: 40));
      expect(impostor.connects, 1, reason: 'no retry after a key mismatch');
      expect(impostor.conns.single.received, isEmpty);
      expect(relays.last.sentUp, hasLength(1), reason: 'only the client hello reached the impostor');
      expect(c.machine.online, isFalse);
      await sub.cancel();
      await c.close();
    });
  });

  group('tampered, replayed or reordered frames through a relay (AC5)', () {
    /// A ready http connection whose relay applies [down] to frames after the
    /// handshake once [armed] is set.
    Future<(PanelMachineConnection, FakePanel, List<_Relay>, List<Notice>, StreamSubscription<Notice>)> setup(
      List<Object?> Function(Object? frame) down, {
      required bool Function() armed,
      Object? Function(Object frame)? up,
      bool Function()? upArmed,
    }) async {
      final panel = FakePanel();
      final s = await _pair(panel);
      final relays = <_Relay>[];
      final c = _conn(
        panel,
        s,
        _via(
          panel,
          relays,
          down: (i, f) => i > 0 && armed() ? down(f) : [f],
          up: up == null ? null : (i, f) => i > 0 && (upArmed?.call() ?? false) ? up(f) : f,
        ),
      );
      expect(await c.start(), isA<Ready>());
      final got = <Notice>[];
      final sub = c.notices().listen(got.add);
      return (c, panel, relays, got, sub);
    }

    for (final (name, at) in [('first', 0), ('middle', 20), ('last (tag)', -1)]) {
      test('a flipped $name byte in a sealed frame is never delivered and the link closes', () async {
        var armed = false;
        final (c, panel, _, got, sub) = await setup((f) {
          armed = false;
          return [_flip(f, at)];
        }, armed: () => armed);
        expect(panel.connects, 2);
        armed = true;
        panel.conns.last.push('notice', _notice('tampered'));
        await _until(() => panel.connects >= 3 && c.machine.online);
        await Future<void>.delayed(const Duration(milliseconds: 20));
        expect(got, isEmpty);
        expect(panel.conns[1].closed, isTrue, reason: 'the tampered link is closed');
        await sub.cancel();
        await c.close();
      });
    }

    test('a flipped byte in a reply fails the command instead of delivering a forged answer', () async {
      var armed = false;
      final (c, panel, _, _, sub) = await setup((f) {
        armed = false;
        return [_flip(f, 0)];
      }, armed: () => armed);
      armed = true;
      final r = await c.send('t1', 'ls');
      expect(r, isA<ReplyFailed>());
      await _until(() => panel.connects >= 3);
      await sub.cancel();
      await c.close();
    });

    test('a frame replayed by the relay is delivered once and the link closes', () async {
      var armed = false;
      final (c, panel, _, got, sub) = await setup((f) {
        armed = false;
        return [f, f];
      }, armed: () => armed);
      armed = true;
      panel.conns.last.push('notice', _notice('once'));
      await _until(() => panel.connects >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(got.map((n) => n.excerpt), ['once']);
      await sub.cancel();
      await c.close();
    });

    test('two frames swapped by the relay are refused: neither arrives', () async {
      var armed = false;
      Object? held;
      final (c, panel, _, got, sub) = await setup((f) {
        if (held == null) {
          held = f;
          return const [];
        }
        final first = held;
        held = null;
        armed = false;
        return [f, first];
      }, armed: () => armed);
      armed = true;
      panel.conns.last.push('notice', _notice('one'));
      panel.conns.last.push('notice', _notice('two'));
      await _until(() => panel.connects >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(got, isEmpty);
      await sub.cancel();
      await c.close();
    });

    test('a frame dropped by the relay makes the next one out of order: refused', () async {
      var armed = false;
      var dropped = false;
      final (c, panel, _, got, sub) = await setup((f) {
        if (!dropped) {
          dropped = true;
          return const [];
        }
        armed = false;
        return [f];
      }, armed: () => armed);
      armed = true;
      panel.conns.last.push('notice', _notice('dropped'));
      panel.conns.last.push('notice', _notice('after'));
      await _until(() => panel.connects >= 3);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(got, isEmpty);
      await sub.cancel();
      await c.close();
    });

    test('a frame from an earlier connection replayed on a new one is refused', () async {
      final panel = FakePanel();
      final s = await _pair(panel);
      final relays = <_Relay>[];
      var replay = false;
      final c = _conn(
        panel,
        s,
        _via(panel, relays, down: (i, f) {
          if (i == 1 && replay) {
            replay = false;
            // the computer's auth answer from the first connection
            return [relays.first.seenDown[1]];
          }
          return [f];
        }),
      );
      expect(await c.start(), isA<Ready>());
      final states = <ConnState>[];
      final sub = c.state.listen(states.add);
      replay = true;
      await panel.dropAll();
      await _until(() => panel.connects >= 4 && c.machine.online);
      // accepted, the replay would have made the second connection ready and
      // there would be no fourth connect
      expect(panel.connects, 4);
      expect(relays, hasLength(3));
      expect(panel.conns[2].closed, isTrue, reason: 'the replayed connection was dropped');
      expect(states.whereType<Failed>().length, greaterThanOrEqualTo(2));
      expect(states.whereType<Ready>(), hasLength(2), reason: 'initial ready (replayed on listen) and the good reconnect');
      await sub.cancel();
      await c.close();
    });

    test('a command frame tampered on the way up is never run and fails on the phone', () async {
      var upArmed = false;
      final (c, panel, _, _, sub) = await setup(
        (f) => [f],
        armed: () => false,
        up: (f) => _flip(f, 0),
        upArmed: () => upArmed,
      );
      upArmed = true;
      final r = await c.kill('t1');
      upArmed = false;
      expect(r, isA<ReplyFailed>());
      expect(_cmds(panel), isEmpty);
      expect(panel.tokens, isEmpty, reason: 'no confirm token was issued');
      await sub.cancel();
      await c.close();
    });
  });
}
