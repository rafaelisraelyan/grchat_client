import 'dart:async';
import 'dart:convert';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../app/theme.dart';
import 'auth_repository.dart';

class CaptchaDialog extends StatefulWidget {
  const CaptchaDialog({super.key, required this.question});

  final CaptchaQuestion question;

  @override
  State<CaptchaDialog> createState() => _CaptchaDialogState();
}

class _CaptchaDialogState extends State<CaptchaDialog> {
  late final _bytes = base64Decode(widget.question.payload);
  final _focus = FocusNode();
  AudioPlayer? _player;
  String _answer = '';
  bool _starting = false;
  bool _failed = false;
  bool get _audio => widget.question.audio;
  int get _length => _audio ? 10 : 6;

  Future<void> _play() async {
    if (_starting) return;
    setState(() {
      _starting = true;
      _failed = false;
    });
    try {
      final player = _player ??= AudioPlayer();
      await player.stop();
      if (!mounted) return;
      await player.play(BytesSource(_bytes, mimeType: 'audio/wav'));
      if (mounted) _focus.requestFocus();
    } catch (_) {
      if (mounted) setState(() => _failed = true);
    } finally {
      if (mounted) setState(() => _starting = false);
    }
  }

  @override
  void dispose() {
    _focus.dispose();
    unawaited(_player?.dispose());
    super.dispose();
  }

  void _submit() {
    if (_answer.length == _length) Navigator.pop(context, _answer);
  }

  @override
  Widget build(BuildContext context) {
    final colors = GrchatColors.of(context);
    final q = widget.question;
    return AlertDialog(
      backgroundColor: colors.surfaceElevated,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(GrchatRadius.modal),
      ),
      insetPadding: const EdgeInsets.symmetric(horizontal: 20, vertical: 24),
      scrollable: true,
      title: const Text('Проверка'),
      content: SizedBox(
        width: 350,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (q.retry)
              Semantics(
                liveRegion: true,
                child: Text(
                  'Ответ неверный или устарел. Задание обновлено.',
                  style: TextStyle(color: colors.danger),
                ),
              ),
            Text(
              _audio
                  ? 'Прослушай десять цифр и введи их за две минуты. Запись можно повторить.'
                  : 'Введи шесть символов с картинки. На это есть две минуты.',
            ),
            const SizedBox(height: GrchatSpace.x3),
            if (_audio) ...[
              OutlinedButton.icon(
                key: const ValueKey('captcha.play'),
                autofocus: true,
                onPressed: _starting ? null : _play,
                icon: const Icon(Icons.volume_up_outlined),
                label: Text(
                  _player == null || _failed
                      ? 'Прослушать'
                      : 'Повторить запись',
                ),
              ),
              if (_failed)
                Semantics(
                  liveRegion: true,
                  child: Text(
                    'Не удалось воспроизвести запись. Проверь устройство вывода.',
                    style: TextStyle(color: colors.danger),
                  ),
                ),
            ] else
              ClipRRect(
                borderRadius: BorderRadius.circular(GrchatRadius.control),
                child: Image.memory(
                  _bytes,
                  width: 220,
                  height: 72,
                  semanticLabel: 'Проверочное изображение',
                  errorBuilder: (_, _, _) => const Text(
                    'Не удалось показать изображение. Повтори проверку.',
                  ),
                ),
              ),
            if (q.canSwitch)
              TextButton.icon(
                key: const ValueKey('captcha.mode'),
                icon: Icon(
                  _audio ? Icons.image_outlined : Icons.headphones_outlined,
                ),
                label: Text(_audio ? 'Ввести с картинки' : 'Звуковая проверка'),
                onPressed: () =>
                    Navigator.pop(context, CaptchaQuestion.switchMode),
              ),
            const SizedBox(height: GrchatSpace.x3),
            TextField(
              autofocus: !_audio,
              key: const ValueKey('captcha.answer'),
              focusNode: _focus,
              autocorrect: false,
              enableSuggestions: false,
              keyboardType: _audio ? TextInputType.number : TextInputType.text,
              maxLength: _length,
              inputFormatters: [
                _audio
                    ? FilteringTextInputFormatter.digitsOnly
                    : FilteringTextInputFormatter.allow(RegExp('[A-Za-z2-9]')),
              ],
              decoration: InputDecoration(
                labelText: _audio ? 'Десять цифр' : 'Латинские буквы и цифры',
              ),
              onChanged: (value) => setState(() => _answer = value),
              onSubmitted: (_) => _submit(),
            ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Отмена'),
        ),
        FilledButton(
          onPressed: _answer.length == _length ? _submit : null,
          child: const Text('Продолжить'),
        ),
      ],
    );
  }
}
