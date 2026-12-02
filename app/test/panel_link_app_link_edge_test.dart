import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/panel/panel_link.dart';

// EP-M2 / EP-M6: a pasted link and `hyperox://pair?link=<encoded link>` are
// parsed by parseAppLink, which must give the same answer as parsePanelLink.

PanelLinkError? _err(String s) {
  try {
    parseAppLink(s);
  } on PanelLinkException catch (e) {
    return e.error;
  }
  return null;
}

PanelLinkError? _panelErr(String s) {
  try {
    parsePanelLink(s);
  } on PanelLinkException catch (e) {
    return e.error;
  }
  return null;
}

/// True when [s] parses or is refused with a [PanelLinkException]; any other
/// exception escapes and fails the test.
bool _noStrayThrow(String s) {
  try {
    parseAppLink(s);
    return true;
  } on PanelLinkException {
    return true;
  }
}

(String, String, String) _fields(PanelLink l) => (l.baseUrl, l.code, l.fp);

String _wrap(String link) => 'hyperox://pair?link=${Uri.encodeComponent(link)}';

const _fp = 'K60P1hDZnq5EPpMqJhQryh5fqZW0UYRSgn547x8xf_A';
const _good = 'https://pc.tail1234.ts.net:8377/#pair=CODE&fp=$_fp';

void main() {
  group('a pasted panel link (AC1)', () {
    test('valid links give exactly what parsePanelLink gives', () {
      for (final raw in [
        _good,
        'https://quiet-river-1234.trycloudflare.com/#pair=A&fp=B',
        'http://192.168.1.20:8377/#pair=CODE&fp=$_fp',
        'http://[fd00::1]:8377/#pair=CODE&fp=$_fp',
        'https://pc.ts.net/#pair=A&fp=a%2Fb',
      ]) {
        expect(_fields(parseAppLink(raw)), _fields(parsePanelLink(raw)), reason: raw);
      }
    });

    test('edge: whitespace and newlines around the link are ignored', () {
      for (final raw in [' $_good ', '\n$_good\n', '\r\n\t$_good \r\n', '  ${_wrap(_good)}\n']) {
        expect(_fields(parseAppLink(raw)), _fields(parsePanelLink(_good)), reason: raw);
      }
    });

    test('edge: empty and whitespace-only text are refused like a scan', () {
      for (final raw in ['', ' ', '\n', ' \t\r\n ']) {
        expect(_err(raw), isNotNull, reason: '"$raw"');
        expect(_err(raw), _panelErr(raw), reason: '"$raw"');
      }
    });

    test('edge: every invalid panel link gets the same error as a scan', () {
      for (final raw in [
        'http://8.8.8.8:8377/#pair=A&fp=B',
        'http://10.0.0.1/#pair=A&fp=B',
        'https://u:p@pc.ts.net/#pair=A&fp=B',
        'https://pc.ts.net/?x=1#pair=A&fp=B',
        'https://pc.ts.net/#fp=B',
        'https://pc.ts.net/#pair=A&fp=',
        'mailto:a@b.c',
        'x' * 100000,
      ]) {
        expect(_err(raw), isNotNull, reason: raw.length > 60 ? 'long' : raw);
        expect(_err(raw), _panelErr(raw), reason: raw.length > 60 ? 'long' : raw);
      }
    });

    test('edge: Windows paths and file links are refused, never thrown as anything else', () {
      for (final raw in [
        r'C:\Users\me\pair.txt',
        r'\\server\share\pair.txt',
        'file:///C:/Users/me/pair.txt',
        r'G:\pavii-ade\#pair=A&fp=B',
      ]) {
        expect(_err(raw), isNotNull, reason: raw);
      }
    });
  });

  group('hyperox://pair?link= (AC2)', () {
    test('the inner link is decoded once and parsed with the same fp pin', () {
      for (final inner in [
        _good,
        'http://10.0.0.1:8377/#pair=CODE&fp=$_fp',
        'https://[fd7a:115c:a1e0::1]:8377/#pair=CODE&fp=$_fp',
        'https://pc.ts.net/#pair=A&fp=a%2Fb',
      ]) {
        expect(_fields(parseAppLink(_wrap(inner))), _fields(parsePanelLink(inner)), reason: inner);
      }
      expect(parseAppLink(_wrap('https://pc.ts.net/#pair=A&fp=a%2Fb')).fp, 'a/b');
    });

    test('edge: upper-case scheme and host are the same link (RFC 3986)', () {
      for (final raw in [
        'HYPEROX://pair?link=${Uri.encodeComponent(_good)}',
        'HyPeRoX://PAIR?link=${Uri.encodeComponent(_good)}',
      ]) {
        expect(_fields(parseAppLink(raw)), _fields(parsePanelLink(_good)), reason: raw);
      }
    });

    test('edge: a missing or empty link parameter is malformed', () {
      for (final raw in [
        'hyperox://pair',
        'hyperox://pair?',
        'hyperox://pair?link',
        'hyperox://pair?link=',
        'hyperox://pair?other=${Uri.encodeComponent(_good)}',
        'hyperox://pair/#link=${Uri.encodeComponent(_good)}',
        'hyperox:',
      ]) {
        expect(_err(raw), PanelLinkError.malformed, reason: raw);
      }
    });

    test('edge: a whitespace-only inner link is refused', () {
      expect(_err('hyperox://pair?link=%20%0A'), isNotNull);
    });

    test('edge: a wrong host or no authority is malformed', () {
      final enc = Uri.encodeComponent(_good);
      for (final raw in [
        'hyperox://evil?link=$enc',
        'hyperox://pairx?link=$enc',
        'hyperox://pair.evil.example?link=$enc',
        'hyperox://evil/pair?link=$enc',
        'hyperox:pair?link=$enc',
        'hyperox:///pair?link=$enc',
        'hyperox:?link=$enc',
      ]) {
        expect(_err(raw), PanelLinkError.malformed, reason: raw);
      }
    });

    test('edge: other schemes are not hyperox links', () {
      final enc = Uri.encodeComponent(_good);
      for (final raw in [
        'hyperoxx://pair?link=$enc',
        'xhyperox://pair?link=$enc',
        'hyper-ox://pair?link=$enc',
        'h0x://pair?link=$enc',
      ]) {
        expect(_err(raw), PanelLinkError.httpsRequired, reason: raw);
      }
    });

    test('edge: a double-encoded inner link is refused, not decoded twice', () {
      final twice = 'hyperox://pair?link=${Uri.encodeComponent(Uri.encodeComponent(_good))}';
      expect(_err(twice), isNotNull);
    });

    test('edge: a hyperox link inside a hyperox link is refused, not unwrapped twice', () {
      expect(_err(_wrap(_wrap(_good))), isNotNull);
    });

    test('edge: an un-encoded inner link loses its fragment and is refused', () {
      expect(_err('hyperox://pair?link=$_good'), isNotNull);
    });

    test('edge: an inner http link to a public or port-less IP is not private', () {
      expect(_err(_wrap('http://8.8.8.8:8377/#pair=A&fp=B')), PanelLinkError.notPrivate);
      expect(_err(_wrap('http://10.0.0.1/#pair=A&fp=B')), PanelLinkError.notPrivate);
      expect(_err(_wrap('http://pc.tail1234.ts.net:8377/#pair=A&fp=B')), PanelLinkError.notPrivate);
    });

    test('edge: an inner link with userinfo or a query is refused', () {
      expect(_err(_wrap('https://u:p@pc.ts.net/#pair=A&fp=B')), PanelLinkError.userinfo);
      expect(_err(_wrap('https://u@pc.ts.net/#pair=A&fp=B')), PanelLinkError.userinfo);
      expect(_err(_wrap('http://u:p@10.0.0.1:8377/#pair=A&fp=B')), PanelLinkError.userinfo);
      expect(_err(_wrap('https://pc.ts.net/?pair=A&fp=B')), PanelLinkError.queryNotAllowed);
    });

    test('edge: an inner link without a code or key names what is missing', () {
      expect(_err(_wrap('https://pc.ts.net/#fp=B')), PanelLinkError.missingPair);
      expect(_err(_wrap('https://pc.ts.net/#pair=A&fp=')), PanelLinkError.missingFp);
    });

    test('edge: a very long link is refused when junk and accepted when it is a long code', () {
      expect(_err(_wrap('x' * 100000)), isNotNull);
      expect(_err('hyperox://pair?link=${'x' * 100000}'), isNotNull);
      final long = 'https://pc.ts.net/#pair=${'A' * 4000}&fp=B';
      expect(parseAppLink(_wrap(long)).code, 'A' * 4000);
    });

    test('edge: a duplicated link parameter with the same value is accepted', () {
      final enc = Uri.encodeComponent(_good);
      expect(_fields(parseAppLink('hyperox://pair?link=$enc&link=$enc')), _fields(parsePanelLink(_good)));
    });

    test('edge: a bad percent escape or malformed UTF-8 never escapes as another exception', () {
      for (final raw in [
        'hyperox://pair?link=%ZZ',
        'hyperox://pair?link=abc%',
        'hyperox://pair?link=%FF',
        'hyperox://pair?link=%C3%28',
        'hyperox://pair?x=%FF&link=${Uri.encodeComponent(_good)}',
      ]) {
        expect(_noStrayThrow(raw), isTrue, reason: raw);
      }
    });
  });
}
