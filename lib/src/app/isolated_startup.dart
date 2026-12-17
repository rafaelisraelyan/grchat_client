import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../transport/grchat_connection.dart';
import '../transport/server_sign.dart';
import 'appearance.dart';

/// Public, build-pinned test material only. Normal launches (and every
/// release) use the default provider and the original production trust roots.
/// This extends the Windows ZIP smoke check through authenticated navigation.
GrchatConnection? isolatedStartupConnection() {
  const ca = String.fromEnvironment('GRCHAT_ISOLATED_CA');
  const signer = String.fromEnvironment('GRCHAT_ISOLATED_SIGNER');
  if (!kDebugMode ||
      !Platform.isWindows ||
      !isolatedStartupCheck ||
      ca.isEmpty ||
      signer.isEmpty) {
    return null;
  }
  final context = SecurityContext()
    ..setTrustedCertificatesBytes(base64Decode(ca));
  // Keep the installed workspace, drafts and local settings untouched.
  // ignore: invalid_use_of_visible_for_testing_member
  SharedPreferences.setMockInitialValues({});
  return GrchatConnection(
    connector: (host, port) {
      if (host != '127.0.0.1' || port != 58443) {
        throw const SocketException('Isolated ZIP check requires loopback');
      }
      return SecureSocket.connect(host, port, context: context);
    },
    verifier: (line) async =>
        await checkServerSig(line, signer) == ServerSigCheck.ok
        ? ServerSigCheck.ok
        : ServerSigCheck.bad,
  );
}
