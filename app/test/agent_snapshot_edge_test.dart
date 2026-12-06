import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/screens/agent_screen.dart';
import 'package:hyperox/state/agent_session.dart';
import 'package:material_ui/material_ui.dart' hide Key;

import 'support/fake_connection.dart';
import 'support/golden.dart';

/// A panel-like connection: view() fails (UnsupportedError by default), the
/// screen text comes from read(). State comes from the base fake, which
/// replays the last state to each new listener like the panel does.
class _Panel extends FakeConnection {
  String text = 'line one\nline two';
  Object viewError = UnsupportedError('the panel has no live terminal view');

  /// Holds view() until completed (null: answer at once).
  Completer<void>? viewGate;

  /// Holds every read until completed (null: answer at once).
  Completer<void>? readGate;
  Duration readDelay = Duration.zero;
  Object? readError;

  int views = 0;
  int reads = 0;
  int inFlight = 0;
  int maxInFlight = 0;
  final lineArgs = <int>[];

  @override
  Future<TermView> view(String terminal, {int history = 5000}) async {
    views++;
    final g = viewGate;
    if (g != null) await g.future;
    throw viewError;
  }

  @override
  Future<String> read(String terminal, {int lines = 50}) async {
    reads++;
    lineArgs.add(lines);
    inFlight++;
    maxInFlight = math.max(maxInFlight, inFlight);
    try {
      final g = readGate;
      if (g != null) await g.future;
      if (readDelay > Duration.zero) await Future<void>.delayed(readDelay);
      final e = readError;
      if (e != null) throw e;
      return text;
    } finally {
      inFlight--;
    }
  }
}

/// An SSH-like connection with a working view(); counts reads.
class _Ssh extends FakeConnection {
  int reads = 0;

  @override
  Future<String> read(String terminal, {int lines = 50}) {
    reads++;
    return super.read(terminal, lines: lines);
  }
}

const _fast = Duration(milliseconds: 20);
const _tick = Duration(milliseconds: 80);

AgentController _make(FakeConnection c) => AgentController(c, 't1', snapshotEvery: _fast);

Future<void> _wait([Duration d = _tick]) => Future<void>.delayed(d);

String _screen(AgentController a) => a.terminal.buffer.getText();

/// The terminal rows, trailing blanks trimmed.
List<String> _rows(AgentController a) {
  final lines = a.terminal.buffer.lines;
  return [for (var i = 0; i < lines.length; i++) lines[i].getText().trimRight()];
}

/// Whether row [row] starts with [ch] in column 0 (getText hides a staircase).
bool _atColumn0(AgentController a, int row, String ch) =>
    a.terminal.buffer.lines[row].getCodePoint(0) == ch.runes.first;

Session _say(Session s, String message) => Session(
  terminal: s.terminal,
  name: s.name,
  agent: s.agent,
  folder: s.folder,
  status: s.status,
  live: s.live,
  blockedKind: s.blockedKind,
  message: message,
);

Future<void> _frames(WidgetTester tester, [int n = 6]) async {
  for (var i = 0; i < n; i++) {
    await tester.pump(const Duration(milliseconds: 100));
  }
}

Future<void> _open(WidgetTester tester, FakeConnection fake, {String t = 't1'}) async {
  fake.live = {
    for (final e in fake.live.entries)
      e.key: e.key == 't2' ? _say(e.value, 'Allow edit to README.md?') : e.value,
  };
  await pumpGolden(
    tester,
    AgentScreen(machineId: 'fake', terminal: t, connection: fake),
    settle: false,
  );
  await _frames(tester);
}

Future<void> _close(WidgetTester tester) async {
  await tester.pumpWidget(const SizedBox());
  await tester.pump();
}

void main() {
  group('snapshot mode: the text', () {
    test('reads 200 lines each time', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      expect(c.lineArgs, isNotEmpty);
      expect(c.lineArgs, everyElement(200));
      a.dispose();
    });

    test('empty text: ready with a blank screen, and clears old text', () async {
      final c = _Panel()..text = '';
      final a = _make(c);
      await a.start();
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(_screen(a).trim(), isEmpty);
      c.text = 'something';
      await _wait();
      expect(_screen(a), contains('something'));
      c.text = '';
      await _wait();
      expect(_screen(a), isNot(contains('something')));
      expect(a.phase, AgentPhase.ready);
      a.dispose();
    });

    test('bare \\n lines each start at column 0', () async {
      final c = _Panel()..text = 'ab\ncd\nef';
      final a = _make(c);
      await a.start();
      await _wait();
      final rows = _rows(a);
      final i = rows.indexOf('ab');
      expect(i, isNonNegative);
      expect(rows.sublist(i, i + 3), ['ab', 'cd', 'ef']);
      expect(_atColumn0(a, i + 1, 'c'), isTrue, reason: 'no staircase');
      expect(_atColumn0(a, i + 2, 'e'), isTrue, reason: 'no staircase');
      a.dispose();
    });

    test('text that already has \\r\\n gets no blank lines between', () async {
      final c = _Panel()..text = 'ab\r\ncd\nef\r\ngh';
      final a = _make(c);
      await a.start();
      await _wait();
      final rows = _rows(a);
      final i = rows.indexOf('ab');
      expect(i, isNonNegative);
      expect(rows.sublist(i, i + 4), ['ab', 'cd', 'ef', 'gh']);
      expect(_atColumn0(a, i + 1, 'c'), isTrue);
      expect(_atColumn0(a, i + 3, 'g'), isTrue);
      a.dispose();
    });

    test('a trailing newline adds no text and keeps the rows in place', () async {
      final c = _Panel()..text = 'ab\ncd\n';
      final a = _make(c);
      await a.start();
      await _wait();
      final rows = _rows(a);
      final i = rows.indexOf('ab');
      expect(rows.sublist(i, i + 3), ['ab', 'cd', '']);
      expect(_screen(a).trim(), 'ab\ncd');
      a.dispose();
    });

    test('thousands of lines: the last line shows, nothing throws', () async {
      final c = _Panel()..text = [for (var i = 0; i < 3000; i++) 'L$i'].join('\n');
      final a = _make(c);
      await a.start();
      await _wait();
      final rows = _rows(a);
      expect(rows, contains('L0'));
      expect(rows, contains('L2999'));
      expect(a.phase, AgentPhase.ready);
      // More than the terminal keeps (5000): the oldest go, the newest stay.
      c.text = [for (var i = 0; i < 6000; i++) 'M$i'].join('\n');
      await _wait(const Duration(milliseconds: 200));
      final after = _rows(a);
      expect(after, contains('M5999'));
      expect(after, isNot(contains('L2999')), reason: 'a redraw clears the scrollback');
      expect(a.phase, AgentPhase.ready);
      a.dispose();
    });

    test('unicode and emoji survive', () async {
      final c = _Panel()..text = 'héllo wörld\n日本語 ✓\n🚀 done';
      final a = _make(c);
      await a.start();
      await _wait();
      final s = _screen(a);
      expect(s, contains('héllo wörld'));
      expect(s, contains('日本語'));
      expect(s, contains('✓'));
      expect(s, contains('🚀'));
      expect(s, contains('done'));
      a.dispose();
    });

    test('the same text again is not redrawn; changed text is', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      // Mark the screen: a redraw would wipe the mark.
      a.terminal.write('\x1b[HMARK');
      final n = c.reads;
      await _wait();
      expect(c.reads, greaterThan(n), reason: 'still polling');
      expect(_screen(a), contains('MARK'), reason: 'unchanged text: no redraw');
      c.text = 'changed';
      await _wait();
      expect(_screen(a), isNot(contains('MARK')));
      expect(_screen(a), contains('changed'));
      a.dispose();
    });

    test('a failing first read leaves it ready; the next good read shows', () async {
      final c = _Panel()..readError = StateError('no answer');
      final a = _make(c);
      await a.start();
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(a.error, isNull);
      expect(_screen(a).trim(), isEmpty);
      c.readError = null;
      await _wait();
      expect(_screen(a), contains('line one'));
      a.dispose();
    });

    test('a read that throws UnsupportedError is swallowed too', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      c.readError = UnsupportedError('nope');
      c.text = 'never shown';
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(_screen(a), contains('line one'));
      expect(_screen(a), isNot(contains('never shown')));
      a.dispose();
    });
  });

  group('snapshot mode: timing', () {
    test('a read slower than the poll never overlaps another', () async {
      final c = _Panel()..readDelay = const Duration(milliseconds: 100);
      final a = _make(c);
      await a.start();
      await _wait(const Duration(milliseconds: 350));
      expect(c.maxInFlight, 1);
      expect(c.reads, greaterThanOrEqualTo(2), reason: 'polling goes on after a slow read');
      expect(c.reads, lessThanOrEqualTo(4));
      expect(_screen(a), contains('line one'));
      a.dispose();
    });

    test('a read that completes after dispose writes nothing', () async {
      final c = _Panel()..readGate = Completer<void>();
      final a = _make(c);
      await a.start();
      expect(c.reads, 1, reason: 'the first read starts at once');
      c.text = 'too late';
      a.dispose();
      c.readGate!.complete();
      await _wait();
      expect(_screen(a), isNot(contains('too late')));
      expect(c.reads, 1, reason: 'no reads after dispose');
    });

    test('dispose while view() is pending: no reads, stays attaching', () async {
      final c = _Panel()..viewGate = Completer<void>();
      final a = _make(c);
      final started = a.start();
      a.dispose();
      c.viewGate!.complete();
      await started;
      await _wait();
      expect(c.reads, 0);
      expect(a.phase, AgentPhase.attaching);
    });
  });

  group('snapshot mode: connection state', () {
    test('Failed dims and pauses; Ready views again, redraws, resumes', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      expect(_screen(a), contains('line one'));
      expect(c.views, 1);

      c.setState(const Failed('lost', retryIn: Duration(seconds: 2)));
      await _wait(_fast);
      expect(a.phase, AgentPhase.reconnecting);
      expect(a.retryIn, const Duration(seconds: 2));
      final paused = c.reads;
      await _wait();
      expect(c.reads, paused, reason: 'no reads while reconnecting');
      expect(_screen(a), contains('line one'), reason: 'the last text stays');

      c.setState(const Connecting());
      await _wait(_fast);
      expect(a.phase, AgentPhase.reconnecting);
      expect(c.views, 1, reason: 'Connecting does not re-attach');

      c.text = 'after the drop';
      c.setState(const Ready());
      await _wait();
      expect(c.views, 2, reason: 'one re-attach on Ready');
      expect(a.phase, AgentPhase.ready);
      expect(a.error, isNull);
      expect(a.retryIn, isNull);
      expect(c.reads, greaterThan(paused), reason: 'polling resumes');
      expect(_screen(a), contains('after the drop'));
      expect(_screen(a), isNot(contains('line one')));

      c.setState(const Ready());
      await _wait();
      expect(c.views, 2, reason: 'Ready while ready: no loop');
      a.dispose();
    });

    test('the same text after a drop is drawn again (the drop cleared it)', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      c.setState(const Failed('lost'));
      await _wait(_fast);
      c.setState(const Ready());
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(_screen(a), contains('line one'));
      expect(_screen(a), contains('line two'));
      a.dispose();
    });

    test('Connecting alone after ready goes reconnecting, Ready brings it back', () async {
      final c = _Panel();
      final a = _make(c);
      await a.start();
      await _wait();
      c.setState(const Connecting());
      await _wait(_fast);
      expect(a.phase, AgentPhase.reconnecting);
      c.setState(const Ready());
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(c.views, 2);
      a.dispose();
    });

    test('repeated drops and returns keep one poller', () async {
      final c = _Panel()..readDelay = const Duration(milliseconds: 30);
      final a = _make(c);
      await a.start();
      for (var i = 0; i < 3; i++) {
        await _wait();
        c.setState(const Failed('lost'));
        await _wait(_fast);
        c.setState(const Ready());
      }
      await _wait(const Duration(milliseconds: 200));
      expect(c.views, 4);
      expect(a.phase, AgentPhase.ready);
      expect(c.maxInFlight, 1);
      a.dispose();
      final n = c.reads;
      await _wait();
      expect(c.reads, n, reason: 'no reads after dispose');
    });

    test('a view() error that is not UnsupportedError reconnects as before', () async {
      final c = _Panel()..viewError = StateError('no such terminal: t1');
      final a = _make(c);
      await a.start();
      expect(a.phase, AgentPhase.reconnecting);
      expect(a.error, contains('no such terminal'));
      expect(a.replaying, isFalse);
      await _wait();
      expect(c.reads, 0, reason: 'no snapshot polling for other errors');
      a.dispose();
    });
  });

  group('a working view (SSH) is unchanged', () {
    test('streams, never reads, sizes from the view', () async {
      final c = _Ssh();
      final a = _make(c);
      await a.start();
      expect(a.phase, AgentPhase.attaching);
      expect(a.replaying, isTrue);
      c.emitView('t1', utf8.encode('streamed\r\n'));
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(a.size, const TermSize(80, 24));
      expect(c.reads, 0);
      a.dispose();
    });

    test('a drop and a return re-attach through attaching, still no reads', () async {
      final c = _Ssh();
      final a = _make(c);
      await a.start();
      c.emitView('t1', utf8.encode('one'));
      await _wait();
      c.setState(const Failed('lost'));
      await _wait(_fast);
      expect(a.phase, AgentPhase.reconnecting);
      c.setState(const Ready());
      await _wait(_fast);
      expect(a.phase, AgentPhase.attaching);
      c.emitView('t1', utf8.encode('two'));
      await _wait();
      expect(a.phase, AgentPhase.ready);
      expect(c.reads, 0);
      a.dispose();
    });
  });

  group('AgentScreen in snapshot mode', () {
    testWidgets('no attaching skeleton; the composer is on and sends', (tester) async {
      final c = _Panel();
      await _open(tester, c);
      expect(c.reads, greaterThan(0));
      expect(find.text('Attaching to claude'), findsNothing);
      final h = tester.ensureSemantics();
      await tester.pump();
      expect(
        find.bySemanticsLabel('Send, unavailable: type a message first'),
        findsOneWidget,
      );
      await tester.enterText(find.byType(TextField), 'hello panel');
      await tester.pump();
      expect(find.bySemanticsLabel('Send'), findsOneWidget);
      await tester.tap(find.bySemanticsLabel('Send'));
      await _frames(tester, 2);
      expect(c.log, contains('send t1 hello panel'));
      expect(
        tester.widget<TextField>(find.byType(TextField)).controller!.text,
        isEmpty,
      );
      h.dispose();
      await _close(tester);
    });

    testWidgets('keeps polling while open and stops when closed', (tester) async {
      final c = _Panel();
      await _open(tester, c);
      final first = c.reads;
      await tester.pump(const Duration(milliseconds: 1600));
      await tester.pump(const Duration(milliseconds: 1600));
      expect(c.reads, greaterThan(first));
      await _close(tester);
      final closed = c.reads;
      await tester.pump(const Duration(seconds: 5));
      expect(c.reads, closed);
    });

    testWidgets('a permission prompt: Approve and Deny send keys', (tester) async {
      final c = _Panel();
      await _open(tester, c, t: 't2');
      expect(find.text('Approve'), findsOneWidget);
      await tester.tap(find.text('Approve'));
      await _frames(tester, 2);
      expect(c.log, contains('keys t2 enter'));
      await tester.tap(find.text('Deny'));
      await _frames(tester, 2);
      expect(c.log, contains('keys t2 esc'));
      await _close(tester);
    });

    testWidgets('Interrupt asks, then sends', (tester) async {
      final c = _Panel();
      await _open(tester, c);
      await tester.tap(find.byTooltip('Interrupt claude'));
      await _frames(tester, 3);
      expect(find.text('Interrupt claude?'), findsOneWidget);
      await tester.tap(find.widgetWithText(TextButton, 'Interrupt'));
      await _frames(tester, 3);
      expect(c.log, contains('interrupt t1'));
      await _close(tester);
    });

    testWidgets('a drop dims and disables; Ready re-enables', (tester) async {
      final c = _Panel();
      await _open(tester, c);
      c.setState(const Failed('connection lost'));
      await _frames(tester, 2);
      expect(find.text('Reconnecting to fake'), findsOneWidget);
      final h = tester.ensureSemantics();
      await tester.pump();
      expect(
        find.bySemanticsLabel(RegExp(r'Send, unavailable: reconnecting')),
        findsOneWidget,
      );
      c.setState(const Ready());
      await _frames(tester, 4);
      expect(find.text('Reconnecting to fake'), findsNothing);
      expect(
        find.bySemanticsLabel('Send, unavailable: type a message first'),
        findsOneWidget,
      );
      expect(c.views, 2);
      h.dispose();
      await _close(tester);
    });
  });
}
