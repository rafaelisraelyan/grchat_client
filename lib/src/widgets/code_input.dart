import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// One editable value with native selection, paste and keyboard navigation.
class CodeInput extends StatelessWidget {
  const CodeInput({
    super.key,
    required this.controller,
    required this.label,
    this.readOnly = false,
    this.onSubmitted,
  });

  static const length = 6;
  final TextEditingController controller;
  final String label;
  final bool readOnly;
  final VoidCallback? onSubmitted;

  @override
  Widget build(BuildContext context) => TextField(
    controller: controller,
    readOnly: readOnly,
    keyboardType: TextInputType.number,
    textInputAction: onSubmitted == null
        ? TextInputAction.next
        : TextInputAction.done,
    autofillHints: const [AutofillHints.oneTimeCode],
    maxLength: length,
    maxLengthEnforcement: MaxLengthEnforcement.enforced,
    inputFormatters: [FilteringTextInputFormatter.digitsOnly],
    style: Theme.of(context).textTheme.titleLarge
        ?.copyWith(fontWeight: FontWeight.w700, letterSpacing: 4),
    decoration: InputDecoration(
      labelText: label,
      hintText: '6 цифр',
      counterText: '',
      border: const OutlineInputBorder(),
    ),
    onSubmitted: onSubmitted == null ? null : (_) => onSubmitted!(),
  );
}
