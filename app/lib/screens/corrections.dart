import 'package:material_ui/material_ui.dart';

import '../api.dart';
import '../language.dart';
import '../parts.dart';
import '../theme.dart';

/// The better sentence, with the changed part underlined.
class BetterSentence extends StatelessWidget {
  const BetterSentence(this.correction, {super.key, this.size = 27});

  final Correction correction;
  final double size;

  @override
  Widget build(BuildContext context) {
    final p = Palette.of(context);
    return DisplayScale(
      child: Text.rich(
        TextSpan(
          style: display(size, color: p.ink).copyWith(height: 1.3),
          children: [
            for (final part in correction.parts)
              TextSpan(
                text: part.text,
                style: part.was == null
                    ? null
                    : TextStyle(
                        decoration: TextDecoration.underline,
                        decorationColor: p.vermilionText,
                        decorationThickness: 1.6,
                      ),
              ),
          ],
        ),
        locale: Speaking.of(context).locale,
        textDirection: Speaking.of(context).direction,
      ),
    );
  }
}

/// One correction with what was heard and why.
class CorrectionText extends StatelessWidget {
  const CorrectionText(this.correction, {super.key, this.size = 27, this.verb = 'I heard'});

  final Correction correction;
  final double size;
  final String verb;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      BetterSentence(correction, size: size),
      const SizedBox(height: 8),
      Text.rich(
        TextSpan(
          children: [
            TextSpan(
              text: correction.doubt
                  ? 'Perhaps. Two of three AI models would change '
                  : correction.maybe
                  ? 'I may have heard '
                  : '$verb ',
            ),
            TextSpan(
              text: correction.wrong.isEmpty ? correction.said : correction.wrong,
              locale: Speaking.of(context).locale,
              style: const TextStyle(fontWeight: FontWeight.w700),
            ),
            const TextSpan(text: '. '),
            TextSpan(text: correction.reason),
          ],
        ),
      ),
    ],
  );
}
