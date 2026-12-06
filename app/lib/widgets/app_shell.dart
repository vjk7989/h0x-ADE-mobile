import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart' hide Icon;

import 'hx_icon_compat.dart';
import '../theme/themes.dart';
import '../theme/type.dart';

/// The six destinations, in the same order everywhere (tokens section 14).
enum NavDest {
  sessions('Sessions', '/sessions', Icons.terminal),
  inbox('Inbox', '/inbox', Icons.inbox_outlined),
  machines('Machines', '/machines', Icons.computer_outlined),
  spaces('Spaces', '/spaces', Icons.dashboard_outlined),
  todo('To-do', '/todo', Icons.checklist),
  settings('Settings', '/settings', Icons.settings_outlined);

  const NavDest(this.label, this.path, this.icon);
  final String label;
  final String path;
  final IconData icon;
}

/// Width from which the bottom bar becomes a rail (tokens section 6).
const kRailBreakpoint = 600.0;

/// A screen's body on the app background. The navigation (bottom bar or
/// rail) comes from the router's shell route, not from here.
class ScreenBody extends StatelessWidget {
  const ScreenBody({super.key, required this.body});

  final Widget body;

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: context.hx.colors.screen,
        body: SafeArea(bottom: false, child: body),
      );
}

/// A screen title block: title, a mono sub-line, and trailing actions.
class ScreenHeader extends StatelessWidget {
  const ScreenHeader({super.key, required this.title, this.subtitle, this.actions = const []});

  final String title;
  final String? subtitle;
  final List<Widget> actions;

  @override
  Widget build(BuildContext context) {
    final c = context.hx.colors;
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 8, 4, 8),
      child: ConstrainedBox(
        constraints: const BoxConstraints(minHeight: 48),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Semantics(header: true, child: Text(title, style: HxType.title)),
                  if (subtitle != null)
                    Text(subtitle!, style: HxType.mono.copyWith(color: c.muted)),
                ],
              ),
            ),
            ...actions,
          ],
        ),
      ),
    );
  }
}

/// A 48 x 48 icon button with a screen-reader label.
class HxIconButton extends StatelessWidget {
  const HxIconButton({super.key, required this.icon, required this.label, required this.onPressed});

  final IconData icon;
  final String label;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) => IconButton(
        icon: Icon(icon, size: 22),
        tooltip: label,
        constraints: const BoxConstraints(minWidth: 48, minHeight: 48),
        onPressed: onPressed,
      );
}

/// Opens the scan screen once per button: a second tap while that button's
/// scan screen is open (a quick double tap) is ignored. Each button keeps its
/// own opener, so nothing is shared between screens.
class ScanOpener {
  bool _open = false;

  Future<void> open(BuildContext context) async {
    if (_open) return;
    _open = true;
    try {
      await context.push('/machines/scan');
    } finally {
      _open = false;
    }
  }
}

/// The small scan-QR icon at the top right of the main screens: opens the
/// scan screen (the same route Add machine uses).
class ScanQrAction extends StatefulWidget {
  const ScanQrAction({super.key});

  @override
  State<ScanQrAction> createState() => _ScanQrActionState();
}

class _ScanQrActionState extends State<ScanQrAction> {
  final _opener = ScanOpener();

  @override
  Widget build(BuildContext context) => HxIconButton(
        key: const ValueKey('scan-qr-action'),
        icon: Icons.qr_code_scanner,
        label: 'Scan QR code',
        onPressed: () => _opener.open(context),
      );
}
