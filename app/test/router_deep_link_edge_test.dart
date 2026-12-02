import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/router.dart';

// EP-M6: `hyperox://pair?link=...` goes to /machines/scan?link=... (the
// scan screen asks to confirm). Flutter may hand the router the full URI or
// only its path and query.

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _good = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';
final _enc = Uri.encodeComponent(_good);

/// The `link` the scan screen gets for [location], or null when there is no
/// deep-link redirect.
String? _linkFor(String location) {
  final t = deepLinkTarget(Uri.parse(location));
  if (t == null) return null;
  final u = Uri.parse(t);
  expect(u.path, '/machines/scan', reason: location);
  return u.queryParameters['link'];
}

/// Runs the router's top-level redirect the way go_router does (again on
/// every new location) and returns where the person lands.
String _land(String location, {bool account = true, bool signedIn = false, int ssh = 0}) {
  var uri = Uri.parse(location);
  for (var i = 0; i < 5; i++) {
    final next = deepLinkTarget(uri) ??
        redirectFor(location: uri.path, signedIn: signedIn, sshMachines: ssh, accountMode: account);
    if (next == null) return uri.toString();
    uri = Uri.parse(next);
  }
  fail('redirect loop from $location');
}

void main() {
  group('deepLinkTarget (AC2, AC3)', () {
    test('the full hyperox URI goes to the scan screen with the link decoded once', () {
      expect(_linkFor('hyperox://pair?link=$_enc'), _good);
      expect(_linkFor('hyperox://pair/?link=$_enc'), _good);
    });

    test('edge: the path-only forms Flutter may deliver go there too', () {
      for (final loc in ['/?link=$_enc', '?link=$_enc', '/pair?link=$_enc']) {
        expect(_linkFor(loc), _good, reason: loc);
      }
    });

    test('edge: an upper-case scheme and host still go there', () {
      expect(_linkFor('HYPEROX://PAIR?link=$_enc'), _good);
    });

    test('edge: a missing or empty link is no deep link', () {
      for (final loc in [
        '/',
        '',
        '/?link=',
        '/?link',
        '/?other=$_enc',
        'hyperox://pair',
        'hyperox://pair?link=',
      ]) {
        expect(deepLinkTarget(Uri.parse(loc)), isNull, reason: loc);
      }
    });

    test('edge: a wrong host or another scheme is no deep link', () {
      for (final loc in [
        'hyperox://evil?link=$_enc',
        'hyperox://evil/pair?link=$_enc',
        'hyperoxx://pair?link=$_enc',
        'https://pc.tail1234.ts.net/?link=$_enc',
        'http://10.0.0.1:8377/pair?link=$_enc',
      ]) {
        expect(deepLinkTarget(Uri.parse(loc)), isNull, reason: loc);
      }
    });

    test('edge: a link query on any other screen is left alone, the scan screen does not loop', () {
      for (final loc in [
        '/machines?link=$_enc',
        '/sessions?link=$_enc',
        '/sign-in?link=$_enc',
        '/machines/scan?link=$_enc',
        '/pair/x?link=$_enc',
      ]) {
        expect(deepLinkTarget(Uri.parse(loc)), isNull, reason: loc);
      }
    });

    test('edge: characters that matter in a query survive the redirect unchanged', () {
      for (final inner in [
        _good,
        'https://pc.ts.net/#pair=a+b&fp=c%2Fd',
        'https://pc.ts.net/#pair=a b&fp=x=y',
        'http://[fd00::1]:8377/#pair=A&fp=B',
        'https://pc.ts.net/#pair=${'A' * 4000}&fp=B',
      ]) {
        expect(_linkFor('/?link=${Uri.encodeComponent(inner)}'), inner, reason: inner);
        expect(_linkFor('hyperox://pair?link=${Uri.encodeComponent(inner)}'), inner, reason: inner);
      }
    });

    test('edge: a double-encoded link is decoded once and then refused by the parser', () {
      final twice = Uri.encodeComponent(_enc);
      final link = _linkFor('hyperox://pair?link=$twice');
      expect(link, _enc);
      expect(() => parseAppLink(link!), throwsA(isA<PanelLinkException>()));
    });

    test('edge: a hyperox link nested in a deep link is decoded once only, so refused', () {
      final nested = Uri.encodeComponent('hyperox://pair?link=$_enc');
      for (final loc in ['hyperox://pair?link=$nested', '/?link=$nested']) {
        final link = _linkFor(loc);
        expect(link, isNotNull, reason: loc);
        // The scan screen parses a deep link's inner link with parsePanelLink
        // only (EP-M2/M6 fix round 1), so no second hyperox:// unwrap happens
        // and the nested link is refused (AC2: decoded once).
        expect(() => parsePanelLink(link!), throwsA(isA<PanelLinkException>()), reason: loc);
      }
    });

    test('edge: a duplicated link parameter: the scan screen parses the same one a paste would', () {
      final other = Uri.encodeComponent('https://other.tail1234.ts.net/#pair=B&fp=OTHER');
      final raw = 'hyperox://pair?link=$_enc&link=$other';
      final routed = parseAppLink(_linkFor(raw)!);
      final pasted = parseAppLink(raw);
      expect((routed.baseUrl, routed.fp), (pasted.baseUrl, pasted.fp));
    });

    test('edge: a malformed UTF-8 query never throws out of the redirect', () {
      for (final loc in [
        '/?link=%FF',
        'hyperox://pair?link=%FF',
        '/machines?x=%FF',
        '/?link=%C3%28',
      ]) {
        expect(() => deepLinkTarget(Uri.parse(loc)), returnsNormally, reason: loc);
      }
    });
  });

  group('deep link and the sign-in redirect (AC3, AC4)', () {
    test('edge: signed out in account mode, the link reaches the scan screen, not sign-in', () {
      for (final loc in ['hyperox://pair?link=$_enc', '/?link=$_enc', '?link=$_enc']) {
        final at = Uri.parse(_land(loc));
        expect(at.path, '/machines/scan', reason: loc);
        expect(at.queryParameters['link'], _good, reason: loc);
      }
    });

    test('edge: signed in, with SSH machines, or in the SSH-only build the link is kept', () {
      for (final at in [
        _land('/?link=$_enc', signedIn: true),
        _land('/?link=$_enc', ssh: 2),
        _land('/?link=$_enc', account: false),
        _land('hyperox://pair?link=$_enc', account: false, ssh: 1),
      ]) {
        expect(Uri.parse(at).path, '/machines/scan');
        expect(Uri.parse(at).queryParameters['link'], _good);
      }
    });

    test('edge: without a link the old redirects are unchanged', () {
      expect(_land('/'), '/sign-in');
      expect(_land('/', signedIn: true), '/sessions');
      expect(_land('/', account: false), '/machines');
      expect(_land('/?link='), '/sign-in');
      expect(_land('/machines/scan'), '/machines/scan');
    });
  });
}
