import 'package:flutter_test/flutter_test.dart';
import 'package:hyperox/conn/panel/panel_link.dart';
import 'package:hyperox/data/panel_machines_repo.dart';

// EP-M1 (ADR-138): http pairing links are accepted only for private IP
// literals with a port; https links work as before.

PanelLinkError? _err(String s) {
  try {
    parsePanelLink(s);
  } on PanelLinkException catch (e) {
    return e.error;
  }
  return null;
}

/// An http link to [host] (already bracketed for IPv6) with a good fragment.
String _http(String host, {String port = ':8377'}) => 'http://$host$port/#pair=CODE&fp=FP';

void main() {
  group('https links as before (AC1)', () {
    test('ts.net, trycloudflare.com and an own domain parse to an https base url', () {
      for (final (raw, base) in [
        ('https://pc.tail1234.ts.net:8377/#pair=A&fp=B', 'https://pc.tail1234.ts.net:8377'),
        ('https://quiet-river-1234.trycloudflare.com/#pair=A&fp=B', 'https://quiet-river-1234.trycloudflare.com'),
        ('https://panel.my-own.example:9443/#pair=A&fp=B', 'https://panel.my-own.example:9443'),
      ]) {
        final l = parsePanelLink(raw);
        expect(l.baseUrl, base, reason: raw);
        expect((l.code, l.fp), ('A', 'B'));
      }
    });

    test('https needs no port and is not limited to private addresses', () {
      expect(parsePanelLink('https://8.8.8.8/#pair=A&fp=B').baseUrl, 'https://8.8.8.8');
      expect(parsePanelLink('https://h.example/#pair=A&fp=B').baseUrl, 'https://h.example');
    });
  });

  group('http private ranges (AC2)', () {
    test('every private range is accepted and keeps the http scheme and port', () {
      for (final host in [
        '10.0.0.0',
        '10.255.255.255',
        '172.16.0.0',
        '172.31.255.255',
        '192.168.0.0',
        '192.168.255.255',
        '100.64.0.0',
        '100.127.255.255',
        '[fc00::]',
        '[fd00::1]',
        '[fdff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]',
      ]) {
        final l = parsePanelLink(_http(host));
        expect(l.baseUrl, 'http://$host:8377', reason: host);
        expect((l.code, l.fp), ('CODE', 'FP'), reason: host);
      }
    });

    test('just outside each IPv4 range is not private', () {
      for (final host in [
        '9.255.255.255',
        '11.0.0.0',
        '172.15.255.255',
        '172.32.0.0',
        '192.167.255.255',
        '192.169.0.0',
        '100.63.255.255',
        '100.128.0.0',
      ]) {
        expect(_err(_http(host)), PanelLinkError.notPrivate, reason: host);
      }
    });

    test('just outside fc00::/7 and link-local IPv6 are not private', () {
      for (final host in [
        '[fbff:ffff:ffff:ffff:ffff:ffff:ffff:ffff]',
        '[fe00::]',
        '[fe80::1]',
        '[febf::1]',
        '[::1]',
        '[::]',
        '[2001:db8::1]',
      ]) {
        expect(_err(_http(host)), PanelLinkError.notPrivate, reason: host);
      }
    });

    test('IPv4-mapped IPv6 of a private address is not private', () {
      for (final host in ['[::ffff:10.0.0.1]', '[::ffff:192.168.1.2]', '[::ffff:a00:1]']) {
        expect(_err(_http(host)), PanelLinkError.notPrivate, reason: host);
      }
    });

    test('link-local, loopback, public and special IPv4 are not private', () {
      for (final host in [
        '169.254.1.1',
        '127.0.0.1',
        '0.0.0.0',
        '255.255.255.255',
        '8.8.8.8',
        '1.1.1.1',
        '224.0.0.1',
      ]) {
        expect(_err(_http(host)), PanelLinkError.notPrivate, reason: host);
      }
    });

    test('host names are refused over http, whatever they resolve to', () {
      for (final host in [
        'localhost',
        'pc.local',
        'pc.tail1234.ts.net',
        'quiet-river-1234.trycloudflare.com',
        '10.0.0.1.nip.io',
        'xn--bcher-kva.example',
      ]) {
        expect(_err(_http(host)), PanelLinkError.notPrivate, reason: host);
      }
    });

    test('short, decimal and hex IPv4 spellings are refused (an OS resolver may read them differently)', () {
      for (final host in ['10.1', '10.0.1', '167772161', '0x0a.0.0.1', '0xa000001', '10.0.0.1.']) {
        expect(_err(_http(host)), isNotNull, reason: host);
      }
    });

    test('leading-zero octets are refused: getaddrinfo reads 010 as octal 8 (public)', () {
      // Dart may parse 010.0.0.1 as 10.0.0.1 (private) while the socket layer
      // (inet_aton) connects to 8.0.0.1. Such a link must not pass as private.
      for (final host in ['010.0.0.1', '0172.16.0.1', '0100.64.0.1']) {
        expect(_err(_http(host)), isNotNull, reason: host);
      }
    });

    test('an IPv6 zone id is refused', () {
      expect(_err('http://[fe80::1%25eth0]:8377/#pair=a&fp=b'), isNotNull);
      expect(_err('http://[fd00::1%25eth0]:8377/#pair=a&fp=b'), isNotNull);
    });

    test('unicode and fullwidth hosts over http are refused', () {
      for (final s in [
        'http://bücher.example:8377/#pair=a&fp=b',
        'http://１０.0.0.1:8377/#pair=a&fp=b',
        'http://10.0.0.1​:8377/#pair=a&fp=b',
      ]) {
        final e = _err(s);
        expect(e, isNotNull, reason: s);
      }
    });
  });

  group('http ports (AC2)', () {
    test('a private http link without a port is not private', () {
      for (final s in [
        'http://10.0.0.1/#pair=a&fp=b',
        'http://192.168.1.2#pair=a&fp=b',
        'http://[fd00::1]/#pair=a&fp=b',
      ]) {
        expect(_err(s), PanelLinkError.notPrivate, reason: s);
      }
    });

    test('ports 1 and 65535 are accepted', () {
      expect(parsePanelLink(_http('10.0.0.1', port: ':1')).baseUrl, 'http://10.0.0.1:1');
      expect(parsePanelLink(_http('10.0.0.1', port: ':65535')).baseUrl, 'http://10.0.0.1:65535');
    });

    test('port 0, 65536, empty and non-numeric ports are refused', () {
      for (final port in [':0', ':65536', ':99999', ':', ':http', ':83a7', ':-1', ': 8377']) {
        expect(_err(_http('10.0.0.1', port: port)), isNotNull, reason: port);
      }
    });

    test('an explicit :80 is dropped by Uri, so it counts as no port (documents current behaviour)', () {
      expect(_err(_http('10.0.0.1', port: ':80')), PanelLinkError.notPrivate);
    });
  });

  group('http link shape variations', () {
    test('upper-case scheme and whitespace around the link are accepted', () {
      for (final raw in [
        'HTTP://10.0.0.1:8377/#pair=CODE&fp=FP',
        'Http://10.0.0.1:8377/#pair=CODE&fp=FP',
        '  http://10.0.0.1:8377/#pair=CODE&fp=FP  ',
        '\n\thttp://10.0.0.1:8377/#pair=CODE&fp=FP\r\n',
      ]) {
        final l = parsePanelLink(raw);
        expect(l.baseUrl, 'http://10.0.0.1:8377', reason: raw);
        expect((l.code, l.fp), ('CODE', 'FP'));
      }
    });

    test('trailing slash, no slash and a path all give the bare base url', () {
      for (final raw in [
        'http://192.168.1.2:8377/#pair=a&fp=b',
        'http://192.168.1.2:8377#pair=a&fp=b',
        'http://192.168.1.2:8377/x/y/#pair=a&fp=b',
        'http://192.168.1.2:8377//#pair=a&fp=b',
      ]) {
        expect(parsePanelLink(raw).baseUrl, 'http://192.168.1.2:8377', reason: raw);
      }
    });

    test('the bracket IPv6 form keeps its brackets and port', () {
      final l = parsePanelLink('http://[fd00::1]:8377/#pair=CODE&fp=FP');
      expect(l.baseUrl, 'http://[fd00::1]:8377');
      final u = Uri.parse(l.baseUrl);
      expect((u.scheme, u.host, u.port), ('http', 'fd00::1', 8377));
    });

    test('a very long code over http is kept whole', () {
      final code = 'Z' * 10000;
      final l = parsePanelLink('http://10.0.0.1:8377/#pair=$code&fp=FP');
      expect(l.code, hasLength(10000));
      expect(l.baseUrl, 'http://10.0.0.1:8377');
    });
  });

  group('pair and fp are required (AC3)', () {
    test('missing or empty values are refused over http and https', () {
      for (final base in ['http://10.0.0.1:8377', 'https://pc.tail1234.ts.net']) {
        expect(_err('$base/'), PanelLinkError.missingPair, reason: base);
        expect(_err('$base/#'), PanelLinkError.missingPair, reason: base);
        expect(_err('$base/#pair=&fp=b'), PanelLinkError.missingPair, reason: base);
        expect(_err('$base/#fp=b'), PanelLinkError.missingPair, reason: base);
        expect(_err('$base/#pair=a'), PanelLinkError.missingFp, reason: base);
        expect(_err('$base/#pair=a&fp='), PanelLinkError.missingFp, reason: base);
        expect(_err('$base/#pair=a&fp'), PanelLinkError.missingFp, reason: base);
        // AC changed in EP-M1 fix round 1: blank values are refused.
        expect(_err('$base/#pair=%20&fp=b'), PanelLinkError.missingPair, reason: base);
        expect(_err('$base/#pair=a&fp=%20'), PanelLinkError.missingFp, reason: base);
      }
    });

    test('duplicated params: the last value wins, so a trailing empty one refuses the link', () {
      final l = parsePanelLink('http://10.0.0.1:8377/#pair=a&fp=b&pair=c&fp=d');
      expect((l.code, l.fp), ('c', 'd'));
      final first = parsePanelLink('http://10.0.0.1:8377/#pair=&pair=a&fp=b');
      expect(first.code, 'a');
      expect(_err('http://10.0.0.1:8377/#pair=a&fp=b&fp='), PanelLinkError.missingFp);
      expect(_err('http://10.0.0.1:8377/#pair=a&pair=&fp=b'), PanelLinkError.missingPair);
    });

    test('a refused http host is reported before missing secrets', () {
      expect(_err('http://8.8.8.8:8377/'), PanelLinkError.notPrivate);
      expect(_err('http://h.example/#pair=&fp='), PanelLinkError.notPrivate);
    });
  });

  group('still refused (AC4)', () {
    test('userinfo over http is refused even for a private ip', () {
      expect(_err('http://u@10.0.0.1:8377/#pair=a&fp=b'), PanelLinkError.userinfo);
      expect(_err('http://u:p@192.168.1.2:8377/#pair=a&fp=b'), PanelLinkError.userinfo);
      expect(_err('http://:@10.0.0.1:8377/#pair=a&fp=b'), isNotNull);
    });

    test('a query string over http is refused even for a private ip', () {
      expect(_err('http://10.0.0.1:8377/?#pair=a&fp=b'), PanelLinkError.queryNotAllowed);
      expect(_err('http://10.0.0.1:8377/?pair=a&fp=b'), PanelLinkError.queryNotAllowed);
      expect(_err('http://[fd00::1]:8377/?x=1#pair=a&fp=b'), PanelLinkError.queryNotAllowed);
    });

    test('other schemes with a private ip are refused', () {
      for (final s in [
        'ws://10.0.0.1:8377/#pair=a&fp=b',
        'wss://10.0.0.1:8377/#pair=a&fp=b',
        'ftp://10.0.0.1:8377/#pair=a&fp=b',
        'file://10.0.0.1/#pair=a&fp=b',
        'httpx://10.0.0.1:8377/#pair=a&fp=b',
        'htt://10.0.0.1:8377/#pair=a&fp=b',
      ]) {
        expect(_err(s), PanelLinkError.httpsRequired, reason: s);
      }
      expect(_err('10.0.0.1:8377/#pair=a&fp=b'), isNotNull, reason: 'no scheme');
    });

    test('http without an authority is refused', () {
      expect(_err('http:10.0.0.1:8377#pair=a&fp=b'), isNotNull);
      expect(_err('http:///#pair=a&fp=b'), isNotNull);
      expect(_err('http://:8377/#pair=a&fp=b'), PanelLinkError.hostRequired);
    });

    test('empty and blank input is refused', () {
      expect(_err(''), isNotNull);
      expect(_err('   '), isNotNull);
      expect(_err('http://'), isNotNull);
    });
  });

  group('a paired http machine is kept', () {
    test('an http base url from a private link survives the saved json round trip', () {
      // After pairing over http the machine is saved; on the next start it is
      // read back with fromJson. Dropping it there would silently unpair it.
      final l = parsePanelLink('http://192.168.1.20:8377/#pair=CODE&fp=FP');
      final m = PanelMachine(id: 'p1', name: '192.168.1.20', baseUrl: l.baseUrl, fp: l.fp);
      final back = PanelMachine.fromJson(m.toJson());
      expect(back.baseUrl, 'http://192.168.1.20:8377');
      expect(back.fp, 'FP');
    });
  });
}
