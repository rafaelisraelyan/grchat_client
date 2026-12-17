/// Credentials stay in the native configuration. Only [diagnostic] may be logged.
class IceServerPlan {
  IceServerPlan._(this.servers, this.diagnostic);

  final List<Map<String, dynamic>> servers;
  final String diagnostic;

  // flutter_webrtc 1.6.2+hotfix.4, common/cpp/src/flutter_webrtc_base.cc:
  // CreateIceServers writes a single URI per server into a fixed native array
  // (rtc_types.h). A list of URLs in one server keeps only its LAST entry.
  static const _capacity = 8;
  static final _turn = RegExp(
    r'^(turns?):([a-zA-Z0-9._-]+|\[[0-9a-fA-F:]+\])(?::([0-9]{1,5}))?(?:\?transport=(udp|tcp))?$',
  );

  Map<String, dynamic> configuration({required bool forceRelay}) {
    if (forceRelay && servers.isEmpty) {
      throw StateError('Test relay unavailable');
    }
    return {
      'iceServers': servers,
      'sdpSemantics': 'unified-plan',
      if (forceRelay) 'iceTransportPolicy': 'relay',
    };
  }

  static Future<IceServerPlan> load({
    required Future<Map<String, dynamic>?> Function() fetch,
    required bool loopback,
  }) async {
    final servers = <Map<String, dynamic>>[
      if (!loopback) {'urls': 'stun:stun.l.google.com:19302'},
    ];
    IceServerPlan result(String status) =>
        IceServerPlan._(servers, 'turn $status');
    final Map<String, dynamic>? response;
    try {
      response = await fetch();
    } catch (_) {
      return result('request_failed');
    }
    if (response == null) return result('disabled');
    final username = response['username'];
    final password = response['password'];
    final urls = response['urls'];
    if (urls is! List ||
        username is! String ||
        username.isEmpty ||
        password is! String ||
        password.isEmpty) {
      return result('invalid');
    }
    final accepted = <String>{};
    final modes = <String>{};
    for (final url in urls.whereType<String>()) {
      if (servers.length == _capacity) break;
      final match = _turn.firstMatch(url);
      if (match == null) continue;
      if (loopback && !const {'127.0.0.1', '[::1]'}.contains(match[2])) {
        continue;
      }
      final port = int.tryParse(match[3] ?? '');
      if (port != null && (port == 0 || port > 65535)) continue;
      final tls = match[1] == 'turns';
      if (tls && match[4] == 'udp') continue;
      if (!accepted.add(url)) continue;
      modes.add(tls ? 'tls' : match[4] ?? 'udp');
      servers.add({'urls': url, 'username': username, 'credential': password});
    }
    return result(
      'usable=${accepted.length} skipped=${urls.length - accepted.length} '
      'transport=${modes.isEmpty ? "none" : modes.join(",")}',
    );
  }
}
