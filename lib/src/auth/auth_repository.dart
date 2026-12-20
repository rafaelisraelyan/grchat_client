import '../transport/grchat_connection.dart';

class GrchatException implements Exception {
  GrchatException(this.code, [this.raw]);
  final String code;
  final Map<String, dynamic>? raw;

  @override
  String toString() => 'GrchatException($code)';
}

typedef CaptchaPrompt = Future<String?> Function(String png, bool retry);

typedef ChallengePrompt = Future<String?> Function(CaptchaQuestion question);

class CaptchaQuestion {
  const CaptchaQuestion({
    required this.payload,
    required this.audio,
    required this.canSwitch,
    required this.retry,
  });

  final String payload;
  final bool audio;
  final bool canSwitch;
  final bool retry;

  // This control value is handled locally. It is never sent as an answer.
  static const switchMode = '';
}

class Session {
  Session({
    required this.userId,
    required this.nick,
    required this.token,
    this.sessionId,
    this.profileV2 = false,
  });
  final String userId;
  final String nick;
  final String token;
  final String? sessionId;
  final bool profileV2;
}

Map<String, dynamic> _ok(Map<String, dynamic> r) {
  if (r['type'] == 'error') {
    throw GrchatException(r['code']?.toString() ?? 'UNKNOWN');
  }
  return r;
}

/// Sole owner of credentials and session lifetime for both transports.
class AuthRepository {
  AuthRepository(this._conn);
  final GrchatConnection _conn;
  Session? _session;
  int _revision = 0;
  int? _signingIn;
  ({int revision, int generation, Future<bool> result})? _probe;
  String? _savedLogin;
  String? _savedPassword;

  Session? get session => _session;

  set session(Session? value) {
    _revision++;
    _session = value;
    _savedLogin = null;
    _savedPassword = null;
    _probe = null;
    _signingIn = null;
  }

  bool _active(int revision, int generation) =>
      revision == _revision && generation == _conn.socketGeneration;

  Stream<String> get accountEvents => _conn.pushes
      .map((event) => event['type'])
      .where((type) => type == 'sessions_changed' || type == 'account_changed')
      .cast<String>();

  Stream<ConnStatus> get connectionEvents => _conn.status;

  Future<Map<String, dynamic>> _mailRequest(
    String type,
    Map<String, dynamic> fields,
    CaptchaPrompt? prompt,
    ChallengePrompt? challenge,
  ) async {
    final generation = _conn.socketGeneration;
    var response = await _conn.request(type, fields: fields);
    var retry = false;
    var audio = false;
    while (response['code'] == 'CAPTCHA_REQUIRED' &&
        (prompt != null || challenge != null)) {
      final payload = response[audio ? 'captcha_wav' : 'captcha_png'];
      final id = response['captcha_id'];
      if (payload is! String ||
          payload.isEmpty ||
          payload.length > (audio ? 150000 : 65536) ||
          id is! String) {
        throw GrchatException('BAD_REQUEST');
      }
      final canSwitch = audio || response['captcha_accessible_v'] == 1;
      final answer = challenge == null
          ? await prompt!(payload, retry)
          : await challenge(
              CaptchaQuestion(
                payload: payload,
                audio: audio,
                canSwitch: canSwitch,
                retry: retry,
              ),
            );
      if (answer == null) throw GrchatException('CAPTCHA_CANCELLED');
      if (generation != _conn.socketGeneration) {
        throw GrchatException('CAPTCHA_DISCONNECTED');
      }
      final switching =
          canSwitch &&
          challenge != null &&
          answer == CaptchaQuestion.switchMode;
      if (switching) audio = !audio;
      response = await _conn.request(
        type,
        fields: {
          ...fields,
          if (audio) 'captcha_mode': 'audio',
          if (!switching) ...{'captcha_id': id, 'captcha_answer': answer},
        },
      );
      retry = !switching;
    }
    return _ok(response);
  }

  Future<bool> register({
    required String nick,
    required String email,
    required String password,
    String displayName = '',
    CaptchaPrompt? prompt,
    ChallengePrompt? challenge,
  }) async {
    final r = await _mailRequest(
      'register',
      {
        'nick': nick,
        'email': email,
        'password': password,
        if (displayName.isNotEmpty) 'display_name': displayName,
      },
      prompt,
      challenge,
    );
    return (r['verify_required'] as bool?) ?? false;
  }

  Future<void> verifyEmail({
    required String email,
    required String code,
  }) async {
    _ok(
      await _conn.request(
        'verify_email',
        fields: {'email': email, 'code': code},
      ),
    );
  }

  Future<void> resendCode({
    required String email,
    CaptchaPrompt? prompt,
    ChallengePrompt? challenge,
  }) async {
    await _mailRequest('resend_code', {'email': email}, prompt, challenge);
  }

  Future<Session> login({
    required String login,
    required String password,
  }) async {
    final revision = ++_revision;
    _signingIn = revision;
    try {
      return await _authenticate(
        login,
        password,
        revision,
        _conn.socketGeneration,
      );
    } finally {
      if (_signingIn == revision) _signingIn = null;
    }
  }

  Future<Session> _authenticate(
    String login,
    String password,
    int revision,
    int generation, {
    String? expectedUser,
  }) async {
    final reply = await _conn.request(
      'login',
      fields: {'login': login, 'password': password},
    );
    if (!_active(revision, generation)) throw GrchatException('BAD_RESPONSE');
    final r = _ok(reply);
    final userId = r['user_id'];
    final nick = r['nick'];
    final token = r['session_token'];
    if (r['type'] != 'login_ok' ||
        userId is! String ||
        userId.isEmpty ||
        nick is! String ||
        nick.isEmpty ||
        token is! String ||
        token.isEmpty) {
      throw GrchatException('BAD_RESPONSE');
    }
    if (expectedUser != null && userId != expectedUser) {
      // An old nickname may have been reassigned. Reconnect cannot silently
      // change the active account or continue retrying those credentials.
      forget();
      throw GrchatException('BAD_RESPONSE');
    }
    final id = r['session_id'];
    final legacy = !r.containsKey('account_v') && !r.containsKey('session_id');
    if (!legacy && (r['account_v'] != 1 || id is! String || id.isEmpty)) {
      // Missing revocation metadata cannot turn a modern session into a
      // legacy session that keeps the password around for silent sign-in.
      throw GrchatException('BAD_RESPONSE');
    }
    final next = Session(
      userId: userId,
      nick: nick,
      token: token,
      sessionId: legacy ? null : id as String,
      profileV2: r['account_profile_v'] == 2,
    );
    session = next;
    // Kept in memory only (never disk): lets reconnects re-auth silently.
    // A server supporting remote revocation must never silently sign a
    // revoked device back in with credentials from memory.
    _savedLogin = next.sessionId == null ? login : null;
    _savedPassword = next.sessionId == null ? password : null;
    return next;
  }

  /// True if the current session still works; re-logins with saved
  /// credentials when the server dropped it (e.g. server restart).
  /// Probes with a real authed call — unknown types bypass auth checks.
  Future<bool> ensureSession() {
    final s = session;
    if (s == null || _signingIn != null) return Future.value(false);
    final revision = _revision;
    final generation = _conn.socketGeneration;
    final current = _probe;
    if (current != null &&
        current.revision == revision &&
        current.generation == generation) {
      return current.result;
    }
    final result = _ensure(s, revision, generation);
    _probe = (revision: revision, generation: generation, result: result);
    return result.whenComplete(() {
      if (identical(_probe?.result, result)) _probe = null;
    });
  }

  Future<bool> _ensure(Session s, int revision, int generation) async {
    try {
      final r = await _conn.request(
        'list_my_communities',
        fields: {'session_token': s.token},
      );
      if (!_active(revision, generation)) return false;
      if (r['type'] != 'error') return true;
      if (r['code']?.toString() != 'NOT_AUTHENTICATED') return true;
    } catch (_) {
      return false;
    }
    if (s.sessionId != null) {
      forget();
      return false;
    }
    if (_savedLogin == null || _savedPassword == null) return false;
    try {
      await _authenticate(
        _savedLogin!,
        _savedPassword!,
        revision,
        generation,
        expectedUser: s.userId,
      );
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<Map<String, dynamic>> accountRequest(
    String type, [
    Map<String, dynamic> fields = const {},
  ]) async {
    final s = session;
    if (s?.sessionId == null) throw GrchatException('NOT_AUTHENTICATED');
    final revision = _revision;
    final generation = _conn.socketGeneration;
    final response = _ok(
      await _conn.request(type, fields: {...fields, 'session_token': s!.token}),
    );
    if (!_active(revision, generation) || response['type'] != '${type}_ok') {
      throw GrchatException('BAD_RESPONSE');
    }
    return response;
  }

  Future<void> logout() async {
    final s = session;
    final revision = ++_revision;
    try {
      if (s?.sessionId != null) {
        await accountRequest('session_revoke', {'session_id': s!.sessionId});
      }
    } finally {
      if (_revision == revision) forget();
    }
  }

  void forget() {
    session = null;
  }

  Future<void> forgot({
    required String email,
    CaptchaPrompt? prompt,
    ChallengePrompt? challenge,
  }) async {
    await _mailRequest('password_forgot', {'email': email}, prompt, challenge);
  }

  Future<void> reset({
    required String email,
    required String code,
    required String newPassword,
  }) async {
    _ok(
      await _conn.request(
        'password_reset',
        fields: {'email': email, 'code': code, 'new_password': newPassword},
      ),
    );
  }
}
