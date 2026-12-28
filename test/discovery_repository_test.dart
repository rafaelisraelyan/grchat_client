import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/auth/auth_repository.dart';
import 'package:grchat_client/src/chat/discovery_repository.dart';
import 'package:grchat_client/src/transport/grchat_connection.dart';

String _id(int n) => '00000000-0000-0000-0000-${n.toString().padLeft(12, '0')}';

class _SplitSearch extends GrchatConnection {
  final requests = <int>[];
  bool reconnect = false;
  @override
  int get socketGeneration => reconnect && requests.length == 2 ? 2 : 1;
  @override
  Future<Map<String, dynamic>> request(
    String type, {
    String? reqId,
    Map<String, dynamic> fields = const {},
  }) async {
    expect(type, 'content_search');
    final scopes = fields['scopes'] as List<String>;
    requests.add(scopes.length);
    final first = scopes.contains('d:${_id(1)}');
    const time = '2026-12-01T10:00:00.000123Z';
    final cursor = fields['cursor'] as String?;
    var before = _id(100);
    if (cursor != null) {
      final key = ascii.decode(base64Url.decode(base64Url.normalize(cursor)));
      expect(key.split('|').first, time);
      before = key.split('|').last;
    }
    // Two shards overlap at ID 40, just like a server and one of its rooms.
    final all = [
      for (var n = 40; n > 0; n--)
        if ((n == 40 || n.isEven == first) && _id(n).compareTo(before) < 0)
          <String, dynamic>{
            'id': _id(n),
            'nick': 'Kira',
            'kind': 'text',
            'created_at': time,
          },
    ];
    return {
      'type': 'content_search_ok',
      'items': all.take(20).toList(),
      if (all.length > 20) 'cursor': 'shard-specific',
    };
  }
}

void main() {
  test('a reconnect during the last response drops the merged page', () async {
    final conn = _SplitSearch()..reconnect = true;
    addTearDown(conn.dispose);
    final repo = DiscoveryRepository(
      conn,
      Session(userId: 'reader', nick: 'Reader', token: 'session'),
    );
    final keys = List.generate(129, (i) => 'd:${_id(i + 1)}');
    await expectLater(repo.search('test', scopes: keys), throwsStateError);
    expect(conn.requests, [128, 1]);
  });

  test(
    '129 scopes merge by UTC and UUID without gaps or duplicate results',
    () async {
      final conn = _SplitSearch();
      addTearDown(conn.dispose);
      final repo = DiscoveryRepository(
        conn,
        Session(userId: 'reader', nick: 'Reader', token: 'session'),
      );
      final keys = List.generate(129, (i) => 'd:${_id(i + 1)}');
      final first = await repo.search('test', scopes: keys);
      expect(first.items, hasLength(20));
      expect(first.cursor, isNotNull);
      final second = await repo.search(
        'test',
        scopes: keys,
        cursor: first.cursor,
      );
      expect(second.cursor, isNull);
      expect(conn.requests, [128, 1, 128, 1]);
      expect(
        [...first.items, ...second.items].map((e) => e.id),
        List.generate(40, (i) => _id(40 - i)),
      );
    },
  );
}
