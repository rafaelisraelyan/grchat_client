import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';

import 'package:openmls/openmls.dart';

import 'device_directory_store.dart';
import 'group_channel.dart';
import 'secure_dm.dart';

void _check(bool ok) {
  if (!ok) throw const FormatException('History transfer unavailable');
}

typedef HistoryExcerpt = ({String wire, String fingerprint});

/// An ephemeral, two-leaf OpenMLS exchange. The transport is a manual copy
/// of public KeyPackage and encrypted envelopes. It has no server callback.
/// Never import into a live conversation, its vault or its ratchet.
final class HistoryTransfer {
  HistoryTransfer._(this._home, this._channel, this.target, this._source);
  final Directory _home;
  final GroupChannel _channel;
  final bool _source;
  final String target;
  final _lifetime = Stopwatch()..start();
  bool get sending => _source;
  bool _closed = false;
  bool _started = false;
  bool _consumed = false;

  static Future<HistoryTransfer> open(
    DeviceDirectoryStore store,
    String dmId,
  ) async {
    _check(experimentalMlsBuild && dmId.isNotEmpty && dmId.length <= 128);
    final directory = await store.load();
    if (directory == null ||
        directory.active.length != 2 ||
        !directory.active.containsKey(store.localDeviceId)) {
      throw StateError('Two approved devices required');
    }
    final roster = GroupRoster([directory]);
    final receiver = directory.active.values.singleWhere(
      (e) => e.deviceId != directory.primary.deviceId,
    );
    final home = await Directory.systemTemp.createTemp('gr-mls-transfer-');
    final rng = Random.secure();
    final key = Uint8List.fromList(List.generate(32, (_) => rng.nextInt(256)));
    try {
      final engine = await MlsEngine.create(
        dbPath: '${home.path}/transfer.db',
        encryptionKey: key,
      );
      final channel = GroupChannel(
        engine: engine,
        store: store,
        dmId: jsonEncode(['grchat.device.excerpt.v1', dmId, directory.head]),
        owner: store.accountId,
        approved: () => roster,
        request: (_, _) async => throw UnsupportedError('Offline only'),
      );
      return HistoryTransfer._(
        home,
        channel,
        receiver.fingerprint,
        store.localDeviceId == directory.primary.deviceId,
      );
    } catch (_) {
      await home.delete(recursive: true);
      rethrow;
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  void _live() {
    _check(
      !_closed && !_consumed && _lifetime.elapsed < const Duration(minutes: 10),
    );
  }

  Future<String> invite() async {
    _live();
    _check(!_started && !_source);
    _started = true;
    final result = await _channel.keyPackage();
    _live();
    return base64Encode(result);
  }

  static List<SecureText> available(Iterable<SecureText> items) {
    final result = <SecureText>[];
    for (final m in items.toList().reversed) {
      if (m.deleted || m.media != null || m.text.trim().isEmpty) continue;
      if (utf8.encode(jsonEncode([20, 20, m.mine, m.text])).length > 4096) {
        break;
      }
      result.add(SecureText(mine: m.mine, text: m.text));
      if (result.length == 20) break;
    }
    return result.reversed.toList(growable: false);
  }

  Future<HistoryExcerpt> seal({
    required String invitation,
    required String checkedTarget,
    required List<SecureText> messages,
    required bool authorized,
  }) async {
    _live();
    _check(
      _source &&
          !_started &&
          authorized &&
          checkedTarget == target &&
          invitation.length <= 45000 &&
          messages.isNotEmpty &&
          messages.length <= 20,
    );
    final text = available(messages);
    _check(text.length == messages.length);
    _started = true;
    final rows = <GroupEnvelope>[];
    final sender = GroupChannel(
      engine: _channel.engine,
      ephemeral: true,
      store: _channel.store,
      dmId: _channel.dmId,
      owner: _channel.owner,
      approved: _channel.approved,
      request: (type, fields) async {
        _check(type == 'secure_group_send');
        rows.add({
          ...fields,
          'user_id': _channel.owner,
          'seq': rows.length + 1,
        });
        return {'type': type, 'seq': rows.length};
      },
    );
    await sender.change(expectedEpoch: 0, packages: [base64Decode(invitation)]);
    await sender.receive(rows.last);
    final fingerprint = await sender.fingerprint();
    // Seal the count and position inside every application message. Reject a
    // missing or reordered suffix even if the remaining ciphertext is valid.
    for (final (i, item) in text.indexed) {
      _live();
      final body = jsonEncode([i, text.length, item.mine, item.text]);
      await sender.sendText(body);
      await sender.receive(rows.last);
    }
    _live();
    _consumed = true;
    return (wire: jsonEncode(rows), fingerprint: fingerprint);
  }

  Future<List<SecureText>> receive(
    String wire, {
    required String checkedFingerprint,
  }) async {
    _live();
    _check(
      !_source &&
          _started &&
          wire.length <= 300000 &&
          checkedFingerprint.length == 64,
    );
    _consumed = true;
    final rows = (jsonDecode(wire) as List).cast<GroupEnvelope>();
    _check(rows.length >= 2 && rows.length <= 21);
    await _channel.join(
      rows.first,
      expectedGroup: rows.first['group_id'] as String,
      expectedFingerprint: checkedFingerprint,
      expectedEpoch: 1,
    );
    final copy = <SecureText>[];
    for (final row in rows.skip(1)) {
      _check(!_closed && row['kind'] == 'app');
      final record = jsonDecode((await _channel.receive(row))!) as List;
      _check(
        record.length == 4 &&
            record[0] == copy.length &&
            record[1] == rows.length - 1,
      );
      copy.add(SecureText(mine: record[2] as bool, text: record[3] as String));
    }
    _check(
      _lifetime.elapsed < const Duration(minutes: 10) &&
          !_closed &&
          await _channel.fingerprint() == checkedFingerprint,
    );
    return List.unmodifiable(copy);
  }

  Future<void> close() async {
    if (_closed) return;
    _closed = true;
    try {
      await _channel.engine.close();
    } finally {
      await _home.delete(recursive: true);
    }
  }
}
