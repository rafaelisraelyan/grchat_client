import 'dart:convert';

import 'package:crypto/crypto.dart' show sha256;
import 'package:cryptography/cryptography.dart';

const _version = 'grchat.devices.v1';
final _ed = Ed25519();

void _check(bool ok) {
  if (!ok) throw const FormatException('Unverified device directory');
}

String _id(Object? value) {
  if (value is! String ||
      !RegExp(r'^[A-Za-z0-9._:-]{1,128}$').hasMatch(value)) {
    throw const FormatException('Invalid identity');
  }
  return value;
}

List<int> _bytes(Object? value, int length) {
  if (value is! String || value.length != (length + 2) ~/ 3 * 4) {
    throw const FormatException('Invalid field length');
  }
  final data = base64Decode(value);
  _check(data.length == length && base64Encode(data) == value);
  return data;
}

String _hash(List<Object?> values) =>
    sha256.convert(utf8.encode(jsonEncode(values))).toString().toUpperCase();

bool _matches(String expected, String entered) =>
    entered.length <= 160 &&
    entered.replaceAll(RegExp(r'\s+'), '').toUpperCase() == expected;

Future<String> _sign(List<Object?> fields, SimpleKeyPair key) async =>
    base64Encode(
      (await _ed.sign(utf8.encode(jsonEncode(fields)), keyPair: key)).bytes,
    );

Future<void> _verify(
  List<Object?> fields,
  String signature,
  String control,
) async {
  final public = SimplePublicKey(
    _bytes(control, 32),
    type: KeyPairType.ed25519,
  );
  _check(
    await _ed.verify(
      utf8.encode(jsonEncode(fields)),
      signature: Signature(_bytes(signature, 64), publicKey: public),
    ),
  );
}

/// The control key is separate from the MLS leaf signing key. An enrollment
/// proves possession of the former. Only OpenMLS can admit the actual leaf.
final class DeviceEnrollment {
  const DeviceEnrollment._(
    this.serverId,
    this.accountId,
    this.deviceId,
    this.mlsKey,
    this.controlKey,
    this.parent,
    this._proof,
  );

  final String serverId,
      accountId,
      deviceId,
      mlsKey,
      controlKey,
      parent,
      _proof;
  List<String> get _body => [
    _version,
    'enroll',
    serverId,
    accountId,
    deviceId,
    mlsKey,
    controlKey,
    parent,
  ];
  String get fingerprint => _hash(_body);
  String get encoded => jsonEncode([..._body, _proof]);

  static Future<DeviceEnrollment> create({
    required String serverId,
    required String accountId,
    required String deviceId,
    required List<int> signatureKey,
    required SimpleKeyPair control,
    DeviceDirectory? current,
  }) async {
    _check(serverId.isNotEmpty && serverId.length <= 512);
    _check(
      current == null ||
          (current.serverId == serverId && current.accountId == accountId),
    );
    _check(
      signatureKey.length == 32 &&
          signatureKey.every((b) => b >= 0 && b <= 255),
    );
    final key = await control.extractPublicKey();
    _check(key.type == KeyPairType.ed25519);
    final draft = DeviceEnrollment._(
      serverId,
      _id(accountId),
      _id(deviceId),
      base64Encode(signatureKey),
      base64Encode(key.bytes),
      current?.head ?? '',
      '',
    );
    return parse(
      jsonEncode([...draft._body, await _sign(draft._body, control)]),
    );
  }

  static Future<DeviceEnrollment> parse(String value) async {
    _check(value.length <= 4096);
    final data = jsonDecode(value);
    if (data is! List || data.length != 9 || !data.every((e) => e is String)) {
      throw const FormatException('Malformed device enrollment');
    }
    final row = data.cast<String>();
    final entry = DeviceEnrollment._(
      row[2],
      _id(row[3]),
      _id(row[4]),
      row[5],
      row[6],
      row[7],
      row[8],
    );
    _check(
      entry.encoded == value &&
          row[2].isNotEmpty &&
          row[2].length <= 512 &&
          row[5] != row[6] &&
          (row[7].isEmpty || RegExp(r'^[A-F0-9]{64}$').hasMatch(row[7])),
    );
    _check(_bytes(row[5], 32).any((b) => b != 0));
    _check(_bytes(row[6], 32).any((b) => b != 0));
    await _verify(entry._body, entry._proof, entry.controlKey);
    return entry;
  }
}

/// One explicitly verified primary approves and retires secondary devices.
/// Directory revisions are independent from OpenMLS epochs. Never infer
/// completed membership changes from this object alone.
final class DeviceDirectory {
  DeviceDirectory._(
    this.primary,
    this.active,
    this._used,
    this._events,
    this.head,
  );

  final DeviceEnrollment primary;
  final Map<String, DeviceEnrollment> active;
  final Set<String> _used;
  final List<String> _events;
  final String head;
  static const _maxEvents = 128;
  int get revision => _events.length;
  bool retired(String id) => _used.contains(id) && !active.containsKey(id);
  String get serverId => primary.serverId;
  String get accountId => primary.accountId;
  String get encoded => jsonEncode([primary.encoded, ..._events]);

  bool trusts({
    required String accountId,
    required String deviceId,
    required List<int> signatureKey,
  }) =>
      accountId == this.accountId &&
      signatureKey.length == 32 &&
      signatureKey.every((b) => b >= 0 && b <= 255) &&
      active[deviceId]?.mlsKey == base64Encode(signatureKey);

  static DeviceDirectory establish(
    DeviceEnrollment primary, {
    required String checkedFingerprint,
  }) {
    _check(
      primary.parent.isEmpty &&
          _matches(primary.fingerprint, checkedFingerprint),
    );
    return DeviceDirectory._(
      primary,
      Map.unmodifiable({primary.deviceId: primary}),
      {primary.deviceId, primary.mlsKey, primary.controlKey},
      const [],
      _hash([_version, 'root', primary.encoded]),
    );
  }

  Future<DeviceDirectory> approve(
    DeviceEnrollment candidate, {
    required String checkedFingerprint,
    required SimpleKeyPair signer,
  }) async {
    _check(_matches(candidate.fingerprint, checkedFingerprint));
    _canAdd(candidate);
    // Keep one removal per secondary, including the candidate. Apply this
    // policy only on issuance so signed v1 journals remain readable.
    if (revision + 1 + active.length > _maxEvents) {
      throw StateError('Insufficient journal space for future revocations');
    }
    return _issue('add', candidate.encoded, signer);
  }

  Future<DeviceDirectory> revoke(
    DeviceEnrollment selected, {
    required SimpleKeyPair signer,
  }) async {
    _check(
      selected.deviceId != primary.deviceId &&
          active[selected.deviceId]?.encoded == selected.encoded,
    );
    return _issue('remove', selected.deviceId, signer);
  }

  void _canAdd(DeviceEnrollment candidate) {
    _check(
      candidate.serverId == serverId &&
          candidate.accountId == accountId &&
          candidate.parent == head &&
          !_used.contains(candidate.deviceId) &&
          !_used.contains(candidate.controlKey) &&
          !_used.contains(candidate.mlsKey),
    );
  }

  List<Object> _body(String action, String value) => [
    _version,
    'change',
    head,
    revision + 1,
    action,
    value,
  ];

  Future<DeviceDirectory> _issue(
    String action,
    String value,
    SimpleKeyPair signer,
  ) async {
    _check(
      base64Encode((await signer.extractPublicKey()).bytes) ==
          primary.controlKey,
    );
    final data = _body(action, value);
    return _apply(jsonEncode([...data, await _sign(data, signer)]));
  }

  Future<DeviceDirectory> _apply(String envelope) async {
    _check(revision < _maxEvents && envelope.length <= 8192);
    final row = jsonDecode(envelope);
    if (row is! List ||
        row.length != 7 ||
        row[4] is! String ||
        row[5] is! String ||
        row[6] is! String) {
      throw const FormatException('Malformed directory event');
    }
    final action = row[4] as String;
    final value = row[5] as String;
    final signature = row[6] as String;
    final data = _body(action, value);
    _check(envelope == jsonEncode([...data, signature]));
    await _verify(data, signature, primary.controlKey);
    final next = {...active};
    final used = {..._used};
    if (action == 'add') {
      final entry = await DeviceEnrollment.parse(value);
      _canAdd(entry);
      next[entry.deviceId] = entry;
      used.addAll([entry.deviceId, entry.controlKey, entry.mlsKey]);
    } else {
      _check(
        action == 'remove' &&
            value != primary.deviceId &&
            next.remove(value) != null,
      );
    }
    return DeviceDirectory._(primary, Map.unmodifiable(next), used, [
      ..._events,
      envelope,
    ], _hash([_version, 'head', envelope]));
  }

  /// Refuse rollback or a competing branch, even if both bear valid signatures.
  /// Compare against the last locally persisted head on every synchronization.
  Future<DeviceDirectory> advance(String wire) async {
    _check(wire.length <= 1024 * 1024);
    final rows = jsonDecode(wire);
    if (rows is! List ||
        rows.length <= revision ||
        rows.length > _maxEvents + 1 ||
        rows.first != primary.encoded ||
        !rows.every((r) => r is String)) {
      throw const FormatException('Incomplete directory');
    }
    for (var i = 0; i < revision; i++) {
      _check(rows[i + 1] == _events[i]);
    }
    var cursor = this;
    for (final row in rows.skip(revision + 1)) {
      cursor = await cursor._apply(row as String);
    }
    _check(wire == cursor.encoded);
    return cursor;
  }

  /// For recipients without any local state both the primary fingerprint and
  /// the latest head must come from the independently authenticated device.
  static Future<DeviceDirectory> bootstrap(
    String wire, {
    required String checkedFingerprint,
    required String checkedHead,
  }) async {
    _check(wire.length <= 1024 * 1024);
    final rows = jsonDecode(wire);
    if (rows is! List ||
        rows.isEmpty ||
        rows.length > _maxEvents + 1 ||
        rows.first is! String) {
      throw const FormatException('Missing directory root');
    }
    final primary = await DeviceEnrollment.parse(rows.first as String);
    final result = await establish(
      primary,
      checkedFingerprint: checkedFingerprint,
    ).advance(wire);
    _check(_matches(result.head, checkedHead));
    return result;
  }
}
