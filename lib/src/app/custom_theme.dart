import 'dart:convert';
import 'dart:ui' show ColorSpace;

import 'package:flutter/foundation.dart';
import 'package:flutter/painting.dart';

enum ThemeBase {
  neutral('Графит', 250, .0384),
  petrol('Петроль', 204, .34),
  jade('Нефрит', 153, .24),
  cherry('Вишня', 308, .23),
  ember('Уголь', 24, .24);

  const ThemeBase(this.label, this.hue, this.saturation);
  final String label;
  final double hue;
  final double saturation;
}

@immutable
class CustomTheme {
  const CustomTheme._(this.name, this.base, this.accent, this.depth);

  factory CustomTheme({
    required String name,
    required ThemeBase base,
    required Color accent,
    required int depth,
  }) {
    final trimmed = name.trim();
    if (trimmed.isEmpty ||
        trimmed.runes.length > maxNameLength ||
        _controlCharacters.hasMatch(trimmed)) {
      throw const FormatException('Введите название от 1 до 48 знаков.');
    }
    if (depth < 0 ||
        depth > 100 ||
        accent.a != 1 ||
        accent.colorSpace != ColorSpace.sRGB) {
      throw const FormatException('Проверьте цвет акцента и глубину фона.');
    }
    return CustomTheme._(trimmed, base, Color(accent.toARGB32()), depth);
  }

  static const defaults = CustomTheme._(
    'Моя тема',
    ThemeBase.neutral,
    Color(0xFFDBA0BD),
    100,
  );
  static const maxBytes = 4096;
  static const maxNameLength = 48;
  static final _controlCharacters = RegExp(
    r'[\x00-\x1F\x7F-\x9F\u202A-\u202E\u2066-\u2069]',
  );
  static final _hex = RegExp(r'^#[a-fA-F0-9]{6}$');

  final String name;
  final ThemeBase base;
  final Color accent;
  final int depth;

  String get key => name.toLowerCase();
  String get accentHex => colorHex(accent);

  static String colorHex(Color color) =>
      '#${(color.toARGB32() & 0xFFFFFF).toRadixString(16).padLeft(6, '0').toUpperCase()}';

  static Color? parseAccent(String input) {
    final value = input.trim();
    if (!_hex.hasMatch(value)) return null;
    return Color(0xFF000000 | int.parse(value.substring(1), radix: 16));
  }

  factory CustomTheme.fromJson(Object? json) {
    if (json is! Map<String, dynamic> ||
        json.length != 5 ||
        json['schema_version'] is! int ||
        json['schema_version'] != 1 ||
        json['name'] is! String ||
        json['base'] is! String ||
        json['accent'] is! String ||
        json['depth'] is! int) {
      throw const FormatException('Ожидается JSON темы GRChat версии 1.');
    }
    final baseName = json['base'] as String;
    final base = ThemeBase.values
        .where((value) => value.name == baseName)
        .firstOrNull;
    final accent = parseAccent(json['accent'] as String);
    if (base == null || accent == null) {
      throw const FormatException(
        'Неизвестная цветовая основа или неверный HEX акцента.',
      );
    }
    return CustomTheme(
      name: json['name'] as String,
      base: base,
      accent: accent,
      depth: json['depth'] as int,
    );
  }

  Map<String, Object> toJson() => {
    'schema_version': 1,
    'name': name,
    'base': base.name,
    'accent': accentHex,
    'depth': depth,
  };

  factory CustomTheme.decode(List<int> bytes) {
    if (bytes.length > maxBytes) {
      throw const FormatException('Файл темы превышает 4 КБ.');
    }
    final Object? json;
    try {
      json = jsonDecode(utf8.decode(bytes));
    } on FormatException {
      throw const FormatException(
        'В файле нет корректного JSON в кодировке UTF-8.',
      );
    }
    return CustomTheme.fromJson(json);
  }

  Uint8List encode() => Uint8List.fromList(
    utf8.encode(const JsonEncoder.withIndent('  ').convert(toJson())),
  );
}
