import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../app/appearance.dart' show isolatedStartupCheck;
import '../app/providers.dart';
import '../app/theme.dart';
import '../settings/theme_picker.dart';
import '../widgets/action_hints.dart';
import '../widgets/atlas_motion.dart';
import '../widgets/code_input.dart';
import '../widgets/connection_banner.dart';
import 'auth_repository.dart';
import 'captcha_dialog.dart';
import 'welcome_canvas.dart';

// Optional instructions for isolated demonstrations. The ordinary client
// receives no fixture data, and its forms and validation remain unchanged.
typedef AuthHints = ({
  String login,
  String register,
  String address,
  String code,
  String reset,
});
final authHintsProvider = Provider<AuthHints? Function()?>((ref) => null);

enum _Mode { login, register, code, resetRequest, resetConfirm }

final _resetOnLogin = Provider((ref) {
  final request = ValueNotifier(false);
  ref.onDispose(request.dispose);
  return request;
});

void requestPasswordResetOnLogin(WidgetRef ref) =>
    ref.read(_resetOnLogin).value = true;

const _errText = <String, String>{
  'BAD_ENDPOINT':
      'Открой настройки подключения и проверь адрес сервера и порт.',
  'BAD_CREDENTIALS': 'Неверный логин или пароль',
  'EMAIL_NOT_VERIFIED': 'Почта не подтверждена — введи код из письма',
  'NICK_TAKEN': 'Такой ник уже занят',
  'EMAIL_TAKEN': 'Такая почта уже зарегистрирована',
  'BAD_DISPLAY_NAME': 'Имя должно быть не длиннее 48 символов',
  'REGISTRATION_CLOSED': 'Сейчас регистрация доступна только по приглашению.',
  'CAPTCHA_DISCONNECTED': 'Соединение прервано. Пройди проверку ещё раз.',
  'MAIL_UNAVAILABLE': 'Письмо не отправлено. Повтори попытку позже.',
  'BAD_NICK': 'Ник: 3–24 символа (латиница, цифры, _ .)',
  'BAD_EMAIL': 'Проверь почту',
  'WEAK_PASSWORD': 'Пароль короче 8 символов',
  'BAD_CODE': 'Неверный код',
  'CODE_EXPIRED': 'Срок действия кода истёк. Запроси новый код.',
  'RESEND_COOLDOWN': 'Подожди минуту перед повторной отправкой',
  'RATE_LIMITED': 'Слишком часто, подожди немного',
};

/// Connection failures map to plain phrases — no raw exceptions in the UI.
/// TLS is the only mode, so a server without TLS reads as exactly that.
String connectErrorText(Object e) {
  // Certificate failures arrive as HandshakeException too: check the text
  // first so an untrusted cert is not reported as "no TLS on the server".
  final s = e.toString().toLowerCase();
  if (s.contains('certificate') ||
      s.contains('issuer') ||
      s.contains('verify')) {
    return 'Сертификат сервера не доверенный';
  }
  if (e is HandshakeException) {
    return 'Сервер не поддерживает защищённое соединение';
  }
  return 'Нет соединения с сервером';
}

class AuthScreen extends ConsumerStatefulWidget {
  const AuthScreen({super.key});

  static const formKey = ValueKey('auth-form');

  @override
  ConsumerState<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends ConsumerState<AuthScreen> {
  static const _environment = String.fromEnvironment(
    'GRCHAT_ENV',
    defaultValue: 'dev',
  );
  static const _configuredHost = String.fromEnvironment('GRCHAT_HOST');
  static const _configuredPort = int.fromEnvironment(
    'GRCHAT_PORT',
    defaultValue: 8443,
  );
  static const _development = _environment == 'dev';
  bool _connectionVisible = false;
  bool _endpointEdited = false;
  _Mode _mode = _Mode.login;
  final _login = TextEditingController();
  final _nick = TextEditingController();
  final _displayName = TextEditingController();
  final _email = TextEditingController();
  final _loginPassword = TextEditingController();
  final _registerPassword = TextEditingController();
  final _verificationCode = TextEditingController();
  final _recoveryEmail = TextEditingController();
  final _resetCode = TextEditingController();
  final _newPassword = TextEditingController();
  final _host = TextEditingController(
    text: _configuredHost.isNotEmpty
        ? _configuredHost
        : _development
        ? '127.0.0.1'
        : '',
  );
  final _port = TextEditingController(text: _configuredPort.toString());
  String? _error;
  String? _status;
  bool _busy = false;
  Timer? _cooldownTicker;
  final _resendCooldowns = <_Mode, ({String email, int untilTick})>{};

  @override
  void initState() {
    super.initState();
    final reset = ref.read(_resetOnLogin);
    if (reset.value) {
      reset.value = false;
      _mode = _Mode.resetRequest;
    }
    if (isolatedStartupCheck || !_development || _configuredHost.isNotEmpty) {
      return;
    }
    () async {
      try {
        final prefs = await SharedPreferences.getInstance();
        final h = prefs.getString('server_host');
        final p = prefs.getInt('server_port');
        if (!mounted || _endpointEdited || _busy) return;
        if (h != null && h.isNotEmpty) _host.text = h;
        // TLS is the only mode now. Drop the obsolete toggle key and
        // migrate a saved plaintext port (8181) to the TLS one.
        await prefs.remove('server_tls');
        if (!mounted ||
            _endpointEdited ||
            _busy ||
            const bool.hasEnvironment('GRCHAT_PORT')) {
          return;
        }
        if (p != null && p != 8181) _port.text = p.toString();
        if (p == 8181) {
          _port.text = '8443';
          await prefs.setInt('server_port', 8443);
        }
      } catch (_) {}
    }();
  }

  @override
  void dispose() {
    _cooldownTicker?.cancel();
    _login.dispose();
    _nick.dispose();
    _displayName.dispose();
    _email.dispose();
    _loginPassword.dispose();
    _registerPassword.dispose();
    _verificationCode.dispose();
    _recoveryEmail.dispose();
    _resetCode.dispose();
    _newPassword.dispose();
    _host.dispose();
    _port.dispose();
    super.dispose();
  }

  void _editEndpoint(String _) {
    if (_endpointEdited) return;
    _endpointEdited = true;
    _loginPassword.clear();
    _registerPassword.clear();
    _newPassword.clear();
    _verificationCode.clear();
    _resetCode.clear();
    _resendCooldowns.clear();
  }

  Future<void> _connect() async {
    final host = _host.text.trim();
    final port = int.tryParse(_port.text.trim());
    if (host.isEmpty ||
        host.contains(RegExp(r'[\s/@]')) ||
        port == null ||
        port < 1 ||
        port > 65535 ||
        !const {'dev', 'staging', 'beta'}.contains(_environment)) {
      if (_development) setState(() => _connectionVisible = true);
      throw GrchatException('BAD_ENDPOINT');
    }
    final conn = ref.read(connectionProvider);
    final endpoint = Uri(
      scheme: 'tls',
      host: host.toLowerCase(),
      port: port,
    ).authority;
    if (conn.cacheEndpoint != null && conn.cacheEndpoint != endpoint) {
      await conn.dispose();
    }
    if (!mounted) return;
    if (!conn.isOpen) {
      await conn.connect(host, port);
    }
    _endpointEdited = false;
    if (!_development || _configuredHost.isNotEmpty || isolatedStartupCheck) {
      return;
    }
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('server_host', host);
      await prefs.setInt('server_port', port);
    } catch (_) {}
  }

  Future<String?> _captcha(CaptchaQuestion question) async {
    if (!mounted) return null;
    return showDialog<String>(
      context: context,
      builder: (context) => CaptchaDialog(question: question),
    );
  }

  void _startCooldown(_Mode mode, String email) {
    final ticker = _cooldownTicker ??= Timer.periodic(
      const Duration(seconds: 1),
      (timer) => setState(() {
        _resendCooldowns.removeWhere((_, c) => c.untilTick <= timer.tick);
        if (_resendCooldowns.isEmpty) {
          timer.cancel();
          _cooldownTicker = null;
        }
      }),
    );
    _resendCooldowns[mode] = (
      email: email.toLowerCase(),
      untilTick: ticker.tick + 60,
    );
  }

  int _remaining(_Mode mode, String email) {
    final cooldown = _resendCooldowns[mode];
    if (cooldown == null || cooldown.email != email.trim().toLowerCase()) {
      return 0;
    }
    return cooldown.untilTick - (_cooldownTicker?.tick ?? 0);
  }

  void _showMode(_Mode mode, {String? status}) {
    FocusScope.of(context).unfocus();
    switch (_mode) {
      case _Mode.login:
        _loginPassword.clear();
      case _Mode.register:
        _registerPassword.clear();
      case _Mode.code:
        _verificationCode.clear();
      case _Mode.resetConfirm:
        _resetCode.clear();
        _newPassword.clear();
      case _Mode.resetRequest:
        break;
    }
    setState(() {
      _mode = mode;
      _error = null;
      _status = status;
    });
  }

  void _beginVerification() {
    final login = _login.text.trim();
    if (_email.text.trim().isEmpty && login.contains('@')) _email.text = login;
    _showMode(_Mode.code);
  }

  void _beginRecovery() {
    final login = _login.text.trim();
    if (login.contains('@')) _recoveryEmail.text = login;
    _showMode(_Mode.resetRequest);
  }

  void _showError(String error) => setState(() {
    _error = error;
    _status = null;
  });

  bool _hasEmail(String email) {
    if (email.isNotEmpty) return true;
    _showError('Укажи адрес почты.');
    return false;
  }

  bool _hasCode(String code) {
    if (code.length == CodeInput.length) return true;
    _showError('Введи шесть цифр из письма.');
    return false;
  }

  void _editCodeAddress(String _) {
    final code = _mode == _Mode.code ? _verificationCode : _resetCode;
    code.clear();
    setState(() {
      _error = null;
      _status = null;
    });
  }

  Future<void> _run(Future<void> Function(AuthRepository) action) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _status = null;
    });
    try {
      await _connect();
      if (!mounted) return;
      await action(ref.read(authRepositoryProvider));
    } on GrchatException catch (e) {
      if (e.code == 'CAPTCHA_CANCELLED') return;
      // Raw server codes never reach the user; unknown ones degrade to a
      // generic phrase instead of leaking internals (§54).
      if (mounted) _showError(_errText[e.code] ?? 'Не вышло, попробуй ещё раз');
    } catch (e) {
      if (mounted) _showError(connectErrorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final session = ref.watch(sessionProvider);
    final hints = ref.watch(authHintsProvider)?.call();
    if (session != null) {
      return Scaffold(
        body: Center(
          child: Text('Привет, ${session.nick}! Чат — следующим шагом.'),
        ),
      );
    }
    final colors = GrchatColors.of(context);
    return Scaffold(
      body: SafeArea(
        child: Column(
          children: [
            const ConnectionBanner(),
            Expanded(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final wide =
                      constraints.maxWidth >= 900 &&
                      constraints.maxHeight >= 440;
                  return Row(
                    children: [
                      if (wide)
                        Expanded(child: _SignInIdentity(colors: colors)),
                      Expanded(
                        child: Center(
                          child: Container(
                            constraints: const BoxConstraints(maxWidth: 478),
                            margin: EdgeInsets.all(wide ? 16 : 0),
                            decoration: wide
                                ? BoxDecoration(
                                    color: colors.bgSidebar,
                                    border: Border.all(
                                      color: colors.borderSubtle,
                                    ),
                                    borderRadius: BorderRadius.circular(24),
                                  )
                                : null,
                            child: AtlasEnter(
                              ms: 250,
                              trigger: _mode,
                              alpha: 0,
                              offset: const Offset(0, 7),
                              child: ListView(
                                key: AuthScreen.formKey,
                                shrinkWrap: true,
                                padding: const EdgeInsets.all(28),
                                children: [
                                  if (!wide) ...[
                                    const Align(
                                      alignment: Alignment.centerLeft,
                                      child: _Logo(),
                                    ),
                                    const SizedBox(height: 18),
                                  ],
                                  Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          _title(),
                                          style: TextStyle(
                                            color: colors.textPrimary,
                                            fontSize:
                                                wide &&
                                                    constraints.maxWidth >= 1020
                                                ? 34
                                                : 26,
                                            fontWeight: FontWeight.w700,
                                            letterSpacing: -.7,
                                          ),
                                        ),
                                      ),
                                      if (_development)
                                        IconButton(
                                          style: IconButton.styleFrom(
                                            minimumSize: const Size(44, 44),
                                            visualDensity:
                                                VisualDensity.standard,
                                          ),
                                          key: const ValueKey(
                                            'auth.connection',
                                          ),
                                          tooltip: 'Настройки подключения',
                                          icon: const Icon(Icons.tune_rounded),
                                          isSelected: _connectionVisible,
                                          onPressed: _busy
                                              ? null
                                              : () => setState(
                                                  () => _connectionVisible =
                                                      !_connectionVisible,
                                                ),
                                        ),
                                      IconButton(
                                        style: IconButton.styleFrom(
                                          minimumSize: const Size(44, 44),
                                          visualDensity: VisualDensity.standard,
                                        ),
                                        tooltip: 'Выбрать цветовую тему',
                                        icon: const Icon(
                                          Icons.brightness_6_outlined,
                                        ),
                                        onPressed: () =>
                                            ThemePicker.show(context),
                                      ).labelOnly,
                                    ],
                                  ),
                                  const SizedBox(height: 24),
                                  if (hints != null &&
                                      _mode != _Mode.code &&
                                      _mode != _Mode.resetConfirm)
                                    Padding(
                                      padding: const EdgeInsets.only(
                                        bottom: 12,
                                      ),
                                      child: Text(
                                        switch (_mode) {
                                          _Mode.login => hints.login,
                                          _Mode.register => hints.register,
                                          _ => hints.address,
                                        },
                                        style: TextStyle(
                                          color: colors.textSecondary,
                                        ),
                                      ),
                                    ),
                                  ..._modeFields(colors, hints),
                                  if (_error != null || _status != null) ...[
                                    const SizedBox(height: 8),
                                    AtlasEnter(
                                      ms: 175,
                                      trigger: (_error, _status),
                                      offset: const Offset(0, 8),
                                      alpha: 0,
                                      child: Semantics(
                                        liveRegion: true,
                                        child: Text(
                                          (_error ?? _status)!,
                                          style: TextStyle(
                                            color: _error != null
                                                ? colors.danger
                                                : colors.textMuted,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                  if (_connectionVisible) ...[
                                    const SizedBox(height: 12),
                                    Row(
                                      children: [
                                        Expanded(
                                          flex: 3,
                                          child: _field(
                                            _host,
                                            'Сервер',
                                            keyboard: TextInputType.url,
                                            showLabel: true,
                                            onChanged: _editEndpoint,
                                          ),
                                        ),
                                        const SizedBox(width: 8),
                                        Expanded(
                                          child: _field(
                                            _port,
                                            'Порт',
                                            keyboard: TextInputType.number,
                                            showLabel: true,
                                            onChanged: _editEndpoint,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ],
                                  const SizedBox(height: 16),
                                  AtlasInteraction(
                                    child: AtlasPart(
                                      ms: 180,
                                      press: .986,
                                      offset: const Offset(0, -1),
                                      child: FilledButton(
                                        style: FilledButton.styleFrom(
                                          minimumSize: const Size(44, 44),
                                          visualDensity: VisualDensity.standard,
                                        ),
                                        key: const ValueKey(
                                          'registration.submit',
                                        ),
                                        onPressed: _canSubmit ? _submit : null,
                                        child: Text(
                                          _busy ? '...' : _submitLabel(),
                                        ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 8),
                                  ..._switchLinks(colors),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  bool get _canSubmit =>
      !_busy &&
      (_mode != _Mode.resetRequest ||
          _remaining(_Mode.resetConfirm, _recoveryEmail.text) <= 0);

  String _title() => switch (_mode) {
    _Mode.login => 'С возвращением',
    _Mode.register => 'Создать аккаунт',
    _Mode.code => 'Код из письма',
    _Mode.resetRequest => 'Восстановление пароля',
    _Mode.resetConfirm => 'Новый пароль',
  };

  String _submitLabel() => switch (_mode) {
    _Mode.login => 'Войти',
    _Mode.register => 'Зарегистрироваться',
    _Mode.code => 'Подтвердить',
    _Mode.resetRequest => 'Получить код',
    _Mode.resetConfirm => 'Сбросить пароль',
  };

  List<Widget> _modeFields(GrchatColors colors, AuthHints? hints) =>
      switch (_mode) {
        _Mode.login => [
          _field(_login, 'ник или почта'),
          const SizedBox(height: 8),
          _field(_loginPassword, 'пароль', secret: true),
        ],
        _Mode.register => [
          _field(_nick, 'ник'),
          const SizedBox(height: 8),
          _field(_displayName, 'имя (необязательно)'),
          const SizedBox(height: 8),
          _field(_email, 'почта', keyboard: TextInputType.emailAddress),
          const SizedBox(height: 8),
          _field(_registerPassword, 'пароль (мин. 8)', secret: true),
        ],
        _Mode.code => [
          _field(
            _email,
            'почта',
            keyboard: TextInputType.emailAddress,
            onChanged: _editCodeAddress,
          ),
          Padding(
            padding: const EdgeInsets.symmetric(vertical: 8),
            child: Text(
              hints?.code ?? 'Срок действия кода — 20 минут с момента запроса. После повтора действует новый код. Письма могут прийти в другом порядке.',
              style: TextStyle(color: colors.textMuted),
            ),
          ),
          CodeInput(
            key: ObjectKey(_verificationCode),
            controller: _verificationCode,
            label: 'Код подтверждения',
            readOnly: _busy,
            onSubmitted: _submit,
          ),
        ],
        _Mode.resetRequest => [
          Text(
            'Укажи почту аккаунта, чтобы запросить код.',
            style: TextStyle(color: colors.textMuted),
          ),
          const SizedBox(height: 8),
          _field(
            _recoveryEmail,
            'почта',
            keyboard: TextInputType.emailAddress,
            onChanged: _editCodeAddress,
          ),
        ],
        _Mode.resetConfirm => [
          Text(
            hints?.reset ?? 'Срок действия кода — 20 минут с момента запроса. После повтора действует новый код.',
            style: TextStyle(color: colors.textMuted),
          ),
          const SizedBox(height: 8),
          _field(
            _recoveryEmail,
            'почта',
            keyboard: TextInputType.emailAddress,
            onChanged: _editCodeAddress,
          ),
          const SizedBox(height: 8),
          CodeInput(
            key: ObjectKey(_resetCode),
            controller: _resetCode,
            label: 'Код восстановления',
            readOnly: _busy,
          ),
          const SizedBox(height: 8),
          _field(_newPassword, 'новый пароль', secret: true),
        ],
      };

  Widget _link(String label, VoidCallback action) => TextButton(
    style: TextButton.styleFrom(
      minimumSize: const Size(44, 44),
      visualDensity: VisualDensity.standard,
    ),
    onPressed: _busy
        ? null
        : () {
            if (!_busy) action();
          },
    child: Text(label),
  );

  Widget _cooldownHint(int seconds, GrchatColors colors) => Padding(
    padding: const EdgeInsets.symmetric(vertical: 8),
    child: Text(
      'Повторная отправка через $seconds с',
      textAlign: TextAlign.center,
      style: TextStyle(color: colors.textMuted),
    ),
  );

  Widget _resendLink(GrchatColors colors, {required bool recovery}) {
    final mode = recovery ? _Mode.resetConfirm : _Mode.code;
    final email = (recovery ? _recoveryEmail : _email).text;
    final remaining = _remaining(mode, email);
    return remaining > 0
        ? _cooldownHint(remaining, colors)
        : _link(
            'Отправить код ещё раз',
            () => _requestCode(recovery: recovery),
          );
  }

  List<Widget> _switchLinks(GrchatColors colors) {
    final remaining = _remaining(_Mode.resetConfirm, _recoveryEmail.text);
    return switch (_mode) {
      _Mode.login => [
        _link(
          'Нет аккаунта? Зарегистрироваться',
          () => _showMode(_Mode.register),
        ),
        _link('Забыл пароль', _beginRecovery),
        _link('Есть код из письма', _beginVerification),
      ],
      _Mode.register => [
        _link('Уже есть аккаунт? Войти', () => _showMode(_Mode.login)),
        _link('Есть код из письма', _beginVerification),
      ],
      _Mode.code => [
        _resendLink(colors, recovery: false),
        _link(
          'Не та почта? Назад к регистрации',
          () => _showMode(_Mode.register),
        ),
        _link('Назад ко входу', () => _showMode(_Mode.login)),
      ],
      _Mode.resetRequest => [
        if (remaining > 0) _cooldownHint(remaining, colors),
        _link('У меня уже есть код', () => _showMode(_Mode.resetConfirm)),
        _link('Назад ко входу', () => _showMode(_Mode.login)),
      ],
      _Mode.resetConfirm => [
        _resendLink(colors, recovery: true),
        _link('Назад ко входу', () => _showMode(_Mode.login)),
      ],
    };
  }

  void _requestCode({required bool recovery}) {
    final mode = recovery ? _Mode.resetConfirm : _Mode.code;
    final email = (recovery ? _recoveryEmail : _email).text.trim();
    if (_busy || !_hasEmail(email) || _remaining(mode, email) > 0) return;
    _run((repository) async {
      if (recovery) {
        await repository.forgot(email: email, challenge: _captcha);
      } else {
        await repository.resendCode(email: email, challenge: _captcha);
      }
      if (!mounted) return;
      _startCooldown(mode, email);
      final status = ref.read(authHintsProvider) != null
          ? null
          : recovery
          ? 'Если аккаунт зарегистрирован, проверь почту $email.'
          : 'Проверь почту $email. Письмо может прийти не сразу.';
      if (_mode == _Mode.resetRequest) {
        _showMode(_Mode.resetConfirm, status: status);
      } else {
        (recovery ? _resetCode : _verificationCode).clear();
        setState(() => _status = status);
      }
    });
  }

  void _submit() {
    if (!_canSubmit) return;
    switch (_mode) {
      case _Mode.login:
        _run((r) async {
          final session = await r.login(
            login: _login.text.trim(),
            password: _loginPassword.text,
          );
          if (mounted) ref.read(sessionProvider.notifier).set(session);
        });
      case _Mode.register:
        final email = _email.text.trim();
        _run((r) async {
          final needVerify = await r.register(
            nick: _nick.text.trim(),
            email: email,
            password: _registerPassword.text,
            displayName: _displayName.text.trim(),
            challenge: _captcha,
          );
          if (mounted && needVerify) {
            _email.text = email;
            _startCooldown(_Mode.code, email);
            _showMode(
              _Mode.code,
              status: ref.read(authHintsProvider) != null
                  ? null
                  : 'Проверь почту $email. Письмо может прийти не сразу.',
            );
          }
        });
      case _Mode.code:
        final email = _email.text.trim();
        final code = _verificationCode.text;
        if (!_hasEmail(email) || !_hasCode(code)) return;
        _run((r) async {
          await r.verifyEmail(email: email, code: code);
          if (mounted) {
            if (_login.text.trim().isEmpty) _login.text = email;
            _showMode(_Mode.login, status: 'Почта подтверждена.');
          }
        });
      case _Mode.resetRequest:
        _requestCode(recovery: true);
      case _Mode.resetConfirm:
        final email = _recoveryEmail.text.trim();
        final code = _resetCode.text;
        final password = _newPassword.text;
        if (!_hasEmail(email) || !_hasCode(code)) return;
        if (password.isEmpty) {
          _showError('Укажи новый пароль.');
          return;
        }
        _run((r) async {
          await r.reset(email: email, code: code, newPassword: password);
          if (mounted) {
            _login.text = email;
            _showMode(
              _Mode.login,
              status: 'Пароль обновлён. Войди с новым паролем.',
            );
          }
        });
    }
  }

  Widget _field(
    TextEditingController c,
    String hint, {
    bool secret = false,
    TextInputType keyboard = TextInputType.text,
    bool showLabel = false,
    ValueChanged<String>? onChanged,
  }) {
    return TextField(
      key: ObjectKey(c),
      controller: c,
      readOnly: _busy,
      obscureText: secret,
      keyboardType: keyboard,
      decoration: InputDecoration(
        labelText: showLabel ? hint : null,
        hintText: showLabel ? null : hint,
        border: const OutlineInputBorder(),
        contentPadding: const EdgeInsets.symmetric(
          horizontal: 14,
          vertical: 12,
        ),
      ),
      onSubmitted: (_) => _submit(),
      onChanged: onChanged,
    );
  }
}

class _SignInIdentity extends StatelessWidget {
  const _SignInIdentity({required this.colors});

  final GrchatColors colors;

  @override
  Widget build(BuildContext context) => Padding(
    padding: const EdgeInsets.all(12),
    child: DecoratedBox(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: colors.bgRail,
      ),
      child: Stack(
        fit: StackFit.expand,
        children: [
          AtlasEnter(
            ms: 520,
            curve: const Cubic(.23, .82, .22, 1),
            offset: const Offset(0, 12),
            scale: .98,
            alpha: 0,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(20),
              child: const WelcomeCanvas(),
            ),
          ),
          Padding(
            padding: const EdgeInsets.all(38),
            child: Align(
              alignment: Alignment.bottomLeft,
              child: Wrap(
                direction: Axis.vertical,
                spacing: 10,
                children: [
                  const AtlasEnter(
                    ms: 520,
                    delay: 220,
                    curve: Cubic(.23, .82, .22, 1),
                    offset: Offset(0, 12),
                    scale: .98,
                    alpha: 0,
                    child: _Logo(),
                  ),
                  AtlasEnter(
                    ms: 520,
                    delay: 440,
                    curve: const Cubic(.23, .82, .22, 1),
                    offset: const Offset(0, 12),
                    scale: .98,
                    alpha: 0,
                    child: Text(
                      'GRChat',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w800,
                        fontSize: 50,
                        letterSpacing: -1.7,
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    ),
  );
}

class _Logo extends StatelessWidget {
  const _Logo();

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    return CircleAvatar(
      radius: 30,
      backgroundColor: colors.accent,
      child: Icon(Icons.graphic_eq_rounded, size: 40, color: colors.onAccent),
    );
  }
}
