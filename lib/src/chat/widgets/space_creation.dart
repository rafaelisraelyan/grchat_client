import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_svg/flutter_svg.dart';

import '../../app/theme.dart';

const _ease = Cubic(.25, .1, .25, 1);
const _out = Cubic(0, 0, .58, 1);
const _cards = <String, (String, String, Color)>{
  'dm': ('Личный чат', 'Напишите одному человеку', Color(0xFF42adae)),
  'group': (
    'Создать группу',
    'Соберите друзей в одном чате',
    Color(0xFF548ddf),
  ),
  'channel': (
    'Создать канал',
    'Публикуйте новости для подписчиков',
    Color(0xFF48a990),
  ),
  'server': ('Создать сервер', 'Чаты и голосовые комнаты', Color(0xFF937ad9)),
  'browse': ('Найти канал', 'Выберите, на что подписаться', Color(0xFF548ddf)),
  'invite': (
    'Войти по приглашению',
    'Вставьте ссылку или код сервера',
    Color(0xFF42adae),
  ),
  'add': (
    'Добавить контакт',
    'Найдите человека по имени или ссылке',
    Color(0xFF48a990),
  ),
  'texts': ('Текстовый чат', 'Для переписки и файлов', Color(0xFF548ddf)),
  'voice': ('Голосовая комната', 'Для разговоров вживую', Color(0xFF937ad9)),
  'categories': ('Категория', 'Объедините чаты и комнаты', Color(0xFF48a990)),
};

Future<String?> launchAtlas(
  BuildContext context,
  String scope,
  ValueChanged<String> onQuery, {
  List<String> contacts = const [],
}) {
  final reduce = MediaQuery.disableAnimationsOf(context);

  return showGeneralDialog<String>(
    context: context,
    barrierDismissible: true,
    barrierLabel: MaterialLocalizations.of(context).modalBarrierDismissLabel,
    barrierColor: Colors.transparent,
    transitionDuration: Duration(milliseconds: reduce ? 0 : 200),
    pageBuilder: (context, _, _) =>
        CreateHub(scope: scope, onQuery: onQuery, contacts: contacts),
    transitionBuilder: (context, a, _, child) {
      final t = _out.transform(a.value);
      return Stack(
        fit: StackFit.expand,
        children: [
          IgnorePointer(
            child: BackdropFilter(
              filter: ImageFilter.blur(
                sigmaX: reduce ? 0 : 8 * t,
                sigmaY: reduce ? 0 : 8 * t,
              ),
              child: ColoredBox(color: Color.fromRGBO(5, 10, 20, .63 * t)),
            ),
          ),
          Transform.translate(
            offset: Offset(0, 12 * (1 - t)),
            child: Opacity(opacity: t, child: child),
          ),
        ],
      );
    },
  );
}

class CreateHub extends StatefulWidget {
  const CreateHub({
    super.key,
    required this.scope,
    required this.onQuery,
    this.contacts = const [],
  });
  final List<String> contacts;
  final String scope;
  final ValueChanged<String> onQuery;
  @override
  State<CreateHub> createState() => _HubState();
}

class _HubState extends State<CreateHub> {
  bool group = false;
  final selected = <String>{};
  List<String> get members => {...selected, ...groupNames(names.text)}.toList();
  void addNames() => setState(() {
    selected.addAll(groupNames(names.text));
    names.clear();
  });
  final input = TextEditingController();
  final names = TextEditingController();
  @override
  void dispose() {
    input.dispose();
    names.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    final mobile = MediaQuery.sizeOf(context).width <= 680;
    final size = MediaQuery.sizeOf(context);
    final (title, items) = switch (widget.scope) {
      'personal' => ('Новый чат', ['group', 'add']),
      'channels' => ('Каналы', ['channel', 'browse']),
      'servers' => ('Серверы', ['server', 'invite']),
      'rooms' => ('Создать на сервере', ['texts', 'voice', 'categories']),
      _ => ('Начать общение', ['dm', 'group', 'channel', 'server']),
    };
    final search = widget.scope == 'personal' || widget.scope == 'all';
    void pick(String id) {
      if (id == 'group') {
        setState(() => group = true);
        return;
      }
      widget.onQuery(input.text.trim());
      Navigator.pop(context, id);
    }

    final scale = MediaQuery.textScalerOf(context).scale(14) / 14;
    return SafeArea(
      child: Padding(
        padding: EdgeInsets.only(
          bottom: MediaQuery.viewInsetsOf(context).bottom,
        ),
        child: Align(
          alignment: mobile ? Alignment.bottomCenter : Alignment.center,
          child: Container(
            width: mobile ? size.width : (size.width * .94).clamp(0, 708),
            constraints: BoxConstraints(maxHeight: size.height * .92),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(24),
              boxShadow: const [
                BoxShadow(
                  color: Color(0x70030918),
                  offset: Offset(0, 24),
                  blurRadius: 96,
                ),
              ],
            ),
            child: Material(
              color: c.bgSidebar,
              shape: RoundedRectangleBorder(
                side: BorderSide(
                  color: Color.lerp(c.bgSidebar, c.textSecondary, .18)!,
                ),
                borderRadius: BorderRadius.circular(24),
              ),
              child: SingleChildScrollView(
                padding: EdgeInsets.all(mobile ? 18 : 28),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (mobile)
                      Center(
                        child: Container(
                          width: 44,
                          height: 4,
                          margin: const EdgeInsets.only(bottom: 12),
                          color: c.textMuted,
                        ),
                      ),
                    Row(
                      children: [
                        if (group)
                          IconButton(
                            tooltip: 'Назад',
                            onPressed: () => setState(() => group = false),
                            icon: const Icon(Icons.arrow_back),
                          ),
                        Expanded(
                          child: Text(
                            group ? 'Создать группу' : title,
                            style: const TextStyle(
                              fontSize: 23.5,
                              fontWeight: FontWeight.w700,
                              letterSpacing: -.5,
                            ),
                          ),
                        ),
                        IconButton(
                          tooltip: 'Закрыть',
                          onPressed: () => Navigator.pop(context),
                          icon: const Icon(Icons.close),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    AnimatedSwitcher(
                      duration: Duration(
                        milliseconds: MediaQuery.disableAnimationsOf(context)
                            ? 0
                            : 180,
                      ),
                      switchInCurve: _out,
                      transitionBuilder: (child, a) => FadeTransition(
                        opacity: a,
                        child: AnimatedBuilder(
                          animation: a,
                          builder: (_, child) => Transform.translate(
                            offset: Offset((1 - a.value) * 12, 0),
                            child: child,
                          ),
                          child: child,
                        ),
                      ),
                      child: group
                          ? Column(
                              key: const ValueKey('members'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TextField(
                                  autofocus: true,
                                  controller: names,
                                  decoration: InputDecoration(
                                    hintText: 'Имя или @username',
                                    prefixIcon: const Icon(
                                      Icons.search_rounded,
                                    ),
                                    suffixIcon: IconButton(
                                      tooltip: 'Добавить по нику',
                                      onPressed: groupNames(names.text).isEmpty
                                          ? null
                                          : addNames,
                                      icon: const Icon(Icons.add_rounded),
                                    ),
                                  ),
                                  onSubmitted: (_) => addNames(),
                                  onChanged: (_) => setState(() {}),
                                ),
                                const SizedBox(height: 12),
                                Text(
                                  members.length < 2
                                      ? 'Выбрано: ${members.length} · нужно минимум два участника'
                                      : 'Выбрано: ${members.length}',
                                ),
                                if (selected.isNotEmpty)
                                  Wrap(
                                    spacing: 6,
                                    children: [
                                      for (final n in selected)
                                        InputChip(
                                          label: Text('@$n'),
                                          onDeleted: () => setState(
                                            () => selected.remove(n),
                                          ),
                                        ),
                                    ],
                                  ),
                                for (final n
                                    in widget.contacts
                                        .where(
                                          (n) =>
                                              !selected.contains(n) &&
                                              n.toLowerCase().contains(
                                                names.text
                                                    .trim()
                                                    .replaceFirst('@', '')
                                                    .toLowerCase(),
                                              ),
                                        )
                                        .take(8))
                                  ListTile(
                                    contentPadding: EdgeInsets.zero,
                                    leading: CircleAvatar(
                                      backgroundColor: c.accentMuted,
                                      foregroundColor: c.accent,
                                      child: Text(
                                        n.characters.first.toUpperCase(),
                                      ),
                                    ),
                                    title: Text(
                                      n,
                                      maxLines: 1,
                                      overflow: TextOverflow.ellipsis,
                                    ),
                                    trailing: const Icon(
                                      Icons.add_circle_outline,
                                    ),
                                    onTap: () => setState(() {
                                      selected.add(n);
                                      names.clear();
                                    }),
                                  ),
                                const SizedBox(height: 16),
                                FilledButton(
                                  onPressed: members.length < 2
                                      ? null
                                      : () => pick(
                                          'members:${members.join(",")}',
                                        ),
                                  child: const Text('Создать группу'),
                                ),
                              ],
                            )
                          : Column(
                              key: const ValueKey('choices'),
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                if (search) ...[
                                  TextField(
                                    controller: input,
                                    textInputAction: TextInputAction.search,
                                    onSubmitted: (v) {
                                      if (v.trim().isNotEmpty) pick('find');
                                    },
                                    decoration: InputDecoration(
                                      prefixIcon: const Icon(Icons.search),
                                      filled: true,
                                      fillColor: c.surface,
                                      hintText: 'Имя, @username или ссылка',
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide.none,
                                      ),
                                      suffixIcon: ValueListenableBuilder(
                                        valueListenable: input,
                                        builder: (_, v, _) =>
                                            v.text.trim().isEmpty
                                            ? const SizedBox.shrink()
                                            : IconButton(
                                                tooltip: 'Найти',
                                                onPressed: () => pick('find'),
                                                icon: const Icon(
                                                  Icons.arrow_forward,
                                                ),
                                              ),
                                      ),
                                    ),
                                  ),
                                  const SizedBox(height: 16),
                                ],
                                LayoutBuilder(
                                  builder: (context, box) {
                                    final two =
                                        box.maxWidth >= 580 * scale ||
                                        (items.length == 4 &&
                                            box.maxWidth >= 348 * scale);
                                    final short = box.maxWidth < 550 * scale;
                                    Widget card(String id) => _LaunchCard(
                                      key: ValueKey('launch.$id'),
                                      id: id,
                                      compact: short,
                                      onTap: () => pick(id),
                                    );
                                    return Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.stretch,
                                      children: [
                                        for (
                                          int i = 0;
                                          i < items.length;
                                          i += two ? 2 : 1
                                        ) ...[
                                          if (i > 0) const SizedBox(height: 14),
                                          if (two && i + 1 < items.length)
                                            Row(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Expanded(child: card(items[i])),
                                                const SizedBox(width: 14),
                                                Expanded(
                                                  child: card(items[i + 1]),
                                                ),
                                              ],
                                            )
                                          else
                                            card(items[i]),
                                        ],
                                      ],
                                    );
                                  },
                                ),
                                if (widget.scope == 'all') ...[
                                  Divider(height: 38, color: c.borderSubtle),
                                  Wrap(
                                    alignment: WrapAlignment.spaceBetween,
                                    children: [
                                      TextButton.icon(
                                        onPressed: () => pick('add'),
                                        icon: const Icon(Icons.person_add_alt),
                                        label: const Text('Добавить контакт'),
                                      ),
                                      TextButton.icon(
                                        onPressed: () => pick('invite'),
                                        icon: const Icon(Icons.link),
                                        label: const Text(
                                          'Присоединиться по приглашению',
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ],
                            ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

List<String> groupNames(String input) => input
    .split(RegExp(r'[,;\s]+'))
    .map((n) => n.replaceFirst(RegExp('^@'), ''))
    .where((n) => n.isNotEmpty)
    .toSet()
    .toList();

class _LaunchCard extends StatefulWidget {
  const _LaunchCard({
    super.key,
    required this.id,
    required this.compact,
    required this.onTap,
  });
  final String id;
  final bool compact;
  final VoidCallback onTap;
  @override
  State<_LaunchCard> createState() => _LaunchCardState();
}

class _LaunchCardState extends State<_LaunchCard> {
  bool hover = false, focus = false, pressed = false;
  @override
  Widget build(BuildContext context) {
    final (label, caption, tone) = _cards[widget.id]!;
    final c = GrchatColors.of(context);
    final active = focus || hover;
    final reduce = MediaQuery.disableAnimationsOf(context);
    final target = active && !reduce ? 1.0 : 0.0;
    final duration = Duration(milliseconds: reduce ? 0 : 320);
    final id = widget.id;
    Widget svg(String layer) => SvgPicture.asset(
      'design/references/launcher/$id/$layer.svg',
      fit: BoxFit.contain,
      excludeFromSemantics: true,
    );
    final art = RepaintBoundary(
      child: ClipRRect(
        borderRadius: BorderRadius.circular(11),
        child: Container(
          height: widget.compact
              ? 84
              : (MediaQuery.sizeOf(context).height * .124).clamp(84, 122),
          decoration: BoxDecoration(
            color: Color.lerp(c.surface, c.textPrimary, .08),
            gradient: RadialGradient(
              center: const Alignment(0, .14),
              radius: 1.55,
              colors: [
                Color.lerp(c.surface, tone, .3)!,
                Color.lerp(c.surface, tone, .08)!,
              ],
            ),
          ),
          child: Stack(
            fit: StackFit.expand,
            children: [
              svg('back'),
              TweenAnimationBuilder<double>(
                tween: Tween(begin: 0, end: target),
                duration: duration,
                curve: const Cubic(.2, .8, .2, 1),
                builder: (_, t, child) => Transform.translate(
                  offset: Offset(0, -2 * t),
                  child: Transform.scale(scale: 1 + .05 * t, child: child),
                ),
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    svg('1-base'),
                    if (!const {
                      'invite',
                      'voice',
                      'texts',
                      'categories',
                    }.contains(id))
                      TweenAnimationBuilder<double>(
                        tween: Tween(begin: 0, end: target),
                        duration: duration,
                        curve: _ease,
                        builder: (_, t, child) => Transform.translate(
                          offset: Offset(3 * t, -3 * t),
                          child: child,
                        ),
                        child: svg('2-detail'),
                      ),
                    if (id == 'dm') svg('3-base'),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
    return Semantics(
      button: true,
      child: InkWell(
        onTap: widget.onTap,
        onHover: (v) => setState(() => hover = v),
        onFocusChange: (v) => setState(() => focus = v),
        onHighlightChanged: (v) => setState(() => pressed = v),
        borderRadius: BorderRadius.circular(18),
        child: AnimatedContainer(
          duration: Duration(
            milliseconds: reduce
                ? 0
                : pressed
                ? 100
                : 200,
          ),
          curve: _ease,
          decoration: BoxDecoration(
            color: Color.lerp(
              c.bgChat,
              tone,
              pressed
                  ? .14
                  : active
                  ? .06
                  : 0,
            ),
            borderRadius: BorderRadius.circular(18),
            border: Border.all(
              width: focus ? 2 : 1,
              color: focus
                  ? c.accent
                  : active
                  ? Color.lerp(c.bgChat, tone, .8)!
                  : c.borderSubtle,
            ),
          ),
          padding: EdgeInsets.all(focus ? 9 : 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              art,
              Padding(
                padding: const EdgeInsets.fromLTRB(5, 12, 5, 7),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontSize: 16.8,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                    if (!widget.compact) ...[
                      const SizedBox(height: 5),
                      Text(
                        caption,
                        style: TextStyle(
                          color: c.textSecondary,
                          fontSize: 14,
                          height: 1.4,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class AccessChoices extends StatelessWidget {
  const AccessChoices({
    super.key,
    required this.isPrivate,
    required this.onChanged,
    this.channel = false,
  });
  final bool isPrivate;
  final bool channel;
  final ValueChanged<bool> onChanged;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    Widget option(bool private) {
      final selected = isPrivate == private;
      return Semantics(
        selected: selected,
        child: Material(
          color: selected ? c.surfaceSelected : c.bgChat,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(13),
            side: BorderSide(color: selected ? c.accent : c.borderSubtle),
          ),
          child: InkWell(
            onTap: () => onChanged(private),
            borderRadius: BorderRadius.circular(13),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      Icon(
                        private ? Icons.lock_outline : Icons.public,
                        size: 19,
                        color: selected ? c.accent : c.textSecondary,
                      ),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          channel
                              ? (private ? 'Приватный' : 'Открытый')
                              : (private ? 'Приватное' : 'Открытое'),
                          style: const TextStyle(fontWeight: FontWeight.w600),
                        ),
                      ),
                      if (selected)
                        Icon(
                          Icons.check_circle_rounded,
                          size: 18,
                          color: c.accent,
                        ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    private ? 'Только по приглашению' : 'Доступно в поиске',
                    style: TextStyle(color: c.textSecondary, fontSize: 13),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
    }

    return LayoutBuilder(
      builder: (context, box) =>
          box.maxWidth < 440 || MediaQuery.textScalerOf(context).scale(14) > 18
          ? Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                option(false),
                const SizedBox(height: 10),
                option(true),
              ],
            )
          : IntrinsicHeight(
              child: Row(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Expanded(child: option(false)),
                  const SizedBox(width: 12),
                  Expanded(child: option(true)),
                ],
              ),
            ),
    );
  }
}

class SpaceField extends StatelessWidget {
  const SpaceField(
    this.label,
    this.controller, {
    super.key,
    this.limit,
    this.lines = 1,
    this.onChanged,
    this.prefix,
    this.hint,
  });
  final String label;
  final TextEditingController controller;
  final int? limit;
  final int lines;
  final ValueChanged<String>? onChanged;
  final String? prefix, hint;
  @override
  Widget build(BuildContext context) {
    final c = GrchatColors.of(context);
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  label,
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
              if (limit != null)
                ValueListenableBuilder(
                  valueListenable: controller,
                  builder: (_, value, _) => Text(
                    '${value.text.characters.length} / $limit',
                    style: TextStyle(fontSize: 12, color: c.textMuted),
                  ),
                ),
            ],
          ),
          const SizedBox(height: 7),
          Semantics(
            label: label,
            child: TextField(
              controller: controller,
              maxLength: limit,
              maxLines: lines,
              onChanged: onChanged,
              decoration: InputDecoration(
                counterText: '',
                filled: true,
                fillColor: c.bgChat,
                prefixText: prefix,
                hintText: hint,
                enabledBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(11),
                  borderSide: BorderSide(color: c.borderSubtle),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
