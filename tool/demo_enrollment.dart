part of 'redesign_demo_data.dart';

enum _DemoCodePurpose { registration, recovery }

/// Only fixed fixtures and flow state live here. Never copy form inputs into
/// the demo account, send mail or write an account to local storage.
class _DemoEnrollmentState {
  static const email = 'demo@atlas.invalid';
  static const newPassword = 'atlas1234';
  static const code = '123456';

  String password = 'atlas';
  bool registered = false;
  _DemoCodePurpose? pending;
}

extension _DemoEnrollment on DemoConnection {
  _Json? _enrollmentCommand(String type, _Json fields) {
    const commands = {
      'register',
      'verify_email',
      'resend_code',
      'password_forgot',
      'password_reset',
    };
    if (!commands.contains(type)) return null;

    final state = _demoEnrollment;
    _Json error(String code) => {'type': 'error', 'code': code};
    if (fields['email'] != _DemoEnrollmentState.email) {
      return error('BAD_EMAIL');
    }

    switch (type) {
      case 'register':
        if (fields['nick'] != 'demo') return error('BAD_NICK');
        if ((fields['display_name'] ?? DemoConnection.selfName) !=
            DemoConnection.selfName) {
          return error('BAD_DISPLAY_NAME');
        }
        if (fields['password'] != _DemoEnrollmentState.newPassword) {
          return error('WEAK_PASSWORD');
        }
        if (state.registered) return error('EMAIL_TAKEN');
        state.pending = _DemoCodePurpose.registration;
        return const {'type': 'register_ok', 'verify_required': true};
      case 'resend_code':
        if (state.pending != _DemoCodePurpose.registration) {
          return error('CODE_EXPIRED');
        }
        // The demo always displays the same code, including on resend.
        return const {'type': 'resend_code_ok'};
      case 'password_forgot':
        state.pending = _DemoCodePurpose.recovery;
        return const {'type': 'forgot_ok'};
      case 'verify_email':
      case 'password_reset':
        final reset = type == 'password_reset';
        final purpose = reset
            ? _DemoCodePurpose.recovery
            : _DemoCodePurpose.registration;
        if (state.pending != purpose) return error('CODE_EXPIRED');
        if (fields['code'] != _DemoEnrollmentState.code) {
          return error('BAD_CODE');
        }
        if (reset &&
            fields['new_password'] != _DemoEnrollmentState.newPassword) {
          return error('WEAK_PASSWORD');
        }
        state.pending = null;
        state.password = _DemoEnrollmentState.newPassword;
        if (reset) {
          _demoAccount.sessions.clear();
          _demoAccount.current = null;
          _demoAccount.token = null;
          return const {'type': 'reset_ok'};
        }
        state.registered = true;
        return const {'type': 'verify_email_ok'};
      default:
        return null;
    }
  }
}
