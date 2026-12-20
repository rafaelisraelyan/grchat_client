import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/native_core/native_connection.dart';
import 'package:grchat_client/src/native_core/windows_library.dart';
import 'package:openmls/openmls.dart';
import 'package:path/path.dart' as p;

void main() {
  group('Windows native library paths', () {
    late Directory temporary;
    late Directory assets;
    late File manifest;
    late String expected;

    setUp(() async {
      temporary = await Directory.systemTemp.createTemp('grchat-path-');
      assets = await Directory(p.join(temporary.path, 'unit_test_assets'))
          .create();
      manifest = File(p.join(assets.path, 'NativeAssetsManifest.json'));
      expected = p.join(
        temporary.path,
        'native_assets',
        'windows',
        'openmls_frb.dll',
      );
    });

    tearDown(() => temporary.delete(recursive: true));

    test('selecting a transport never initializes the research runtime', () {
      expect(Openmls.isInitialized, isFalse);
      final connection = applicationConnection();
      expect(connection.isOpen, isFalse);
      expect(Openmls.isInitialized, isFalse);
      addTearDown(connection.dispose);
    });

    test('only the exact absolute Flutter test asset is accepted', () async {
      Future<String> read() =>
          WindowsLibrary.research.testAssetPath(assets.path);
      Future<void> put(Object entry) => manifest.writeAsString(
        jsonEncode({
          'native-assets': {
            'windows_x64': {'package:openmls/openmls': entry},
          },
        }),
      );

      await expectLater(read(), throwsStateError);
      for (final entry in [
        ['relative', expected],
        ['absolute', 'openmls_frb.dll'],
        ['absolute', p.join(temporary.path, 'openmls_frb.dll')],
        [
          'absolute',
          p.join(
            temporary.path,
            'native_assets',
            'windows',
            'grchat_bridge.dll',
          ),
        ],
        ['absolute', expected, 'extra'],
      ]) {
        await put(entry);
        await expectLater(read(), throwsStateError);
      }
      await put(['absolute', expected]);
      expect(await read(), expected);
    });

    for (final module in WindowsLibrary.values) {
      test(
        'no fallback for missing, relative, wrong or invalid ${module.name} DLL',
        () async {
          var calls = 0;
          Future<void> load(String path) async {
            calls++;
          }

          final file = File(p.join(temporary.path, module.fileName));
          for (final path in [
            file.path,
            module.fileName,
            p.join(temporary.path, 'other.dll'),
            p.join(temporary.path, 'nested', '..', module.fileName),
            p.join(temporary.path, '\x00', module.fileName),
          ]) {
            await expectLater(
              module.initializeTestFile(path, load),
              throwsStateError,
            );
          }
          await file.writeAsBytes([1, 2, 3]);
          await expectLater(
            module.initializeTestFile(file.path, load),
            throwsStateError,
          );
          expect(calls, 0);
          expect(Openmls.isInitialized, isFalse);
        },
      );
    }
  }, skip: !Platform.isWindows);
}
