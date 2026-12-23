// What an item's sheet says where the actions that change it would be, for an item of a space this account can't write, and
// what it says for one whose space is gone.
import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../models/vault_entry.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import 'hidden_passwords.dart';

class SpaceReadOnlyNotice extends StatelessWidget {
  const SpaceReadOnlyNotice({super.key});

  @override
  Widget build(BuildContext context) =>
      AppAlert(key: const ValueKey('space-read-only'), severity: AlertSeverity.info, child: Text(context.t('space.item.readOnly')));
}

/// Says that the space [entry] is in is gone (`HiddenPasswords.spaceGone`), and takes the item back to the person's own.
/// Takes no room for any other item.
class SpaceGoneNotice extends ConsumerWidget {
  const SpaceGoneNotice({super.key, required this.entry, this.closes = true, this.save});

  final VaultEntry<Object?> entry;

  /// Whether the sheet or page this is on shows [entry] alone, and closes once it is taken home under its new id.
  final bool closes;

  /// Saves what is typed and not saved yet, before the item is taken home; false stops that.
  final Future<bool> Function()? save;

  Future<void> _takeHome(BuildContext context, WidgetRef ref) async {
    final route = ModalRoute.of(context);
    final navigator = Navigator.of(context);
    final notifier = ref.read(vaultControllerProvider.notifier);
    if (save != null && !await save!()) return;
    final moved = await notifier.moveToJustMe(entry);
    if (moved && closes && route != null && route.isCurrent && !route.isFirst) navigator.pop();
  }

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    if (!ref.watch(hiddenPasswordsProvider.select((spaces) => spaces.spaceGone(entry.spaceId)))) return const SizedBox.shrink();
    return Padding(
      padding: const EdgeInsets.only(top: 4, bottom: 12),
      child: AppAlert(
        key: const ValueKey('space-gone'),
        severity: AlertSeverity.info,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(context.t('space.item.gone')),
            TextButton(
              key: const ValueKey('space-gone-home'),
              onPressed: () => unawaited(_takeHome(context, ref)),
              child: Text(context.t('space.item.moveHome')),
            ),
          ],
        ),
      ),
    );
  }
}
