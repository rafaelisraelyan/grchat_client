// PlatformFile exposes XFile through the existing file picker dependency.
// ignore: depend_on_referenced_packages
import 'package:cross_file/cross_file.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:grchat_client/src/app/appearance.dart';
import 'package:grchat_client/src/app/custom_theme.dart';
import 'package:grchat_client/src/app/theme.dart';
import 'package:grchat_client/src/settings/theme_editor.dart';

import 'find_action_hint.dart';

final class _ThemeFile extends PlatformFile {
  _ThemeFile(Uint8List bytes)
    : xFile = XFile.fromData(bytes, name: 'theme.json'),
      _size = bytes.length;

  final int _size;
  @override
  final XFile xFile;
  @override
  String get name => 'theme.json';
  @override
  Uri get uri => Uri(scheme: 'memory', path: name);
  @override
  int lengthSync() => _size;
  @override
  Future<int> length() => xFile.length();
  @override
  Future<Uint8List> readAsBytes() => xFile.readAsBytes();
  @override
  Stream<Uint8List> readAsByteStream() => xFile.openRead();
}

class _Picker extends FilePickerPlatform {
  PlatformFile? next;
  Uint8List? exported;

  @override
  Future<List<PlatformFile>> pickFiles({
    String? dialogTitle,
    String? initialDirectory,
    FileType type = FileType.any,
    List<String>? allowedExtensions,
    Function(FilePickerStatus)? onFileLoading,
    int compressionQuality = 0,
    AndroidOptions androidOptions = const AndroidOptions(),
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async => [?next];

  @override
  Future<Uri?> saveFile({
    required String fileName,
    required Uint8List bytes,
    required String mimeType,
    String? dialogTitle,
    String? initialDirectory,
    Function(FilePickerStatus)? onFileSaving,
    List<String>? allowedExtensions,
    DarwinOptions darwinOptions = const DarwinOptions(),
    WindowsOptions windowsOptions = const WindowsOptions(),
    LinuxOptions linuxOptions = const LinuxOptions(),
    WebOptions webOptions = const WebOptions(),
  }) async {
    expect(darwinOptions.saveExtensions, ['json']);
    expect(windowsOptions.saveExtensions, ['json']);
    expect(linuxOptions.saveExtensions, ['json']);
    exported = bytes;
    return Uri(scheme: 'memory', path: fileName);
  }
}

final _name = find.byKey(const ValueKey('theme-editor-name'));
final _accent = find.byKey(const ValueKey('theme-editor-accent'));

Future<void> _open(WidgetTester tester, ProviderContainer container) async {
  tester.view.physicalSize = const Size(560, 720);
  tester.view.devicePixelRatio = 1;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(
    UncontrolledProviderScope(
      container: container,
      child: MaterialApp(
        theme: grchatLight,
        home: Builder(
          builder: (context) => Scaffold(
            body: TextButton(
              onPressed: () => ThemeEditor.show(context),
              child: const Text('Открыть редактор'),
            ),
          ),
        ),
      ),
    ),
  );
  await _press(tester, find.text('Открыть редактор'));
}

Future<void> _press(WidgetTester tester, Finder target) async {
  await tester.ensureVisible(target);
  await tester.tap(target);
  await tester.pumpAndSettle();
}

void main() {
  testWidgets(
    'VIS-02 an import is undoable without changing the applied theme',
    (tester) async {
      final active = CustomTheme(
        name: 'Текущая',
        base: ThemeBase.jade,
        accent: const Color(0xFF9EDEC3),
        depth: 80,
      );
      final imported = CustomTheme(
        name: 'Импорт',
        base: ThemeBase.cherry,
        accent: const Color(0xFFDBA0BD),
        depth: 20,
      );
      final picker = _Picker()..next = _ThemeFile(imported.encode());
      final original = FilePickerPlatform.instance;
      FilePickerPlatform.instance = picker;
      addTearDown(() => FilePickerPlatform.instance = original);

      final container = ProviderContainer();
      addTearDown(container.dispose);
      await container
          .read(customAppearanceProvider.notifier)
          .saveAndApply(active);
      await _open(tester, container);
      await tester.ensureVisible(_name);
      await tester.enterText(_name, 'Своя проба');
      await tester.ensureVisible(_accent);
      await tester.enterText(_accent, '#1');
      await _press(tester, find.text('Импорт JSON'));
      expect(find.text('Тема из файла в черновике'), findsOneWidget);
      expect(find.text('Применена тема «Текущая»'), findsOneWidget);
      expect(tester.widget<TextField>(_name).controller!.text, imported.name);
      expect(
        container.read(customAppearanceProvider).active?.name,
        active.name,
      );

      await _press(tester, find.text('Экспорт JSON'));
      expect(CustomTheme.decode(picker.exported!).toJson(), imported.toJson());
      await _press(tester, find.text('Вернуть предыдущий черновик'));
      expect(tester.widget<TextField>(_name).controller!.text, 'Своя проба');
      expect(tester.widget<TextField>(_accent).controller!.text, '#1');

      picker.next = _ThemeFile(Uint8List.fromList([0x7b]));
      await _press(tester, find.text('Импорт JSON'));
      expect(
        find.text('В файле нет корректного JSON в кодировке UTF-8.'),
        findsOneWidget,
      );
      expect(tester.widget<TextField>(_name).controller!.text, 'Своя проба');
      expect(find.text('Вернуть предыдущий черновик'), findsNothing);

      picker.next = null;
      await _press(tester, find.text('Импорт JSON'));
      expect(tester.widget<TextField>(_name).controller!.text, 'Своя проба');
      expect(
        container.read(customAppearanceProvider).themes.single.toJson(),
        active.toJson(),
      );

      await tester.sendKeyEvent(LogicalKeyboardKey.escape);
      await tester.pumpAndSettle();
      expect(find.text('Есть несохранённые изменения'), findsOneWidget);
      await _press(tester, find.text('Продолжить редактирование'));
      expect(tester.widget<TextField>(_name).controller!.text, 'Своя проба');
      await _press(tester, findActionHint('Back'));
      expect(find.text('Есть несохранённые изменения'), findsOneWidget);
      await _press(tester, find.text('Выйти без сохранения'));
      expect(
        container.read(customAppearanceProvider).active?.name,
        active.name,
      );
    },
  );

  testWidgets('VIS-02 preview exposes conversation, publication and menu', (
    tester,
  ) async {
    final container = ProviderContainer();
    addTearDown(container.dispose);
    await _open(tester, container);

    expect(find.byKey(const ValueKey('theme-preview-focus')), findsOneWidget);
    expect(find.byKey(const ValueKey('theme-preview-error')), findsOneWidget);
    await _press(
      tester,
      find.byKey(const ValueKey('theme-preview-publication')),
    );
    expect(find.text('Маршрут к маяку'), findsOneWidget);
    await _press(tester, find.byKey(const ValueKey('theme-preview-menu')));
    expect(find.text('Копировать текст'), findsOneWidget);

    tester.view.physicalSize = const Size(1280, 800);
    await tester.pumpAndSettle();
    expect(find.text('Копировать текст'), findsOneWidget);
    expect(tester.takeException(), isNull);
    expect(
      container.read(customAppearanceProvider).preset,
      GrchatTheme.defaultTheme,
    );
  });
}
