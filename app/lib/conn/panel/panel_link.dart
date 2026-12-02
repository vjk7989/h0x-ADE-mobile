/// Why a scanned or pasted panel link was refused.
enum PanelLinkError { malformed, invalidHost, httpsRequired, notPrivate, hostRequired, userinfo, queryNotAllowed, missingPair, missingFp }

class PanelLinkException implements Exception {
  const PanelLinkException(this.error);
  final PanelLinkError error;

  @override
  String toString() => 'PanelLinkException(${error.name})';
}

/// What the desktop panel QR carries: where the panel is, the one-time pairing
/// code and the fingerprint of its certificate key.
class PanelLink {
  const PanelLink({required this.baseUrl, required this.code, required this.fp});

  /// `https://host[:port]` or, for a private IP, `http://ip:port`; no path.
  final String baseUrl;
  final String code;
  final String fp;
}

/// Parses `https://host[:port]/#pair=<code>&fp=<fp>`, or `http://ip:port/...`
/// when the host is a private IP literal. The secrets travel in the fragment
/// only, so a query string is refused. Throws [PanelLinkException].
PanelLink parsePanelLink(String raw) {
  final text = raw.trim();
  final Uri u;
  try {
    u = Uri.parse(text);
  } on FormatException {
    throw PanelLinkException(
      _authorityClean(text) ? PanelLinkError.malformed : PanelLinkError.invalidHost,
    );
  }
  final scheme = u.scheme.toLowerCase();
  if (scheme != 'https' && scheme != 'http') {
    throw const PanelLinkException(PanelLinkError.httpsRequired);
  }
  if (u.userInfo.isNotEmpty) throw const PanelLinkException(PanelLinkError.userinfo);
  if (u.host.isEmpty) throw const PanelLinkException(PanelLinkError.hostRequired);
  if (!_authorityClean(text) || (u.hasPort && (u.port < 1 || u.port > 65535))) {
    throw const PanelLinkException(PanelLinkError.invalidHost);
  }
  if (scheme == 'http' && !(u.hasPort && isPrivateIp(u.host))) {
    throw const PanelLinkException(PanelLinkError.notPrivate);
  }
  if (u.hasQuery) throw const PanelLinkException(PanelLinkError.queryNotAllowed);
  // Split by hand: `+` is a literal here, only %XX is decoded.
  var code = '';
  var fp = '';
  for (final part in u.fragment.split('&')) {
    final eq = part.indexOf('=');
    if (eq < 0) continue;
    final String value;
    try {
      value = Uri.decodeComponent(part.substring(eq + 1));
    } on FormatException {
      throw const PanelLinkException(PanelLinkError.malformed);
    }
    switch (part.substring(0, eq)) {
      case 'pair':
        code = value;
      case 'fp':
        fp = value;
    }
  }
  code = code.trim();
  fp = fp.trim();
  if (code.isEmpty) throw const PanelLinkException(PanelLinkError.missingPair);
  if (fp.isEmpty) throw const PanelLinkException(PanelLinkError.missingFp);
  final base = Uri(scheme: scheme, host: u.host, port: u.hasPort ? u.port : null);
  return PanelLink(baseUrl: base.toString(), code: code, fp: fp);
}

/// Parses a pasted or deep-linked string: either a panel link, or
/// `hyperox://pair?link=<percent-encoded panel link>` (the inner link is
/// decoded and parsed by [parsePanelLink]). Throws [PanelLinkException].
PanelLink parseAppLink(String raw) {
  final text = raw.trim();
  if (text.toLowerCase().startsWith('hyperox:')) {
    final String? inner;
    try {
      final u = Uri.parse(text);
      inner = u.host.toLowerCase() == 'pair' ? u.queryParameters['link'] : null;
    } on FormatException {
      throw const PanelLinkException(PanelLinkError.malformed);
    } on ArgumentError {
      throw const PanelLinkException(PanelLinkError.malformed);
    }
    if (inner == null || inner.isEmpty) {
      throw const PanelLinkException(PanelLinkError.malformed);
    }
    return parsePanelLink(inner);
  }
  return parsePanelLink(text);
}

/// True for an IP literal in 10/8, 172.16/12, 192.168/16, 100.64/10 or the
/// IPv6 ULA range fc00::/7. Host names and everything else are false.
bool isPrivateIp(String host) {
  // Canonical dotted decimal only: a leading zero can be read as octal.
  final parts = host.split('.');
  if (parts.length == 4 &&
      parts.every((p) => RegExp(r'^(0|[1-9][0-9]{0,2})$').hasMatch(p))) {
    try {
      final b = Uri.parseIPv4Address(host);
      return b[0] == 10 ||
          (b[0] == 172 && b[1] >= 16 && b[1] <= 31) ||
          (b[0] == 192 && b[1] == 168) ||
          (b[0] == 100 && b[1] >= 64 && b[1] <= 127);
    } on FormatException {
      return false;
    }
  }
  try {
    return (Uri.parseIPv6Address(host)[0] & 0xfe) == 0xfc;
  } on FormatException {
    return false;
  }
}

/// True when the authority of [text] (between `//` and the next `/ ? #`) is
/// printable ASCII without spaces or controls.
bool _authorityClean(String text) {
  final start = text.indexOf('//');
  if (start < 0) return true;
  var end = text.length;
  for (final c in ['/', '?', '#']) {
    final i = text.indexOf(c, start + 2);
    if (i >= 0 && i < end) end = i;
  }
  for (final r in text.substring(start + 2, end).runes) {
    if (r <= 0x20 || r >= 0x7f) return false;
  }
  return true;
}
