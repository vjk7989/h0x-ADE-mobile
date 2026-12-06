import 'dart:convert';

import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../conn/panel/panel_link.dart' show isPrivateIp;
import '../state/ssh.dart';
import '../theme/theme_controller.dart';

/// One computer paired by scanning the desktop panel QR. The session token and
/// the device key live in the secret store, never here.
class PanelMachine {
  const PanelMachine({
    required this.id,
    required this.name,
    required this.baseUrl,
    required this.fp,
    this.label = '',
  });

  final String id;
  final String name;

  /// `https://host[:port]`, or `http://ip:port` for a private IP literal.
  final String baseUrl;

  /// Fingerprint of the panel's certificate key, from the QR.
  final String fp;
  final String label;

  PanelMachine copyWith({String? name}) =>
      PanelMachine(id: id, name: name ?? this.name, baseUrl: baseUrl, fp: fp, label: label);

  Map<String, Object?> toJson() => {
    'id': id,
    'name': name,
    'baseUrl': baseUrl,
    'fp': fp,
    if (label.isNotEmpty) 'label': label,
  };

  factory PanelMachine.fromJson(Map<String, Object?> j) {
    final url = j['baseUrl']! as String;
    if (!url.startsWith('https://') &&
        !(url.startsWith('http://') && isPrivateIp(Uri.parse(url).host))) {
      throw const FormatException('https or private http only');
    }
    return PanelMachine(
      id: j['id']! as String,
      name: j['name']! as String,
      baseUrl: url,
      fp: j['fp']! as String,
      label: j['label'] is String ? j['label']! as String : '',
    );
  }
}

/// The secrets of one panel machine: the 30-day session token and the device
/// private key (both base64 or opaque strings).
class PanelSecrets {
  const PanelSecrets({required this.token, required this.deviceKey});
  final String token;
  final String deviceKey;
}

const _kPanelMachines = 'panel.machines';
String _tokenKey(String id) => 'hyperox.panel.$id.token.v1';
String _deviceKeyKey(String id) => 'hyperox.panel.$id.key.v1';

class PanelMachinesController extends Notifier<List<PanelMachine>> {
  @override
  List<PanelMachine> build() {
    final raw = ref.watch(sharedPrefsProvider).getString(_kPanelMachines);
    if (raw == null) return const [];
    final Object? decoded;
    try {
      decoded = jsonDecode(raw);
    } catch (_) {
      return const [];
    }
    if (decoded is! List<Object?>) return const [];
    final out = <PanelMachine>[];
    for (final m in decoded) {
      try {
        out.add(PanelMachine.fromJson(m! as Map<String, Object?>));
      } catch (_) {}
    }
    return out;
  }

  Future<void> _tail = Future.value();

  /// Runs [job] after every earlier add/remove has finished.
  Future<T> _serial<T>(Future<T> Function() job) {
    final run = _tail.then((_) => job());
    _tail = run.then((_) {}, onError: (Object _) {});
    return run;
  }

  /// Saves the secrets first, then the machine. False when the same panel
  /// (base URL) is paired or the id is taken; nothing is written then. If a
  /// write fails part-way, the secrets already written are deleted again.
  Future<bool> add(PanelMachine m, PanelSecrets secrets) => _serial(() async {
    if (state.any((o) => o.baseUrl == m.baseUrl || o.id == m.id)) return false;
    final store = ref.read(secretStoreProvider);
    final before = state;
    try {
      await store.write(_tokenKey(m.id), secrets.token);
      await store.write(_deviceKeyKey(m.id), secrets.deviceKey);
      state = [...state, m];
      await _save();
    } catch (_) {
      state = before;
      await _deleteSecrets(m.id).catchError((Object _) {});
      rethrow;
    }
    return true;
  });

  /// Saves [m] with its secrets, and only after that succeeds drops [oldIds]
  /// (an earlier pairing of the same computer) and their secrets. If the save
  /// fails, the old pairings are untouched. When [m] reuses an old id it keeps
  /// its own list position and its old secrets are written back on failure;
  /// otherwise [m] takes the position of the first old pairing.
  Future<void> replace(List<String> oldIds, PanelMachine m, PanelSecrets secrets) =>
      _serial(() async {
        final store = ref.read(secretStoreProvider);
        final before = state;
        final reuse = oldIds.contains(m.id) && state.any((o) => o.id == m.id);
        String? oldToken;
        String? oldKey;
        if (reuse) {
          oldToken = await store.read(_tokenKey(m.id));
          oldKey = await store.read(_deviceKeyKey(m.id));
        }
        try {
          await store.write(_tokenKey(m.id), secrets.token);
          await store.write(_deviceKeyKey(m.id), secrets.deviceKey);
          final List<PanelMachine> kept;
          if (reuse) {
            kept = [
              for (final o in state)
                if (o.id == m.id) m else if (!oldIds.contains(o.id)) o,
            ];
          } else {
            final at = state.indexWhere((o) => oldIds.contains(o.id));
            kept = [for (final o in state) if (!oldIds.contains(o.id)) o];
            kept.insert(at < 0 ? kept.length : at, m);
          }
          state = kept;
          await _save();
        } catch (_) {
          state = before;
          if (!reuse) {
            await _deleteSecrets(m.id).catchError((Object _) {});
          } else {
            for (final (key, old) in [(_tokenKey(m.id), oldToken), (_deviceKeyKey(m.id), oldKey)]) {
              try {
                if (old == null) {
                  await store.delete(key);
                } else {
                  await store.write(key, old);
                }
              } catch (_) {}
            }
          }
          rethrow;
        }
        for (final id in oldIds) {
          if (id != m.id) await _deleteSecrets(id).catchError((Object _) {});
        }
      });

  Future<void> rename(String id, String name) async {
    final n = name.trim();
    if (n.isEmpty || n.length > 64) throw ArgumentError('Name must be 1 to 64 characters');
    state = [for (final m in state) m.id == id ? m.copyWith(name: n) : m];
    await _save();
  }

  /// Removes the machine and its secrets. The metadata is dropped even when a
  /// secret delete fails; the first such error is rethrown afterwards.
  Future<void> remove(String id) => _serial(() async {
    Object? failure;
    try {
      await _deleteSecrets(id);
    } catch (e) {
      failure = e;
    }
    state = [for (final m in state) if (m.id != id) m];
    await _save();
    if (failure != null) throw failure;
  });

  /// Attempts both deletes; rethrows the first error after both ran.
  Future<void> _deleteSecrets(String id) async {
    final store = ref.read(secretStoreProvider);
    Object? first;
    for (final key in [_tokenKey(id), _deviceKeyKey(id)]) {
      try {
        await store.delete(key);
      } catch (e) {
        first ??= e;
      }
    }
    if (first != null) throw first;
  }

  /// The secrets, or null when storage definitively has none. A read error is
  /// retried once, then thrown: it must never look like "no secrets", and
  /// nothing is written on that path.
  Future<PanelSecrets?> secrets(String id) async {
    final store = ref.read(secretStoreProvider);
    Future<String?> read(String key) async {
      try {
        return await store.read(key);
      } catch (_) {
        try {
          return await store.read(key);
        } catch (e) {
          throw StateError('cannot read the pairing secrets: $e; try again');
        }
      }
    }

    final token = await read(_tokenKey(id));
    final key = await read(_deviceKeyKey(id));
    if (token == null || key == null) return null;
    return PanelSecrets(token: token, deviceKey: key);
  }

  Future<void> _save() => ref
      .read(sharedPrefsProvider)
      .setString(_kPanelMachines, jsonEncode([for (final m in state) m.toJson()]));
}

final panelMachinesProvider =
    NotifierProvider<PanelMachinesController, List<PanelMachine>>(PanelMachinesController.new);
