import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/secure/secure_navigation.dart';

void main() {
  test('Inbox flags describe invitations, never verified trust', () {
    expect(SecureEntry.fromFlags(false, true), SecureEntry.incoming);
    expect(SecureEntry.fromFlags(true, false), SecureEntry.waiting);
    expect(SecureEntry.fromFlags(true, true), SecureEntry.registered);
    expect(SecureEntry.fromFlags(false, false), isNull);
    expect(SecureEntry.fromFlags(null, true), isNull);
    expect(SecureEntry.fromFlags(true, 'yes'), isNull);
  });
}
