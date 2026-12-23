// What an item's sheet says where the actions that change it would be, for an item of a space this account can't write.
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../ui/ui.dart';

class SpaceReadOnlyNotice extends StatelessWidget {
  const SpaceReadOnlyNotice({super.key});

  @override
  Widget build(BuildContext context) => AppAlert(
    key: const ValueKey('space-read-only'),
    severity: AlertSeverity.info,
    child: Text(context.t('space.item.readOnly')),
  );
}
