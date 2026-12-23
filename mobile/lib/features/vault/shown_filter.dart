import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'vault_items.dart';

/// The kind the Vault tab is showing, which the tab watches: it starts on Logins and is forgotten once the tab is left.
/// What opens something from outside the tab reads it, to lead with the kind on show.
final shownVaultFilterProvider = NotifierProvider.autoDispose<ShownVaultFilter, VaultFilter>(ShownVaultFilter.new);

class ShownVaultFilter extends Notifier<VaultFilter> {
  @override
  VaultFilter build() => VaultFilter.logins;

  void show(VaultFilter filter) => state = filter;

  /// Turns to [kind], of which an item was just added, unless every kind is on show.
  void showAdded(VaultFilter kind) {
    if (state != VaultFilter.all) state = kind;
  }
}
