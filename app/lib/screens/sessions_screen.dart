import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart' hide Icon;

import '../conn/machine_connection.dart';
import '../router.dart' show agentRoute;
import '../state/inbox.dart';
import '../theme/themes.dart';
import '../theme/type.dart';
import '../widgets/app_shell.dart';
import '../widgets/hx.dart';
import '../widgets/hx_bits.dart';
import '../widgets/hx_refresh.dart';
import '../widgets/hx_transitions.dart';
import 'inbox_screen.dart';

/// The phone as a remote: every session on every paired machine, the ones
/// that need the person first. Same data and rows as the Inbox.
class SessionsScreen extends ConsumerStatefulWidget {
  const SessionsScreen({super.key});

  @override
  ConsumerState<SessionsScreen> createState() => _SessionsScreenState();
}

class _SessionsScreenState extends ConsumerState<SessionsScreen> {
  /// Rows whose approve/deny is on its way: a second tap is ignored.
  final _busy = <String>{};

  /// The empty-state Scan QR code button: a quick double tap opens it once.
  final _scanOpener = ScanOpener();

  void _open(BuildContext context, InboxItem item) {
    ref.read(inboxProvider).markRead(item);
    context.push(
      agentRoute(item.machine.id, item.session.terminal),
      extra: HxRowRegistry.originOf(item.key, radius: 18, color: context.hx.colors.card),
    );
  }

  Future<void> _answer(BuildContext context, InboxItem item, bool approve) async {
    final inbox = ref.read(inboxProvider);
    final conn = inbox.connectionFor(item.machine.id);
    if (conn == null || !_busy.add(item.key)) return;
    setState(() {});
    final Reply r;
    try {
      r = approve
          ? await conn.approve(item.session.terminal)
          : await conn.deny(item.session.terminal);
    } finally {
      _busy.remove(item.key);
      if (mounted) setState(() {});
    }
    if (context.mounted && r is! Done) showHxSnack(context, replyText(r));
    unawaited(inbox.refresh());
  }

  @override
  Widget build(BuildContext context) {
    final controller = ref.watch(inboxProvider);
    return ScreenBody(
      body: ValueListenableBuilder<InboxState>(
        valueListenable: controller.value,
        builder: (context, state, _) {
          final c = context.hx.colors;
          final needs = state.needsYou;
          final subtitle = state.machines.isEmpty
              ? null
              : state.loading
                  ? 'syncing…'
                  : state.allOffline
                      ? 'all machines offline'
                      : '$needs need you';
          final children = <Widget>[];
          if (state.loading) {
            children.add(const Padding(
              padding: EdgeInsets.all(32),
              child: Center(child: CircularProgressIndicator()),
            ));
          } else {
            // AgentGroup order puts needs-you first.
            for (final g in AgentGroup.values) {
              final items = state.group(g, '');
              if (items.isEmpty) continue;
              children.add(SectionLabel(groupWord(g), count: items.length, dot: groupColor(c, g)));
              for (final i in items) {
                children.add(AgentRow(
                  key: ValueKey('session-${i.key}'),
                  item: i,
                  busy: _busy.contains(i.key),
                  onOpen: () => _open(context, i),
                  onAnswer: (approve) => _answer(context, i, approve),
                  onPin: () => controller.togglePin(i.key),
                  onMarkRead: () => controller.markRead(i),
                ));
              }
            }
            if (children.isEmpty) {
              final online = state.machines.any((m) => !m.offline);
              children.add(_Empty(
                canStart: online,
                canScan: state.machines.isEmpty,
                onStart: () => context.go('/spaces'),
                onScan: () => _scanOpener.open(context),
              ));
            }
          }
          return Column(
            children: [
              ScreenHeader(
                title: 'Sessions',
                subtitle: subtitle,
                actions: const [ScanQrAction()],
              ),
              Expanded(
                child: HxRefresh(
                  onRefresh: controller.refresh,
                  child: ListView(padding: const EdgeInsets.only(bottom: 16), children: children),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _Empty extends StatelessWidget {
  const _Empty({required this.canStart, required this.canScan, required this.onStart, required this.onScan});
  final bool canStart;
  final bool canScan;
  final VoidCallback onStart;
  final VoidCallback onScan;

  @override
  Widget build(BuildContext context) {
    final c = context.hx.colors;
    return Padding(
      padding: const EdgeInsets.all(32),
      child: Column(
        children: [
          Text(
            'No sessions yet — on the computer run `h0x --pair` or start an agent',
            textAlign: TextAlign.center,
            style: HxType.body.copyWith(color: c.muted),
          ),
          if (canScan) ...[
            const SizedBox(height: 20),
            HxButton(
              key: const ValueKey('scan-qr-empty'),
              label: 'Scan QR code',
              icon: Icons.qr_code_scanner,
              kind: HxButtonKind.primary,
              onPressed: onScan,
            ),
          ],
          if (canStart) ...[
            const SizedBox(height: 20),
            HxButton(
              label: 'Start agent',
              icon: Icons.add,
              kind: HxButtonKind.primary,
              onPressed: onStart,
            ),
          ],
        ],
      ),
    );
  }
}
