import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';
import 'generator_body.dart';

export 'generator_body.dart' show GeneratorBody, GeneratorKind, GeneratorMode, keyGenerator;

/// Opens the generator; gives back the password or username picked with "Use this password" or "Use this username", or null when
/// the sheet is dismissed. [mode] is the tab it opens on, and [website] the address or host a username is for, which an alias
/// service shows beside the alias.
Future<String?> showGeneratorSheet(BuildContext context, {GeneratorMode mode = GeneratorMode.password, String? website}) =>
    showAppBottomSheet<String>(
      context,
      label: context.t(mode == GeneratorMode.username ? 'generator.username.title' : 'generator.title'),
      builder: (_) => GeneratorSheet(mode: mode, website: website),
    );

/// The generator in a sheet: its heading over [GeneratorBody], whose "Use this password" or "Use this username" closes the sheet
/// with what was picked.
class GeneratorSheet extends StatefulWidget {
  const GeneratorSheet({super.key, this.mode = GeneratorMode.password, this.website});

  /// The tab it opens on.
  final GeneratorMode mode;

  /// The website a username is for.
  final String? website;

  @override
  State<GeneratorSheet> createState() => _GeneratorSheetState();
}

class _GeneratorSheetState extends State<GeneratorSheet> {
  late var _mode = widget.mode;

  @override
  Widget build(BuildContext context) => Column(
    mainAxisSize: MainAxisSize.min,
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      DialogHeading(
        icon: const Icon(Icons.casino_outlined),
        title: context.t(_mode == GeneratorMode.username ? 'generator.username.title' : 'generator.title'),
      ),
      Flexible(
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
          child: GeneratorBody(
            mode: widget.mode,
            website: widget.website,
            onMode: (mode) => setState(() => _mode = mode),
            onUse: (_, value) {
              Navigator.of(context).pop(value);
              return Future.value(false);
            },
          ),
        ),
      ),
    ],
  );
}
