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

/// Auth API over an open [GrchatConnection]. Stateless besides [session].
class AuthRepository {
  AuthRepository(this._conn);
  final GrchatConnection _conn;
  Session? session;
  String? _savedLogin;
  String? _savedPassword;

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
    final r = _ok(
      await _conn.request(
        'login',
        fields: {'login': login, 'password': password},
      ),
    );
    session = Session(
      userId: r['user_id'] as String,
      nick: r['nick'] as String,
      token: r['session_token'] as String,
      sessionId: r['account_v'] == 1 ? r['session_id'] as String? : null,
      profileV2: r['account_profile_v'] == 2,
    );
    // Kept in memory only (never disk): lets reconnects re-auth silently.
    // A server supporting remote revocation must never silently sign a
    // revoked device back in with credentials from memory.
    _savedLogin = session!.sessionId == null ? login : null;
    _savedPassword = session!.sessionId == null ? password : null;
    return session!;
  }

  /// True if the current session still works; re-logins with saved
  /// credentials when the server dropped it (e.g. server restart).
  /// Probes with a real authed call — unknown types bypass auth checks.
  Future<bool> ensureSession() async {
    final s = session;
    if (s == null) return false;
    try {
      final r = await _conn.request(
        'list_my_communities',
        fields: {'session_token': s.token},
      );
      if (r['type'] != 'error') return true;
      if (r['code']?.toString() != 'NOT_AUTHENTICATED') return true;
    } catch (_) {
      return false;
    }
    if (!identical(s, session)) return session != null;
    if (s.sessionId != null) {
      forget();
      return false;
    }
    if (_savedLogin == null || _savedPassword == null) return false;
    try {
      await login(login: _savedLogin!, password: _savedPassword!);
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
    final response = _ok(
      await _conn.request(type, fields: {...fields, 'session_token': s!.token}),
    );
    if (!identical(s, session) || response['type'] != '${type}_ok') {
      throw GrchatException('BAD_RESPONSE');
    }
    return response;
  }

  Future<void> logout() async {
    final s = session;
    try {
      if (s?.sessionId != null) {
        await accountRequest('session_revoke', {'session_id': s!.sessionId});
      }
    } finally {
      if (identical(s, session)) forget();
    }
  }

  void forget() {
    session = null;
    _savedLogin = null;
    _savedPassword = null;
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
