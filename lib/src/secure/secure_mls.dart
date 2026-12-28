part of 'secure_dm.dart';

MlsCapabilities _capabilities() => MlsCapabilities(
  versions: Uint16List.fromList([1]),
  ciphersuites: Uint16List.fromList([1]),
  extensions: Uint16List(0),
  proposals: Uint16List(0),
  credentials: Uint16List.fromList([1]),
);

MlsGroupConfig _config() {
  final config = MlsGroupConfig.defaultConfig(ciphersuite: _suite);
  _require(
    config.maxPastEpochs == 0 &&
        config.wireFormatPolicy == MlsWireFormatPolicy.ciphertext,
  );
  return config;
}

extension _SecureMls on SecureDm {
  Uint8List _identity(String user, String device) =>
      utf8.encode(jsonEncode([dmId, user, device]));

  Future<void> _ensureEngine() async {
    if (_engine != null) return;
    final key = base64Decode(_data['db'] as String);
    try {
      final path = _vault.database(deviceId!);
      if (_data['key_package'] != null) _require(await File(path).exists());
      _engine = await MlsEngine.create(dbPath: path, encryptionKey: key);
    } finally {
      key.fillRange(0, key.length, 0);
    }
  }

  Future<void> _prepareIdentity() async {
    final random = Random.secure();
    final dbKey = Uint8List.fromList(
      List.generate(32, (_) => random.nextInt(256)),
    );
    final key = MlsSignatureKeyPair.generate(ciphersuite: _suite);
    final public = key.publicKey();
    final secret = key.privateKey();
    try {
      final signer = serializeSigner(
        ciphersuite: _suite,
        privateKey: secret,
        publicKey: public,
      );
      _data = {
        'device_id': newClientRequestId(),
        'db': base64Encode(dbKey),
        'signer': base64Encode(signer),
        'public_key': base64Encode(public),
      };
      signer.fillRange(0, signer.length, 0);
      await _ensureEngine();
      final package = await _engine!.createKeyPackageWithOptions(
        ciphersuite: _suite,
        signerBytes: _signer,
        credentialIdentity: _identity(accountId, deviceId!),
        signerPublicKey: public,
        options: KeyPackageOptions(
          lastResort: false,
          capabilities: _capabilities(),
        ),
      );
      _data['key_package'] = base64Encode(package.keyPackageBytes);
    } catch (_) {
      await _engine?.close();
      _engine = null;
      _data = {};
      rethrow;
    } finally {
      dbKey.fillRange(0, dbKey.length, 0);
      secret.fillRange(0, secret.length, 0);
      key.dispose();
    }
  }

  Future<void> _createInvitation(_Map peer) async {
    final package = base64Decode(peer['key_package'] as String);
    _require(package.isNotEmpty && package.length <= 32768);
    final created = await _engine!.createGroupWithBuilder(
      config: _config(),
      signerBytes: _signer,
      signerPublicKey: base64Decode(_data['public_key'] as String),
      credentialIdentity: _identity(accountId, deviceId!),
      capabilities: _capabilities(),
    );
    final group = created.groupId;
    final added = await _engine!.addMembers(
      groupIdBytes: group,
      signerBytes: _signer,
      keyPackagesBytes: [package],
    );
    _data['group_id'] = base64Encode(group);
    _data['epoch'] = 1;
    // The package may be controlled by the delivery service. Do not release
    // even the Welcome before the authenticated tree matches both pins.
    await _checkRoster();
    await _queue(newClientRequestId(), 'welcome', 1, added.welcome);
  }

  Future<void> _checkRoster() async {
    final engine = _engine!;
    final group = _gid;
    _require(
      await engine.groupCiphersuite(groupIdBytes: group) == _suite &&
          await engine.groupEpoch(groupIdBytes: group) == BigInt.from(epoch) &&
          await engine.groupIsActive(groupIdBytes: group),
    );
    final entries = await engine.groupMembers(groupIdBytes: group);
    final peer = _data['pin'] as _Map;
    _require(entries.length == 2);
    for (final m in entries) {
      final own = base64Encode(m.signatureKey) == _data['public_key'];
      _require(own || base64Encode(m.signatureKey) == peer['public_key']);
      _require(_matchesCredential(m.credential, own));
    }
    _require(
      entries.map((m) => base64Encode(m.signatureKey)).toSet().length == 2,
    );
  }

  bool _matchesCredential(Uint8List? bytes, bool mine) {
    if (bytes == null) return false;
    final pin = _data['pin'] as _Map;
    final expected = _identity(
      mine ? accountId : pin['user_id'] as String,
      mine ? deviceId! : pin['device_id'] as String,
    );
    final credential = MlsCredential.deserialize(bytes: bytes);
    try {
      return credential.credentialType() == 1 &&
          base64Encode(credential.identity()) == base64Encode(expected);
    } finally {
      credential.dispose();
    }
  }

  Future<({String text, String? replyTo, _Map? extra})?> _process(
    _Map event,
  ) async {
    final bytes = base64Decode(event['payload'] as String);
    final kind = event['kind'];
    _require(bytes.isNotEmpty && bytes.length <= 32768);
    // Inspect on a read-only snapshot first. Validate membership, sender and
    // application binding before mutating any local receiver ratchet.
    if (kind == 'welcome') {
      _require(!_initiator && epoch == 0 && event['epoch'] == 1);
      final welcome = await _engine!.inspectWelcome(
        config: _config(),
        welcomeBytes: bytes,
      );
      _require(
        base64Encode(welcome.groupId) == event['group_id'] &&
            welcome.epoch == BigInt.one &&
            welcome.ciphersuite == _suite &&
            welcome.pskCount == 0,
      );
      await _markDirty();
      await _engine!.joinGroupFromWelcome(
        config: _config(),
        welcomeBytes: bytes,
        signerBytes: _signer,
      );
      _data['group_id'] = event['group_id'];
      _data['epoch'] = 1;
      await _checkRoster();
      return null;
    }
    _require(epoch > 0 && event['group_id'] == _data['group_id']);
    await _checkRoster();
    final preview = await _engine!.inspectMessage(
      groupIdBytes: _gid,
      messageBytes: bytes,
    );
    _require(
      preview.messageEpoch == BigInt.from(epoch) &&
          preview.sender?.kind == MlsSenderKind.member &&
          _matchesCredential(preview.senderCredential, false),
    );
    String? text, replyTo;
    _Map? extra;
    if (kind == 'commit') {
      final commit = preview.stagedCommitInfo;
      _require(
        event['epoch'] == epoch + 1 &&
            preview.messageType == ProcessedMessageType.stagedCommit &&
            commit != null &&
            !commit.selfRemoved &&
            commit.addCredentials.isEmpty &&
            commit.removeIndices.isEmpty &&
            commit.proposals.isEmpty &&
            commit.pskCount == 0 &&
            commit.externalSenders.isEmpty &&
            commit.groupContextExtensions.isEmpty &&
            _matchesCredential(commit.committerCredential, false),
      );
    } else {
      _require(
        kind == 'app' &&
            event['epoch'] == epoch &&
            preview.messageType == ProcessedMessageType.application,
      );
      final content =
          jsonDecode(utf8.decode(preview.applicationMessage!)) as _Map;
      _require(
        content['dm_id'] == dmId &&
            content['op_id'] == event['op_id'] &&
            content['text'] is String,
      );
      text = content['text'] as String;
      replyTo = content['reply'] as String?;
      if (replyTo != null) {
        _require(
          RegExp(r'^[0-9a-f-]{36}/[0-9a-f-]{36}$').hasMatch(replyTo) &&
              (replyTo.startsWith('$deviceId/') ||
                  replyTo.startsWith('$peerDevice/')),
        );
      }
      _require(text.trim().isNotEmpty && utf8.encode(text).length <= 4096);
      extra = content['gr32'] as _Map?;
      if (extra != null) _validateExtra(extra, replyTo);
    }
    await _markDirty();
    await _engine!.processMessage(groupIdBytes: _gid, messageBytes: bytes);
    if (kind == 'commit') {
      _data['epoch'] = event['epoch'];
      await _checkRoster();
    }
    return text == null ? null : (text: text, replyTo: replyTo, extra: extra);
  }

  Future<void> _markDirty() async {
    // SQLCipher and the platform vault are distinct transaction domains.
    // On crashes between these writes, invalidate this session rather than
    // accepting a replay or reconstructing a stale secret from a backup.
    _data['dirty'] = true;
    await _save();
  }
}
