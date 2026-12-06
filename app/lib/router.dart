import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';

import 'config.dart';
import 'screens/add_machine_screen.dart';
import 'screens/agent_screen.dart';
import 'screens/inbox_screen.dart';
import 'screens/machines_screen.dart';
import 'screens/scan_screen.dart';
import 'screens/sessions_screen.dart';
import 'screens/settings_screen.dart';
import 'screens/sign_in_screen.dart';
import 'screens/theme_picker_screen.dart';
import 'screens/spaces_screen.dart';
import 'screens/todo_screen.dart';
import 'session_state.dart';
import 'widgets/hx_transitions.dart';
import 'widgets/nav_shell.dart';

/// Where a user goes, given who they are. Returns null to stay.
///
/// - SSH-only build (`accountMode` off, tokens section 15): there is no
///   sign-in screen. The first run goes straight to Machines (empty, with
///   Add machine); a user with SSH machines goes to Sessions; `/sign-in`
///   leads to Machines.
/// - account mode: not signed in and no SSH machine goes to sign-in (only
///   sign-in, Add machine and the theme picker are open to them); an account
///   or at least one SSH machine goes to Sessions.
String? redirectFor({
  required String location,
  required bool signedIn,
  required int sshMachines,
  bool accountMode = kAccountMode,
}) {
  final known = signedIn || sshMachines > 0;
  if (!accountMode) {
    if (location == '/') return known ? '/sessions' : '/machines';
    if (location == '/sign-in') return known ? '/sessions' : '/machines';
    return null;
  }
  if (location == '/') return known ? '/sessions' : '/sign-in';
  if (known) return location == '/sign-in' ? '/sessions' : null;
  const open = {'/sign-in', '/machines/add', '/machines/scan', '/settings/theme'};
  return open.contains(location) ? null : '/sign-in';
}

/// Where a `hyperox://pair?link=...` deep link goes: the scan screen, which
/// asks the person to confirm before pairing. Flutter may hand the router the
/// full URI or only its query (the host is not a path), so any `link` query
/// on a hyperox URI or on the root counts. Null for every other location.
String? deepLinkTarget(Uri uri) {
  final String? link;
  try {
    link = uri.queryParameters['link'];
  } on FormatException {
    return null;
  } on ArgumentError {
    return null;
  }
  if (link == null || link.isEmpty) return null;
  final fromApp = uri.scheme == 'hyperox' && uri.host == 'pair';
  final bare = uri.scheme.isEmpty && (uri.path.isEmpty || uri.path == '/' || uri.path == '/pair');
  if (!fromApp && !bare) return null;
  return Uri(path: '/machines/scan', queryParameters: {'link': link}).toString();
}

String? _linkParam(Uri uri) {
  try {
    return uri.queryParameters['link'];
  } on FormatException {
    return null;
  }
}

/// The route of one agent screen. Ids are encoded: a machine id or terminal
/// may hold `/`, `%` or spaces; go_router hands them back decoded.
String agentRoute(String machineId, String terminal) =>
    '/agent/${Uri.encodeComponent(machineId)}/${Uri.encodeComponent(terminal)}';

final routerProvider = Provider<GoRouter>((ref) {
  final refresh = ValueNotifier<int>(0);
  ref.listen<bool>(signedInProvider, (_, _) => refresh.value++);
  ref.listen<int>(sshMachineCountProvider, (_, _) => refresh.value++);
  ref.onDispose(refresh.dispose);
  return GoRouter(
    initialLocation: '/',
    refreshListenable: refresh,
    redirect: (context, state) =>
        deepLinkTarget(state.uri) ??
        redirectFor(
          location: state.uri.path,
          signedIn: ref.read(signedInProvider),
          sshMachines: ref.read(sshMachineCountProvider),
        ),
    routes: [
      GoRoute(path: '/', builder: (_, _) => const SignInScreen()),
      GoRoute(path: '/sign-in', builder: (_, _) => const SignInScreen()),
      // Full-screen routes, outside the navigation.
      GoRoute(
        path: '/machines/add',
        pageBuilder: (_, state) =>
            HxSharedAxisPage(key: state.pageKey, child: const AddMachineScreen()),
      ),
      GoRoute(
        path: '/pair',
        redirect: (_, state) => deepLinkTarget(state.uri) ?? '/machines/scan',
      ),
      GoRoute(
        path: '/machines/scan',
        pageBuilder: (_, state) {
          final link = _linkParam(state.uri);
          // Keyed by the link: a new link arriving while this page is open
          // (a warm start) builds a fresh screen, which asks to confirm.
          return HxSharedAxisPage(
            key: state.pageKey,
            child: ScanScreen(key: ValueKey(link), initialLink: link),
          );
        },
      ),
      GoRoute(
        path: '/settings/theme',
        pageBuilder: (_, state) =>
            HxSharedAxisPage(key: state.pageKey, child: const ThemePickerScreen()),
      ),
      GoRoute(
        path: '/agent/:machine/:terminal',
        pageBuilder: (_, state) {
          final screen = AgentScreen(
            machineId: state.pathParameters['machine']!,
            terminal: state.pathParameters['terminal']!,
          );
          final from = state.extra;
          // From an inbox row the page grows out of the row.
          return from is HxOrigin
              ? HxContainerPage(key: state.pageKey, origin: from, child: screen)
              : HxSharedAxisPage(key: state.pageKey, child: screen);
        },
      ),
      ShellRoute(
        builder: (context, state, child) =>
            NavShell(location: state.uri.path, child: child),
        routes: [
          GoRoute(
            path: '/sessions',
            pageBuilder: (_, _) => const NoTransitionPage(child: SessionsScreen()),
          ),
          GoRoute(
            path: '/inbox',
            pageBuilder: (_, _) => const NoTransitionPage(child: InboxScreen()),
          ),
          GoRoute(
            path: '/machines',
            pageBuilder: (_, _) => const NoTransitionPage(child: MachinesScreen()),
          ),
          GoRoute(
            path: '/spaces',
            pageBuilder: (_, _) => const NoTransitionPage(child: SpacesScreen()),
          ),
          GoRoute(
            path: '/todo',
            pageBuilder: (_, _) => const NoTransitionPage(child: TodoScreen()),
          ),
          GoRoute(
            path: '/settings',
            pageBuilder: (_, _) => const NoTransitionPage(child: SettingsScreen()),
          ),
        ],
      ),
    ],
  );
});
