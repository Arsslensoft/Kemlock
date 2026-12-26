// The five words two devices compare before one lets the other in: large and apart, as a fingerprint's digits are,
// so they are read one by one and not skimmed as part of the sentence before them.

import 'package:material_ui/material_ui.dart';

import '../../ui/ui.dart';

/// [phrase]'s words, each on its own. A screen reader reads them as one line.
class PhraseView extends StatelessWidget {
  const PhraseView({super.key, required this.phrase});

  final String phrase;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Semantics(
      container: true,
      label: phrase,
      child: ExcludeSemantics(
        child: Wrap(
          spacing: 14,
          runSpacing: 6,
          children: [
            for (final word in phrase.split(' '))
              Text(
                word,
                style: AppType.mono(fontSize: 18, fontWeight: FontWeight.w600, color: p.text),
              ),
          ],
        ),
      ),
    );
  }
}
