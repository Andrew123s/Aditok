import 'package:flutter/rendering.dart';
import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../session.dart';
import '../theme.dart';
import 'nav.dart';

/// A text of the language that is learned. Tapping a word in it shows what it means.
class Readable extends StatefulWidget {
  const Readable(this.text, {super.key, required this.session, this.style});

  final String text;
  final Session session;
  final TextStyle? style;

  @override
  State<Readable> createState() => _ReadableState();
}

class _ReadableState extends State<Readable> {
  final _shown = GlobalKey();

  void _tap(TapUpDetails tap) {
    final text = widget.text;
    final box = _shown.currentContext?.findRenderObject();
    if (box is! RenderParagraph || text.isEmpty) return;
    final at = box.getPositionForOffset(tap.localPosition).offset.clamp(0, text.length - 1);
    // A tap on the right half of a sign gives the place after it.
    final sign = [at, if (at > 0) at - 1].where((i) {
      final boxes = box.getBoxesForSelection(TextSelection(baseOffset: i, extentOffset: i + 1));
      return boxes.any((b) => b.toRect().inflate(1).contains(tap.localPosition));
    }).firstOrNull;
    if (sign == null || !RegExp(r'[\p{L}\p{M}\p{N}]', unicode: true).hasMatch(text[sign])) return;
    showWord(context, widget.session, text, sign);
  }

  @override
  Widget build(BuildContext context) => MouseRegion(
    cursor: SystemMouseCursors.click,
    child: GestureDetector(
      onTapUp: _tap,
      child: Spoken(widget.text, textKey: _shown, style: widget.style),
    ),
  );
}

/// Shows the word at a place in a text at the bottom of the screen.
Future<void> showWord(BuildContext context, Session session, String text, int at) {
  final p = Palette.of(context);
  return showModalBottomSheet<void>(
    context: context,
    backgroundColor: p.card,
    isScrollControlled: true,
    shape: RoundedRectangleBorder(
      side: BorderSide(color: p.ink, width: 2),
      borderRadius: const BorderRadius.vertical(top: Radius.circular(22)),
    ),
    builder: (_) => _WordSheet(session: session, text: text, at: at),
  );
}

class _WordSheet extends StatefulWidget {
  const _WordSheet({required this.session, required this.text, required this.at});

  final Session session;
  final String text;
  final int at;

  @override
  State<_WordSheet> createState() => _WordSheetState();
}

class _WordSheetState extends State<_WordSheet> {
  late final Future<Meaning> _found = widget.session.meaning(widget.text, widget.at);
  bool _saved = false;
  String? _note;

  Future<void> _try(Future<void> Function() work) async {
    try {
      await work();
    } on ApiException catch (error) {
      if (mounted) setState(() => _note = error.message);
    }
  }

  @override
  Widget build(BuildContext context) => SafeArea(
    child: Padding(
      padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
      child: FutureBuilder(
        future: _found,
        builder: (context, state) {
          if (state.hasError) return Text('${state.error}');
          final word = state.data;
          if (word == null) return const Text('Looking it up');
          final p = Palette.of(context);
          return Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Expanded(
                    child: Spoken(word.target, style: display(30, color: p.ink)),
                  ),
                  if (widget.session.can.speaks)
                    RoundButton(
                      Icons.volume_up_rounded,
                      label: 'Hear ${word.target}',
                      onTap: () => _try(() => widget.session.say(word.target)),
                    ),
                ],
              ),
              const SizedBox(height: 6),
              Text(word.meaning, style: Theme.of(context).textTheme.titleMedium),
              if (word.note.isNotEmpty) Text(word.note),
              if (word.ai)
                Text(
                  'An AI looked this up in the sentence. It can be wrong.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              const SizedBox(height: 16),
              AditokButton(
                _saved ? 'In your Library' : 'Save word',
                look: ButtonLook.learn,
                onPressed: _saved
                    ? null
                    : () => _try(() async {
                        await widget.session.saveWord(word.target, word.meaning, 'text');
                        if (mounted) setState(() => _saved = true);
                      }),
              ),
              if (_note != null) Note(_note!),
            ],
          );
        },
      ),
    ),
  );
}
