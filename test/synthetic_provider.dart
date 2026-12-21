import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// SDK method boundary only. No peer connections or device capture.
class SyntheticProvider {
  int created = 0, disposed = 0;
  bool failInstall = false;
  void Function()? onInstall;
  Uint8List? installed;
  Map? options;
  void attach() {
    const channel = MethodChannel('FlutterWebRTC.Method');
    final messenger =
        TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    messenger.setMockMethodCallHandler(channel, (call) async {
      switch (call.method) {
        case 'initialize':
          return null;
        case 'frameCryptorFactoryCreateKeyProvider':
          options = call.arguments['keyProviderOptions'] as Map;
          return {'keyProviderId': 'provider-${++created}'};
        case 'keyProviderSetSharedKey':
          installed = call.arguments['key'] as Uint8List;
          onInstall?.call();
          if (failInstall) {
            throw PlatformException(
              code: 'synthetic',
              message: 'private-marker',
            );
          }
          return null;
        case 'keyProviderDispose':
          disposed++;
          return null;
        default:
          fail('Unexpected WebRTC method ${call.method}');
      }
    });
    addTearDown(() {
      messenger.setMockMethodCallHandler(channel, null);
      installed?.fillRange(0, installed!.length, 0);
    });
  }
}
