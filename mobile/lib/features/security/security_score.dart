// The summary ring of the Security hub: the score of the report (docs/security-reports.md, section 4, "The score"), 0 to 100, as
// core's engine works it out, or "No score yet" while there is none.
library;

import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';

/// The colour a score is drawn in: green from 80, amber from 50, red below.
Color scoreColor(AppPalette palette, int score) => score >= 80
    ? palette.success
    : score >= 50
    ? palette.warning
    : palette.error;

/// A ring filled to [score] per cent with the number in it, or an empty ring and "No score yet" when [score] is null.
class SecurityScoreRing extends StatelessWidget {
  const SecurityScoreRing({super.key, required this.score});

  final int? score;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final score = this.score;
    final label = context.t('security.score.title');
    return Semantics(
      container: true,
      label: label,
      value: score == null ? context.t('security.score.none') : context.t('security.score.value', {'score': score}),
      child: ExcludeSemantics(
        child: Row(
          spacing: 16,
          children: [
            SizedBox.square(
              dimension: 88,
              child: Stack(
                fit: StackFit.expand,
                alignment: Alignment.center,
                children: [
                  CircularProgressIndicator(
                    key: const ValueKey('security-score-ring'),
                    value: (score ?? 0) / 100,
                    strokeWidth: 8,
                    backgroundColor: p.divider,
                    color: score == null ? p.divider : scoreColor(p, score),
                    strokeCap: StrokeCap.round,
                  ),
                  Center(
                    child: Text(
                      score == null ? '–' : '$score',
                      key: const ValueKey('security-score-value'),
                      style: AppType.h5.copyWith(color: p.text, fontSize: 26),
                    ),
                  ),
                ],
              ),
            ),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                spacing: 2,
                children: [
                  Text(label, style: AppType.h6.copyWith(color: p.text)),
                  Text(
                    score == null ? context.t('security.score.none') : context.t('security.score.hint'),
                    key: const ValueKey('security-score-caption'),
                    style: AppType.body2.copyWith(color: p.textSecondary),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
