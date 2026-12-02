import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/app.dart';
import 'package:hyperox/router.dart';
import 'package:hyperox/session_state.dart';
import 'package:hyperox/theme/theme_controller.dart';
import 'package:shared_preferences/shared_preferences.dart';

String? go(
  String location, {
  bool signedIn = false,
  int ssh = 0,
  bool account = true,
}) => redirectFor(
  location: location,
  signedIn: signedIn,
  sshMachines: ssh,
  accountMode: account,
);

void main() {
  group('redirectFor, SSH-only build', () {
    test('the first run goes to Machines; there is no sign-in screen', () {
      expect(go('/', account: false), '/machines');
      expect(go('/sign-in', account: false), '/machines');
      expect(go('/machines', account: false), isNull);
      expect(go('/machines/add', account: false), isNull);
      expect(go('/inbox', account: false), isNull);
    });

    test('SSH machines go to Sessions', () {
      expect(go('/', ssh: 1, account: false), '/sessions');
      expect(go('/sign-in', ssh: 1, account: false), '/sessions');
    });
  });

  group('redirectFor, account mode', () {
    test('no account and no SSH machine goes to sign-in', () {
      expect(go('/'), '/sign-in');
      expect(go('/inbox'), '/sign-in');
      expect(go('/machines'), '/sign-in');
      expect(go('/settings'), '/sign-in');
    });

    test('sign-in and Add machine stay open without an account', () {
      expect(go('/sign-in'), isNull);
      expect(go('/machines/add'), isNull);
      expect(go('/machines/scan'), isNull);
      expect(go('/settings/theme'), isNull);
    });

    test('SSH machines only go to Sessions', () {
      expect(go('/', ssh: 1), '/sessions');
      expect(go('/sign-in', ssh: 2), '/sessions');
      expect(go('/inbox', ssh: 1), isNull);
      expect(go('/machines', ssh: 1), isNull);
    });

    test('a signed-in user goes to Sessions', () {
      expect(go('/', signedIn: true), '/sessions');
      expect(go('/sign-in', signedIn: true), '/sessions');
      expect(go('/spaces', signedIn: true), isNull);
    });
  });

  Future<String> pumpAt(
    WidgetTester tester, {
    required bool signedIn,
    required int ssh,
  }) async {
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();
    final container = ProviderContainer(
      overrides: [
        sharedPrefsProvider.overrideWithValue(prefs),
        signedInProvider.overrideWithValue(signedIn),
        sshMachineCountProvider.overrideWithValue(ssh),
      ],
    );
    addTearDown(container.dispose);
    await tester.pumpWidget(
      UncontrolledProviderScope(
        container: container,
        child: const HyperOxApp(),
      ),
    );
    await tester.pumpAndSettle();
    return container
        .read(routerProvider)
        .routerDelegate
        .currentConfiguration
        .uri
        .path;
  }

  testWidgets('a new user lands on Machines, not sign-in', (tester) async {
    expect(await pumpAt(tester, signedIn: false, ssh: 0), '/machines');
  });

  testWidgets('a user with SSH machines only lands on Sessions', (
    tester,
  ) async {
    expect(await pumpAt(tester, signedIn: false, ssh: 1), '/sessions');
  });
}
