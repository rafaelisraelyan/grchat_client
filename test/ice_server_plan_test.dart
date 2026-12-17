import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:grchat_client/src/call/ice_server_plan.dart';
import 'package:grchat_client/src/call/call_diagnostics.dart';

Future<IceServerPlan> plan(List<Object?> urls, {bool local = true}) =>
    IceServerPlan.load(
      loopback: local,
      fetch: () async => {
        'username': 'private-user',
        'password': 'private-password',
        'urls': urls,
      },
    );

void main() {
  test('forced relay fails closed without a usable local endpoint', () async {
    final missing = await plan(['turn:example.invalid']);
    expect(() => missing.configuration(forceRelay: true), throwsStateError);
    final local = await plan(['turn:127.0.0.1']);
    expect(
      local.configuration(forceRelay: true)['iceTransportPolicy'],
      'relay',
    );
    expect(
      local.configuration(forceRelay: false).containsKey('iceTransportPolicy'),
      isFalse,
    );
  });

  test(
    'disabled, invalid and failed requests stay distinguishable and private',
    () async {
      final disabled = await IceServerPlan.load(
        loopback: true,
        fetch: () async => null,
      );
      final invalid = await IceServerPlan.load(
        loopback: true,
        fetch: () async => {'urls': []},
      );
      final failure = await IceServerPlan.load(
        loopback: true,
        fetch: () async => throw Exception('private'),
      );
      expect(disabled.diagnostic, 'turn disabled');
      expect(invalid.diagnostic, 'turn invalid');
      expect(failure.diagnostic, 'turn request_failed');
      for (final result in [disabled, invalid, failure]) {
        expect(result.servers, isEmpty);
      }
    },
  );

  test('loopback rejects external ICE, aliases, bad ports, duplicate and malformed endpoints', () async {
    const udp = 'turn:127.0.0.1:3478?transport=udp';
    const tcp = 'turn:[::1]:3478?transport=tcp';
    final p = await plan([
      udp,
      tcp,
      udp,
      'turn:127.0.0.1.invalid',
      'turn:127.0.0.1@outside.invalid',
      'turn:localhost',
      'turn:127.0.0.1:65536',
      'turn:127.0.0.1:0',
      'turn:127.0.0.1?transport=tcp&x',
      'stun:outside.invalid',
      null,
    ]);
    expect(p.servers.map((s) => s['urls']), [udp, tcp]);
    expect(p.diagnostic, 'turn usable=2 skipped=9 transport=udp,tcp');
    for (final server in p.servers) {
      expect(server['credential'], 'private-password');
      expect(server['username'], 'private-user');
    }
  });

  test('one URI per native entry, preserve TLS preference and enforce fixed capacity', () async {
    final p = await plan([
      'turns:example.invalid:5349?transport=tcp',
      for (var i = 1; i <= 12; i++) 'turn:example.invalid:$i',
    ], local: false);
    expect(p.servers.length, 8);
    expect(p.servers[1]['urls'], startsWith('turns:'));
    expect(p.servers.last['urls'], 'turn:example.invalid:6');
    expect(p.diagnostic, 'turn usable=7 skipped=6 transport=tls,udp');
  });

  test(
    'a successful connectivity check does not prove a relay was selected',
    () {
      final reports = [
        StatsReport('host', 'local-candidate', 0, {'candidateType': 'host'}),
        StatsReport('relay', 'local-candidate', 0, {'candidateType': 'relay'}),
        StatsReport('first', 'candidate-pair', 0, {
          'state': 'succeeded',
          'localCandidateId': 'relay',
        }),
      ];
      expect(StatsSummary.summarize(reports).selectedCandidateType, 'unknown');
      reports.addAll([
        StatsReport('second', 'candidate-pair', 0, {
          'state': 'succeeded',
          'localCandidateId': 'host',
        }),
        StatsReport('t', 'transport', 0, {'selectedCandidatePairId': 'second'}),
      ]);
      expect(StatsSummary.summarize(reports).selectedCandidateType, 'host');
    },
  );
}
