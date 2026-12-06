import 'dart:async';

import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart' hide Icon;
import 'package:mobile_scanner/mobile_scanner.dart';

import '../conn/panel/e2e.dart';
import '../conn/panel/panel_connection.dart';
import '../conn/panel/panel_link.dart';
import '../data/panel_machines_repo.dart';
import '../widgets/hx_icon_compat.dart';
import '../theme/themes.dart';
import '../theme/type.dart';
import '../widgets/hx.dart';
import '../widgets/machine_sheets.dart';

/// What to tell the person about a QR that is not a usable pairing link.
({String title, String hint}) explainScan(String raw, PanelLinkException e) {
  switch (e.error) {
    case PanelLinkError.notPrivate:
      return (
        title: 'This link is not private to your network',
        hint: 'Use Tailscale or Cloudflare on the computer.',
      );
    case PanelLinkError.missingPair:
      return (
        title: 'This QR has no pairing code',
        hint: 'Show a fresh QR on the computer and scan it again.',
      );
    case PanelLinkError.missingFp:
      return (
        title: "This QR has no computer key",
        hint: 'Show a fresh QR on the computer and scan it again.',
      );
    default:
      return (
        title: 'Not a HyperOx pairing QR',
        hint: 'On the computer run h0x --pair, or press Pair phone in HyperOx, '
            'then scan that QR.',
      );
  }
}

/// A long error text cut to what fits a banner.
String _short(String t) => t.length > 120 ? '${t.substring(0, 120)}…' : t;

typedef PanelPairer = Future<PanelPairing> Function(PanelLink link, {required String label});

/// Draws the camera and reports every code it reads; [onDenied] says the
/// camera permission is missing. Tests replace it.
typedef ScanCamera = Widget Function(
  BuildContext context,
  void Function(String raw) onCode,
  VoidCallback onDenied,
);

Widget _liveCamera(BuildContext context, void Function(String) onCode, VoidCallback onDenied) {
  return MobileScanner(
    onDetect: (capture) {
      for (final b in capture.barcodes) {
        onCode(b.rawValue ?? '');
      }
    },
    errorBuilder: (context, error, [child]) {
      if (error.errorCode == MobileScannerErrorCode.permissionDenied) {
        WidgetsBinding.instance.addPostFrameCallback((_) => onDenied());
      }
      return const SizedBox.shrink();
    },
  );
}

Future<PanelPairing> _realPair(PanelLink link, {required String label}) =>
    pairWithPanel(link, label: label);

/// Scan the QR the desktop shows, confirm, pair, save the computer.
class ScanScreen extends ConsumerStatefulWidget {
  const ScanScreen({
    super.key,
    this.camera = _liveCamera,
    this.pair = _realPair,
    this.initialLink,
  });

  /// A pairing link that arrived by deep link: it opens the confirm sheet.
  final String? initialLink;
  final ScanCamera camera;
  final PanelPairer pair;

  @override
  ConsumerState<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends ConsumerState<ScanScreen> {
  ({String title, String hint})? _error;
  bool _denied = false;
  bool _asking = false;
  bool _pairing = false;
  String? _lastRaw;
  int _cameraKey = 0;

  /// The open confirm sheet, if any, and a counter that retires a sheet's
  /// answer when a newer link replaced it.
  ModalRoute<bool>? _sheet;
  int _round = 0;

  @override
  void initState() {
    super.initState();
    final first = widget.initialLink;
    if (first != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) => _onCode(first, decoded: true));
    }
  }

  @override
  void didUpdateWidget(ScanScreen old) {
    super.didUpdateWidget(old);
    final next = widget.initialLink;
    if (next == null || next == old.initialLink) return;
    // A new link while this screen is open (a warm start): drop the old
    // sheet and ask about the new link. Not now: this is a build.
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _round++;
      _closeSheet();
      setState(() {
        _asking = false;
        _lastRaw = null;
      });
      _onCode(next, decoded: true);
    });
  }

  @override
  void dispose() {
    _round++;
    final sheet = _sheet;
    if (sheet != null) scheduleMicrotask(() => _remove(sheet));
    super.dispose();
  }

  void _closeSheet() {
    final sheet = _sheet;
    if (sheet != null) _remove(sheet);
  }

  void _remove(ModalRoute<bool> sheet) {
    final nav = sheet.navigator;
    if (sheet.isActive && nav != null && nav.mounted) nav.removeRoute(sheet);
    if (_sheet == sheet) _sheet = null;
  }

  /// A pairing link from the clipboard goes the same way as a scanned QR.
  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    if (!mounted) return;
    _lastRaw = null;
    _onCode(data?.text ?? '');
  }

  void _onCode(String raw, {bool decoded = false}) {
    if (_asking || _pairing || raw == _lastRaw || !mounted) return;
    _lastRaw = raw;
    final PanelLink link;
    try {
      // A deep link's `link` is already decoded once by the router: parse it
      // as a panel link only, so a nested hyperox:// layer is refused.
      link = decoded ? parsePanelLink(raw) : parseAppLink(raw);
    } on PanelLinkException catch (e) {
      setState(() => _error = explainScan(raw, e));
      return;
    }
    unawaited(_confirm(link));
  }

  Future<void> _confirm(PanelLink link) async {
    setState(() {
      _asking = true;
      _error = null;
    });
    final c = context.hx.colors;
    final round = ++_round;
    final uri = Uri.parse(link.baseUrl);
    final keyChanged = ref
        .read(panelMachinesProvider)
        .any((m) => m.baseUrl == link.baseUrl && m.fp != link.fp);
    final updates = ref
        .read(panelMachinesProvider)
        .where((m) => m.fp == link.fp && m.baseUrl != link.baseUrl)
        .map((m) => Uri.parse(m.baseUrl).host)
        .firstOrNull;
    final agreed = await showModalBottomSheet<bool>(
      context: context,
      backgroundColor: c.popover,
      isScrollControlled: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
      ),
      builder: (ctx) {
        _sheet = ModalRoute.of<bool>(ctx);
        return PanelPairSheet(
          address: uri.host,
          port: uri.hasPort ? uri.port : null,
          notTailscale: !uri.host.toLowerCase().endsWith('.ts.net'),
          keyChanged: keyChanged,
          updatesHost: updates,
          fingerprint: link.fp,
          onPair: () => Navigator.pop(ctx, true),
          onCancel: () => Navigator.pop(ctx, false),
        );
      },
    );
    // A newer link replaced this sheet, or the screen is gone: not our answer.
    if (!mounted || round != _round) return;
    _sheet = null;
    if (agreed != true) {
      setState(() {
        _asking = false;
        _lastRaw = null;
      });
      return;
    }
    await _pair(link);
  }

  Future<void> _pair(PanelLink link) async {
    setState(() {
      _asking = false;
      _pairing = true;
    });
    final repo = ref.read(panelMachinesProvider.notifier);
    final saved = ref.read(panelMachinesProvider);
    try {
      final p = await widget.pair(link, label: 'HyperOx phone');
      // Scanning a computer that is already here (same address, or the same
      // computer key at a new address) replaces its old pairing, keeping the
      // id of the same-key row; only after the new one is saved.
      final old = saved.where((m) => m.baseUrl == link.baseUrl || m.fp == link.fp).toList();
      final same = old.where((m) => m.fp == link.fp).toList();
      try {
        await repo.replace(
          [for (final o in old) o.id],
          PanelMachine(
            id: same.isNotEmpty ? same.first.id : 'p${DateTime.now().microsecondsSinceEpoch}',
            name: Uri.parse(link.baseUrl).host,
            baseUrl: link.baseUrl,
            fp: link.fp,
            label: p.device,
          ),
          p.secrets,
        );
      } catch (_) {
        _fail(
          'Could not save the pairing',
          'This phone could not store the pairing safely. Any earlier pairing was kept. Try again.',
        );
        return;
      }
      if (mounted) context.go('/');
    } on PanelFingerprintMismatch {
      _fail(
        'The computer key does not match',
        'The QR and the computer disagree about its key, so nothing was paired. '
            'Show a fresh QR on the computer.',
      );
    } on PanelPairException catch (e) {
      _fail('The computer refused to pair', '${e.message}. Show a fresh QR on the computer.');
    } catch (e) {
      _fail('Could not reach the computer', 'Check that HyperOx is running on the computer and this phone can reach it. (${_short('$e')})');
    }
  }

  void _fail(String title, String hint) {
    if (!mounted) return;
    setState(() {
      _pairing = false;
      _lastRaw = null;
      _error = (title: title, hint: hint);
    });
  }

  @override
  Widget build(BuildContext context) {
    final c = context.hx.colors;
    final Widget body;
    if (_pairing) {
      body = Center(
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            ),
            const SizedBox(width: 12),
            Text('Pairing…', style: HxType.bodyLg),
          ],
        ),
      );
    } else if (_denied) {
      body = Padding(
        padding: const EdgeInsets.all(24),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Camera access is off', style: HxType.titleSm, textAlign: TextAlign.center),
            const SizedBox(height: 8),
            Text(
              'HyperOx needs the camera only to read the QR on your computer. '
              'Allow it in your phone settings, then try again.',
              style: HxType.body.copyWith(color: c.muted),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 20),
            HxButton(
              label: 'Try again',
              kind: HxButtonKind.primary,
              onPressed: () => setState(() {
                _denied = false;
                _cameraKey++;
              }),
            ),
          ],
        ),
      );
    } else {
      body = ClipRRect(
        borderRadius: BorderRadius.circular(16),
        child: KeyedSubtree(
          key: ValueKey(_cameraKey),
          child: widget.camera(context, _onCode, () {
            if (mounted && !_denied) setState(() => _denied = true);
          }),
        ),
      );
    }
    return Scaffold(
      backgroundColor: c.screen,
      body: SafeArea(
        child: Column(
          children: [
            ConstrainedBox(
              constraints: const BoxConstraints(minHeight: 64),
              child: Row(
                children: [
                  const SizedBox(width: 4),
                  SizedBox(
                    width: 48,
                    height: 48,
                    child: IconButton(
                      tooltip: 'Back',
                      icon: const Icon(Icons.arrow_back),
                      onPressed: () => context.canPop() ? context.pop() : context.go('/machines'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Semantics(
                    header: true,
                    child: Text('Scan QR from computer', style: HxType.title),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: HxBannerSlot(
                child: _error == null
                    ? null
                    : HxBanner(title: _error!.title, message: _error!.hint),
              ),
            ),
            Expanded(
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                child: body,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 0),
              child: HxButton(
                label: 'Paste link',
                kind: HxButtonKind.secondary,
                onPressed: _paste,
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 20),
              child: Text(
                'On the computer run h0x --pair, or press Pair phone in HyperOx, '
                'and point the camera at the QR. It works over Tailscale, '
                'Cloudflare or your own network.',
                style: HxType.caption.copyWith(color: c.muted),
                textAlign: TextAlign.center,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
