import 'dart:async';
import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/machine_connection.dart';
import 'package:hyperox/state/agent_session.dart';

import 'support/fake_connection.dart';

/// A panel-like connection: no live view, only the screen text.
class _NoView extends FakeConnection {
  String text = 'line one\nline two';
  int views = 0;
  int reads = 0;
  bool readFails = false;
  final states = StreamController<ConnState>.broadcast(sync: true);

  @override
  Stream<ConnState> get state => states.stream;

  @override
  Future<TermView> view(String terminal, {int history = 5000}) {
    views++;
    return Future.error(UnsupportedError('the panel has no live terminal view'));
  }

  @override
  Future<String> read(String terminal, {int lines = 50}) async {
    reads++;
    if (readFails) throw StateError('read failed');
    return text;
  }
}

const _tick = Duration(milliseconds: 60);
const _fast = Duration(milliseconds: 20);

AgentController _make(FakeConnection c) => AgentController(c, 't1', snapshotEvery: _fast);

String _screen(AgentController a) => a.terminal.buffer.getText();

void main() {
  test('no live view: ready, shows the screen text, composer sends', () async {
    final c = _NoView();
    final a = _make(c);
    await a.start();
    expect(a.phase, AgentPhase.ready);
    expect(a.replaying, isFalse);
    expect(a.error, isNull);
    await Future<void>.delayed(_tick);
    expect(_screen(a), contains('line one'));
    expect(_screen(a), contains('line two'));
    await a.send('hi');
    expect(c.log, contains('send t1 hi'));
    a.dispose();
  });

  test('changed text redraws the terminal', () async {
    final c = _NoView();
    final a = _make(c);
    await a.start();
    await Future<void>.delayed(_tick);
    c.text = 'fresh';
    await Future<void>.delayed(_tick);
    expect(_screen(a), contains('fresh'));
    expect(_screen(a), isNot(contains('line one')));
    a.dispose();
  });

  test('a failed read keeps the last text and the phase', () async {
    final c = _NoView();
    final a = _make(c);
    await a.start();
    await Future<void>.delayed(_tick);
    c.readFails = true;
    await Future<void>.delayed(_tick);
    expect(a.phase, AgentPhase.ready);
    expect(_screen(a), contains('line one'));
    a.dispose();
  });

  test('Ready events do not re-attach in a loop', () async {
    final c = _NoView();
    final a = _make(c);
    await a.start();
    c.states.add(const Ready());
    c.states.add(const Ready());
    await Future<void>.delayed(_tick);
    expect(c.views, 1);
    expect(a.phase, AgentPhase.ready);
    a.dispose();
  });

  test('dispose stops polling', () async {
    final c = _NoView();
    final a = _make(c);
    await a.start();
    await Future<void>.delayed(_tick);
    a.dispose();
    final n = c.reads;
    await Future<void>.delayed(_tick);
    expect(c.reads, n);
  });

  test('a working view still streams, with no reads', () async {
    final c = FakeConnection();
    final a = AgentController(c, 't1', snapshotEvery: _fast);
    await a.start();
    c.emitView('t1', utf8.encode('streamed'));
    await Future<void>.delayed(_tick);
    expect(a.phase, AgentPhase.ready);
    a.dispose();
  });
}
