import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';

/// Under a result on the Generator tab: a bar of five that shows how strong it is, what that is in words, and how many characters
/// it has.
class ResultMeter extends StatelessWidget {
  const ResultMeter({super.key, required this.value, this.bars, required this.label, required this.color});

  /// The password or username shown.
  final String value;

  /// How much of the bar is filled, out of five; null for no bar.
  final int? bars;

  /// What the bar says in words, written in [color].
  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      if (bars case final bars?) ProgressBar(value: bars, total: 5, semanticsLabel: label),
      // Onto a second line rather than off the card, with large text
      Wrap(
        alignment: WrapAlignment.spaceBetween,
        spacing: 12,
        runSpacing: 2,
        children: [
          // A bar says it already
          ExcludeSemantics(
            excluding: bars != null,
            child: Text(label, style: AppType.caption.copyWith(color: color)),
          ),
          if (value.isNotEmpty)
            Text(
              context.t('generator.characters', {'count': value.characters.length}),
              style: AppType.caption.copyWith(color: context.palette.textSecondary),
            ),
        ],
      ),
    ],
  );
}

/// The buttons of the Generator tab: "Save as login", then another one and Copy side by side, or one under the other with large
/// text. A null callback takes its button away from use.
class PageActions extends StatelessWidget {
  const PageActions({
    super.key,
    required this.onSave,
    required this.againIcon,
    required this.againLabel,
    required this.onAgain,
    required this.onCopy,
  });

  final VoidCallback? onSave;

  /// "Again", or "Create an alias" for a username a service makes.
  final IconData againIcon;
  final String againLabel;
  final VoidCallback? onAgain;
  final VoidCallback? onCopy;

  @override
  Widget build(BuildContext context) {
    final again = OutlinedButton.icon(
      style: largeButtonStyle,
      onPressed: onAgain,
      icon: Icon(againIcon, size: 18),
      label: Text(againLabel, textAlign: TextAlign.center),
    );
    final copy = OutlinedButton.icon(
      style: largeButtonStyle,
      onPressed: onCopy,
      icon: const Icon(Icons.copy_rounded, size: 18),
      label: Text(context.t('logins.copy'), textAlign: TextAlign.center),
    );
    final stacked = MediaQuery.textScalerOf(context).scale(16) > 21;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 10,
      children: [
        Sheen(
          enabled: onSave != null,
          child: FilledButton(
            key: const ValueKey('generator-save'),
            style: largeButtonStyle,
            onPressed: onSave,
            child: Text(context.t('generator.recent.save'), textAlign: TextAlign.center),
          ),
        ),
        if (stacked) ...[
          again,
          copy,
        ] else
          Row(
            spacing: 10,
            children: [
              Expanded(child: again),
              Expanded(child: copy),
            ],
          ),
      ],
    );
  }
}
