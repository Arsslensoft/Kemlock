import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:http/http.dart' as http;

import '../../platform/network.dart';
import '../../vault/vault_controller.dart';
import '../../vault/vault_providers.dart';
import 'generator.dart';
import 'username_service.dart';
import 'username_settings.dart';

/// The client every request to a forwarding service goes through: a gated one, which makes no request while offline mode is on.
/// Tests override it with a `MockClient`, so none reaches the network.
final forwarderClientProvider = Provider<http.Client>((ref) => ref.watch(gatedClientProvider));

/// Makes the usernames: from the phone's secure random source, and the gated client for an alias.
final usernameServiceProvider = Provider<UsernameService>(
  (ref) => UsernameService(source: SecureByteSource(), client: ref.watch(forwarderClientProvider)),
);

/// The username generator's settings of the open vault: its kind, the person's address and domain, and each forwarding service's
/// token. They are kept encrypted inside the vault (`VaultStore.loadUsernameSettings`), never in the plain preferences, so a locked
/// vault has the defaults and nothing of them is held in memory. While no vault is open (as in a widget test) a change is kept in
/// memory only.
final usernameSettingsProvider = AsyncNotifierProvider<UsernameSettingsController, UsernameSettings>(UsernameSettingsController.new);

class UsernameSettingsController extends AsyncNotifier<UsernameSettings> {
  UsernameSettings? _unsaved;

  @override
  Future<UsernameSettings> build() async {
    _unsaved = null;
    final session = ref.watch(vaultControllerProvider.select((state) => state.session));
    if (session == null) return const UsernameSettings();
    try {
      return await ref.read(vaultStoreProvider).loadUsernameSettings(session);
    } catch (_) {
      // A value that won't open leaves the defaults, and doesn't keep the generator shut
      return const UsernameSettings();
    }
  }

  /// Takes [settings] in at once. They are sealed into the vault with [now], and otherwise by the next [save]: typing a token doesn't
  /// seal the vault's value at every key.
  Future<void> change(UsernameSettings settings, {bool now = false}) {
    state = AsyncData(settings);
    _unsaved = settings;
    return now ? save() : Future.value();
  }

  /// Saves what [change] has not saved yet. While no vault is open the change stays in memory only.
  Future<void> save() async {
    final settings = _unsaved;
    if (settings == null) return;
    try {
      final session = ref.read(vaultControllerProvider).session;
      if (session == null) return;
      _unsaved = null;
      await ref.read(vaultStoreProvider).saveUsernameSettings(settings, session);
    } catch (_) {
      // The change stands until the vault locks, and the sheet has no place to say a save failed
    }
  }
}
