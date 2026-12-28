import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../widgets/action_hints.dart';
import '../app/appearance.dart';
import '../app/custom_theme.dart';
import '../app/theme.dart';
import '../widgets/esc_pop.dart';

typedef _ThemeDraft = ({
  String name,
  String hex,
  ThemeBase base,
  Color accent,
  int depth,
  String? editing,
  bool imported,
});

enum _PreviewScene {
  conversation('Переписка'),
  publication('Публикация'),
  menu('Меню');

  const _PreviewScene(this.label);
  final String label;
}

class ThemeEditor extends ConsumerStatefulWidget {
  const ThemeEditor({super.key});

  static Future<void> show(BuildContext context) =>
      Navigator.of(context)
          .push(MaterialPageRoute<void>(builder: (_) => const ThemeEditor()));

  @override
  ConsumerState<ThemeEditor> createState() => _ThemeEditorState();
}

class _ThemeEditorState extends ConsumerState<ThemeEditor> {
  static const _accentChoices = [
    Color(0xFF9EDEC3),
    Color(0xFFDBA0BD),
    Color(0xFF8DD5D9),
    Color(0xFFE8B88B),
    Color(0xFFAA96F5),
    Color(0xFFE5D38B),
    Color(0xFFB6C8ED),
    Color(0xFFE9E9EF),
  ];

  final _name = TextEditingController();
  final _hex = TextEditingController();
  ThemeBase _base = CustomTheme.defaults.base;
  Color _accent = CustomTheme.defaults.accent;
  int _depth = CustomTheme.defaults.depth;
  String? _editing;
  late _ThemeDraft _savedDraft;
  _ThemeDraft? _beforeImport;
  bool _imported = false;
  bool _confirmingDiscard = false;
  _PreviewScene _scene = _PreviewScene.conversation;
  String? _message;
  bool _isError = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    final library = ref.read(customAppearanceProvider);
    final theme = library.active;
    _setDraft(theme ?? _fromPreset(library.preset), editing: theme?.key);
    _savedDraft = _draft;
  }

  @override
  void dispose() {
    _name.dispose();
    _hex.dispose();
    super.dispose();
  }

  _ThemeDraft get _draft => (
    name: _name.text,
    hex: _hex.text,
    base: _base,
    accent: _accent,
    depth: _depth,
    editing: _editing,
    imported: _imported,
  );

  bool get _dirty => _draft != _savedDraft;

  CustomTheme _fromPreset(GrchatTheme preset) {
    final base = switch (preset) {
      GrchatTheme.deepPetrol => ThemeBase.petrol,
      GrchatTheme.blackJade || GrchatTheme.atlas => ThemeBase.jade,
      GrchatTheme.blackCherry => ThemeBase.cherry,
      GrchatTheme.ember => ThemeBase.ember,
      _ => ThemeBase.neutral,
    };
    return CustomTheme(
      name: CustomTheme.defaults.name,
      base: base,
      accent: preset.previewColors.accent,
      depth: CustomTheme.defaults.depth,
    );
  }

  void _setDraft(CustomTheme theme, {String? editing}) {
    _name.text = theme.name;
    _hex.text = theme.accentHex;
    _accent = theme.accent;
    _base = theme.base;
    _depth = theme.depth;
    _editing = editing;
    _imported = false;
    _message = null;
  }

  void _undoImport() {
    final previous = _beforeImport;
    if (previous == null || _busy) return;
    setState(() {
      _name.text = previous.name;
      _hex.text = previous.hex;
      _base = previous.base;
      _accent = previous.accent;
      _depth = previous.depth;
      _editing = previous.editing;
      _imported = previous.imported;
      _beforeImport = null;
      _message = 'Предыдущий черновик восстановлен.';
      _isError = false;
    });
  }

  Future<bool> _confirmDiscard({bool leaving = true}) async {
    if (!_dirty) return true;
    if (_confirmingDiscard) return false;
    _confirmingDiscard = true;
    try {
      return await showEscDialog<bool>(
            context: context,
            autofocus: false,
            builder: (context) => AlertDialog(
              title: const Text('Есть несохранённые изменения'),
              content: const Text('Черновик темы будет сброшен.'),
              actions: [
                TextButton(
                  autofocus: true,
                  onPressed: () => Navigator.pop(context, false),
                  child: const Text('Продолжить редактирование'),
                ),
                FilledButton(
                  onPressed: () => Navigator.pop(context, true),
                  child: Text(
                    leaving ? 'Выйти без сохранения' : 'Сбросить черновик',
                  ),
                ),
              ],
            ),
          ) ==
          true;
    } finally {
      _confirmingDiscard = false;
    }
  }

  Future<void> _leaveEditor() async {
    if (_busy || !await _confirmDiscard() || !mounted) return;
    if (ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  Future<void> _selectDraft(String? key, AppearanceLibrary library) async {
    if (_busy ||
        key == (_editing ?? '') ||
        !await _confirmDiscard(leaving: false) ||
        !mounted) {
      return;
    }
    final theme = library.themes.where((item) => item.key == key).firstOrNull;
    setState(() {
      _setDraft(theme ?? _fromPreset(library.preset), editing: theme?.key);
      _beforeImport = null;
      _savedDraft = _draft;
    });
  }

  CustomTheme _document() {
    final accent = CustomTheme.parseAccent(_hex.text);
    if (accent == null) {
      throw const FormatException('Введите акцент в формате #RRGGBB.');
    }
    return CustomTheme(
      name: _name.text,
      base: _base,
      accent: accent,
      depth: _depth,
    );
  }

  void _reset() {
    setState(() {
      final originalName = _name.text;
      final imported = _imported;
      _setDraft(CustomTheme.defaults, editing: _editing);
      _name.text = originalName;
      _imported = imported;
    });
  }

  Future<void> _run(Future<void> Function() action, String failure) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _message = null;
    });
    try {
      await action();
    } on FormatException catch (error) {
      if (mounted) {
        setState(() {
          _message = error.message;
          _isError = true;
        });
      }
    } on Exception {
      if (mounted) {
        setState(() {
          _message = failure;
          _isError = true;
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _apply() => _run(() async {
    await ref
        .read(customAppearanceProvider.notifier)
        .saveAndApply(_document(), replaceKey: _editing);
    if (mounted && ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }, 'Не удалось сохранить тему.');

  Future<void> _import() => _run(() async {
    final files = await FilePicker.pickFiles(
      type: FileType.custom,
      allowedExtensions: const ['json'],
      dialogTitle: 'Импорт темы GRChat',
    );
    final file = files.firstOrNull;
    if (file == null || !mounted) return;
    final source = file.xFile;
    final length = await source.length();
    if (length > CustomTheme.maxBytes) {
      throw const FormatException('Файл темы превышает 4 КБ.');
    }
    final bytes = BytesBuilder(copy: false);
    await for (final chunk in source.openRead(0, length)) {
      bytes.add(chunk);
    }
    final theme = CustomTheme.decode(bytes.takeBytes());
    if (mounted) {
      setState(() {
        _beforeImport = _draft;
        _setDraft(theme);
        _imported = true;
      });
    }
  }, 'Не удалось прочитать файл темы.');

  Future<void> _export() => _run(() async {
    final result = await FilePicker.saveFile(
      fileName: 'grchat-theme.json',
      bytes: _document().encode(),
      mimeType: 'application/json',
      darwinOptions: const DarwinOptions(saveExtensions: ['json']),
      windowsOptions: const WindowsOptions(saveExtensions: ['json']),
      linuxOptions: const LinuxOptions(saveExtensions: ['json']),
      dialogTitle: 'Экспорт темы GRChat',
    );
    if (result != null && mounted) {
      setState(() {
        _message = 'Тема экспортирована.';
        _isError = false;
      });
    }
  }, 'Не удалось сохранить файл темы.');

  Future<void> _delete(CustomTheme entry, GrchatTheme fallback) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Удалить сохранённую тему?'),
        content: Text(entry.name),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Отмена'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Удалить'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return;
    await _run(() async {
      await ref.read(customAppearanceProvider.notifier).remove(entry);
      if (mounted) {
        setState(() {
          _setDraft(_fromPreset(fallback));
          _beforeImport = null;
          _savedDraft = _draft;
        });
      }
    }, 'Не удалось удалить тему.');
  }

  @override
  Widget build(BuildContext context) {
    final library = ref.watch(customAppearanceProvider);
    final selected = library.themes
        .where((item) => item.key == _editing)
        .firstOrNull;
    final draft = CustomTheme(
      name: CustomTheme.defaults.name,
      base: _base,
      accent: _accent,
      depth: _depth,
    );
    final preview = _ThemePreview(
      draft,
      appliedName: library.active?.name ?? library.preset.label,
      imported: _imported,
      scene: _scene,
      onSelected: (scene) => setState(() => _scene = scene),
    );
    return EscPop(
      child: PopScope<void>(
        canPop: !_busy && !_dirty,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && !_busy) _leaveEditor();
        },
        child: _editor(library, selected, preview),
      ),
    );
  }

  Widget _editor(
    AppearanceLibrary library,
    CustomTheme? selected,
    Widget preview,
  ) {
    return Scaffold(
      appBar: AppBar(title: const Text('Конструктор темы')),
      body: SafeArea(
        top: false,
        bottom: false,
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 1056),
            child: LayoutBuilder(
              builder: (context, constraints) {
                final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
                final wide = constraints.maxWidth >= 820 && scale <= 1.3;
                final editor = _form(library, selected);
                final padding = EdgeInsets.fromLTRB(
                  wide ? GrchatSpace.x6 : GrchatSpace.x4,
                  GrchatSpace.x4,
                  wide ? GrchatSpace.x6 : GrchatSpace.x4,
                  GrchatSpace.x6,
                );
                return SingleChildScrollView(
                  padding: padding,
                  child: wide
                      ? Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Expanded(child: editor),
                            const SizedBox(width: GrchatSpace.x8),
                            Expanded(child: preview),
                          ],
                        )
                      : Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            preview,
                            const SizedBox(height: GrchatSpace.x6),
                            editor,
                          ],
                        ),
                );
              },
            ),
          ),
        ),
      ),
      bottomNavigationBar: SafeArea(
        top: false,
        child: ColoredBox(
          color: GrchatColors.of(context).bgSidebar,
          child: Center(
            heightFactor: 1,
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 1056),
              child: Padding(
                padding: const EdgeInsets.symmetric(
                  horizontal: GrchatSpace.x4,
                  vertical: GrchatSpace.x3,
                ),
                child: SizedBox(
                  width: double.infinity,
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.end,
                    children: [
                      if (_message case final message?)
                        Padding(
                          padding: const EdgeInsets.only(
                            bottom: GrchatSpace.x2,
                          ),
                          child: Semantics(
                            liveRegion: true,
                            child: Text(
                              message,
                              style: TextStyle(
                                color: _isError
                                    ? GrchatColors.of(context).danger
                                    : GrchatColors.of(context).success,
                              ),
                            ),
                          ),
                        ),
                      Wrap(
                        alignment: WrapAlignment.end,
                        spacing: GrchatSpace.x2,
                        runSpacing: GrchatSpace.x1,
                        children: [
                          if (_beforeImport != null)
                            TextButton(
                              onPressed: _busy ? null : _undoImport,
                              child: const Text('Вернуть предыдущий черновик'),
                            ),
                          TextButton(
                            onPressed: _busy ? null : _leaveEditor,
                            child: const Text('Отмена'),
                          ),
                          FilledButton(
                            key: const ValueKey('theme-editor-apply'),
                            onPressed: _busy ? null : _apply,
                            child: const Text('Сохранить и применить'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _form(AppearanceLibrary library, CustomTheme? selected) {
    final colors = GrchatColors.of(context);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (library.themes.isNotEmpty) ...[
          InputDecorator(
            decoration: const InputDecoration(labelText: 'Сохранённые темы'),
            child: DropdownButtonHideUnderline(
              child: DropdownButton<String>(
                value: selected?.key ?? '',
                isExpanded: true,
                itemHeight: null,
                items: [
                  const DropdownMenuItem(value: '', child: Text('Новая тема')),
                  for (final item in library.themes)
                    DropdownMenuItem(
                      value: item.key,
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          vertical: GrchatSpace.x2,
                        ),
                        child: Text(item.name),
                      ),
                    ),
                ],
                onChanged: _busy
                    ? null
                    : (value) => _selectDraft(value, library),
              ),
            ),
          ),
          const SizedBox(height: GrchatSpace.x4),
        ],
        TextField(
          key: const ValueKey('theme-editor-name'),
          controller: _name,
          enabled: !_busy,
          maxLength: CustomTheme.maxNameLength,
          onChanged: (_) => setState(() {}),
          decoration: const InputDecoration(
            labelText: 'Название',
            counterText: '',
          ),
        ),
        const SizedBox(height: GrchatSpace.x4),
        DropdownButtonFormField<ThemeBase>(
          key: ValueKey(_base),
          initialValue: _base,
          isExpanded: true,
          decoration: const InputDecoration(labelText: 'Цветовая основа'),
          items: [
            for (final base in ThemeBase.values)
              DropdownMenuItem(value: base, child: Text(base.label)),
          ],
          onChanged: _busy
              ? null
              : (base) {
                  if (base != null) setState(() => _base = base);
                },
        ),
        const SizedBox(height: GrchatSpace.x5),
        Text('Акцент', style: Theme.of(context).textTheme.titleSmall),
        const SizedBox(height: GrchatSpace.x2),
        Wrap(
          spacing: GrchatSpace.x2,
          runSpacing: GrchatSpace.x2,
          children: [
            for (final color in _accentChoices)
              _AccentChoice(
                color: color,
                selected: color == _accent,
                onSelected: _busy
                    ? null
                    : () {
                        setState(() {
                          _accent = color;
                          _hex.text = CustomTheme.colorHex(color);
                        });
                      },
              ),
          ],
        ),
        const SizedBox(height: GrchatSpace.x3),
        TextField(
          key: const ValueKey('theme-editor-accent'),
          controller: _hex,
          enabled: !_busy,
          maxLength: 7,
          autocorrect: false,
          decoration: const InputDecoration(
            labelText: 'Точный цвет',
            hintText: '#RRGGBB',
            counterText: '',
          ),
          onChanged: (value) => setState(() {
            _accent = CustomTheme.parseAccent(value) ?? _accent;
          }),
        ),
        const SizedBox(height: GrchatSpace.x5),
        Text(
          'Глубина тёмного фона · $_depth%',
          style: Theme.of(context).textTheme.titleSmall,
        ),
        Slider(
          key: const ValueKey('theme-editor-depth'),
          value: _depth.toDouble(),
          min: 0,
          max: 100,
          divisions: 20,
          label: '$_depth%',
          semanticFormatterCallback: (value) => '${value.round()}%',
          onChanged: _busy
              ? null
              : (value) => setState(() => _depth = value.round()),
        ),
        const SizedBox(height: GrchatSpace.x2),
        Wrap(
          spacing: GrchatSpace.x2,
          runSpacing: GrchatSpace.x1,
          children: [
            OutlinedButton(
              onPressed: _busy ? null : _import,
              child: const Text('Импорт JSON'),
            ),
            OutlinedButton(
              onPressed: _busy ? null : _export,
              child: const Text('Экспорт JSON'),
            ),
            TextButton(
              onPressed: _busy ? null : _reset,
              child: const Text('Сбросить цвета'),
            ),
            if (selected != null)
              TextButton(
                onPressed: _busy
                    ? null
                    : () => _delete(selected, library.preset),
                style: TextButton.styleFrom(foregroundColor: colors.danger),
                child: const Text('Удалить тему'),
              ),
          ],
        ),
      ],
    );
  }
}

class _AccentChoice extends StatelessWidget {
  const _AccentChoice({
    required this.color,
    required this.selected,
    required this.onSelected,
  });

  final Color color;
  final bool selected;
  final VoidCallback? onSelected;

  @override
  Widget build(BuildContext context) {
    final label = CustomTheme.colorHex(color);
    final colors = GrchatColors.of(context);
    return Semantics(
      selected: selected,
      child: IconButton(
        tooltip: label,
        onPressed: onSelected,
        style:
            IconButton.styleFrom(
              minimumSize: const Size.square(44),
              backgroundColor: color,
              foregroundColor: Colors.black,
              disabledBackgroundColor: colors.surfaceHover,
            ).copyWith(
              side: WidgetStateProperty.resolveWith(
                (states) => states.contains(WidgetState.focused) || selected
                    ? BorderSide(color: colors.textPrimary, width: 2)
                    : BorderSide.none,
              ),
            ),
        icon: selected
            ? const Icon(Icons.check_rounded, size: 20)
            : const SizedBox.square(dimension: 20),
      ).labelOnly,
    );
  }
}

class _ThemePreview extends StatelessWidget {
  const _ThemePreview(
    this.draft, {
    required this.appliedName,
    required this.imported,
    required this.scene,
    required this.onSelected,
  });

  final CustomTheme draft;
  final String appliedName;
  final bool imported;
  final _PreviewScene scene;
  final ValueChanged<_PreviewScene> onSelected;

  @override
  Widget build(BuildContext context) {
    final theme = buildCustomTheme(draft);
    final colors = theme.extension<GrchatColors>()!;
    final adjusted = colors.accent.toARGB32() != draft.accent.toARGB32();
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Text(
          'Предпросмотр черновика',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        Text(
          'Применена тема «$appliedName»',
          style: TextStyle(color: GrchatColors.of(context).textMuted),
        ),
        if (imported)
          Text(
            'Тема из файла в черновике',
            style: TextStyle(color: GrchatColors.of(context).textSecondary),
          ),
        const SizedBox(height: GrchatSpace.x2),
        Wrap(
          spacing: GrchatSpace.x2,
          children: [
            for (final item in _PreviewScene.values)
              Semantics(
                selected: scene == item,
                inMutuallyExclusiveGroup: true,
                child: TextButton(
                  key: ValueKey('theme-preview-${item.name}'),
                  onPressed: () => onSelected(item),
                  style: scene == item
                      ? TextButton.styleFrom(
                          backgroundColor: GrchatColors.of(context)
                              .surfaceSelected,
                        )
                      : null,
                  child: Text(item.label),
                ),
              ),
          ],
        ),
        const SizedBox(height: GrchatSpace.x3),
        Theme(
          data: theme,
          child: GrchatSurface(
            key: const ValueKey('theme-editor-preview'),
            color: colors.bgChat,
            child: Padding(
              padding: const EdgeInsets.all(GrchatSpace.x4),
              child: switch (scene) {
                _PreviewScene.conversation => _conversation(colors),
                _PreviewScene.publication => _publication(colors),
                _PreviewScene.menu => _menu(colors),
              },
            ),
          ),
        ),
        if (adjusted) ...[
          const SizedBox(height: GrchatSpace.x2),
          const Text('Акцент осветлён для читаемости текста и значков.'),
        ],
      ],
    );
  }

  Widget _conversation(GrchatColors colors) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      GrchatSurface(
        color: colors.surfaceSelected,
        child: Padding(
          padding: const EdgeInsets.all(GrchatSpace.x3),
          child: Row(
            children: [
              Icon(Icons.chat_bubble_outline, color: colors.accent),
              const SizedBox(width: GrchatSpace.x3),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'Мира',
                      style: TextStyle(
                        color: colors.textPrimary,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    Text('в сети', style: TextStyle(color: colors.online)),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      const SizedBox(height: GrchatSpace.x3),
      Text('Увидимся у причала.', style: TextStyle(color: colors.textPrimary)),
      Text('Сегодня, 14:32', style: TextStyle(color: colors.textMuted)),
      const SizedBox(height: GrchatSpace.x4),
      GrchatSurface(
        color: colors.surfaceElevated,
        outline: colors.accent,
        child: Padding(
          padding: const EdgeInsets.all(GrchatSpace.x3),
          child: Text(
            'Сообщение…',
            key: const ValueKey('theme-preview-focus'),
            style: TextStyle(color: colors.textMuted),
          ),
        ),
      ),
      const SizedBox(height: GrchatSpace.x2),
      Text(
        'Сообщение не отправлено',
        key: const ValueKey('theme-preview-error'),
        style: TextStyle(color: colors.danger),
      ),
    ],
  );

  Widget _publication(GrchatColors colors) => GrchatSurface(
    color: colors.surface,
    child: Padding(
      padding: const EdgeInsets.all(GrchatSpace.x4),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Полевой журнал · 14:32',
            style: TextStyle(color: colors.textMuted),
          ),
          const SizedBox(height: GrchatSpace.x2),
          Text(
            'Маршрут к маяку',
            style: TextStyle(
              color: colors.textPrimary,
              fontWeight: FontWeight.w700,
            ),
          ),
          const SizedBox(height: GrchatSpace.x2),
          Text(
            'Встречаемся у причала перед отправлением.',
            style: TextStyle(color: colors.textPrimary),
          ),
          const SizedBox(height: GrchatSpace.x3),
          GrchatSurface(
            color: colors.accent,
            child: Padding(
              padding: const EdgeInsets.symmetric(
                horizontal: GrchatSpace.x3,
                vertical: GrchatSpace.x2,
              ),
              child: Text('Обсудить', style: TextStyle(color: colors.onAccent)),
            ),
          ),
        ],
      ),
    ),
  );

  Widget _menu(GrchatColors colors) => GrchatSurface(
    color: colors.surfaceElevated,
    child: Padding(
      padding: const EdgeInsets.all(GrchatSpace.x2),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          GrchatSurface(
            color: colors.surfaceSelected,
            child: ListTile(
              dense: true,
              leading: Icon(Icons.copy_outlined, color: colors.accent),
              title: Text(
                'Копировать текст',
                style: TextStyle(color: colors.textPrimary),
              ),
            ),
          ),
          Divider(color: colors.borderSubtle),
          ListTile(
            dense: true,
            leading: Icon(Icons.delete_outline, color: colors.danger),
            title: Text(
              'Удалить публикацию',
              style: TextStyle(color: colors.danger),
            ),
          ),
        ],
      ),
    ),
  );
}
