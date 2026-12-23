/// Erasing the Kemlock Server account from the app (`DELETE /kem/v1/account`), which Google Play asks to be reachable
/// from inside the app. It is the one step that can't be undone, so it asks four things: that the person has read what
/// goes, the account's address typed back, the master password again, and, when the account has a second step on, a fresh
/// code of it. The server erases the account and its vault (or, when its admin set a grace period, schedules it); either
/// way this phone then forgets the sign-in, and the items stay in this phone's own vault.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../../../vault/vault_providers.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_session.dart' show keyKemlockAccount, keyKemlockCache, keyKemlockSession;
import '../kemlock_move.dart';
import '../sync.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_support.dart';
import 'kemlock_secret_keys.dart';

/// Whether what was typed is the account's address: the check that this is no slip of a finger.
bool confirmsEmail(String typed, String email) {
  final wanted = email.trim().toLowerCase();
  return wanted.isNotEmpty && typed.trim().toLowerCase() == wanted;
}

class KemlockDeleteSheet extends ConsumerStatefulWidget {
  const KemlockDeleteSheet({super.key, required this.profile});

  final KmProfile profile;

  @override
  ConsumerState<KemlockDeleteSheet> createState() => _KemlockDeleteSheetState();
}

class _KemlockDeleteSheetState extends ConsumerState<KemlockDeleteSheet> with AccountRun<KemlockDeleteSheet> {
  final _typed = TextEditingController();
  final _password = TextEditingController();
  final _proof = TextEditingController();
  var _understood = false;
  var _sent = false;

  @override
  void initState() {
    super.initState();
    for (final controller in [_typed, _password, _proof]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final controller in [_typed, _password, _proof]) {
      controller.dispose();
    }
    super.dispose();
  }

  KmProfile get _profile => widget.profile;

  bool get _ready =>
      !busy &&
      _profile.hasPassword &&
      _understood &&
      confirmsEmail(_typed.text, _profile.email) &&
      _password.text.isNotEmpty &&
      (!_profile.twoStep || _proof.text.trim().isNotEmpty);

  Future<void> _mailCode() async {
    final sent = await run((connection, account) => kemlockAccountChanges(ref, connection).mailProofCode().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Future<void> _delete() async {
    final keys = kemlockSecretKeysOf(ref);
    final target = kemlockTargetOf(ref);
    final session = ref.read(vaultControllerProvider).session;
    if (keys == null || target == null || session == null) return;
    final held = await keys.held(Uri.parse(target.home.url), _profile.userId);
    final bool? erased;
    try {
      erased = await run((connection, account) async {
        await kemlockAccountChanges(
          ref,
          connection,
        ).deleteAccount(profile: _profile, password: _password.text, proof: _proof.text, secretKey: held);
        return true;
      });
    } finally {
      // The keys were loaded for this erasure only
      held.wipeKeys();
    }
    if (erased != true) return;
    // The account is gone (or scheduled to go): this phone forgets the sign-in, as "Turn off" does, with no request to make
    final vault = ref.read(vaultStoreProvider);
    for (final key in const [keyKemlockSession, keyKemlockAccount, keyKemlockCache, keyKemlockSecretKeys]) {
      vault.removeEncryptedValue(key);
    }
    keys.clearKeys();
    final store = ref.read(syncProvider.notifier);
    await store.saveSettings((store.snapshot.settings ?? noSync).copyWith(kemlock: null), session);
    // An unfinished move goes with the account, or the vault's own entries would wait for it for ever
    ref.read(kemlockMoveProvider.notifier).forget();
    await store.forgetScope(kemlockScope, session);
    if (mounted) Navigator.of(context).maybePop();
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: Icon(Icons.delete_forever_outlined, color: p.error),
        title: context.t('kemlock.acct.delete.title'),
        actions: [
          accountClose(context, busy: busy),
          FilledButton(
            key: const ValueKey('account-delete-confirm'),
            style: FilledButton.styleFrom(backgroundColor: p.error, foregroundColor: p.onError),
            onPressed: _ready ? _delete : null,
            child: Text(context.t('kemlock.acct.delete.confirm')),
          ),
        ],
        children: [
          AppAlert(severity: AlertSeverity.error, child: Text(context.t('kemlock.acct.delete.warning'))),
          SheetText(context.t('kemlock.acct.delete.body')),
          ?alert,
          if (!_profile.hasPassword)
            AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.delete.noPassword')))
          else ...[
            CheckboxListTile(
              key: const ValueKey('account-delete-understood'),
              value: _understood,
              onChanged: busy ? null : (value) => setState(() => _understood = value ?? false),
              controlAffinity: ListTileControlAffinity.leading,
              contentPadding: EdgeInsets.zero,
              title: Text(context.t('kemlock.acct.delete.understood')),
            ),
            accountField(
              context,
              controller: _typed,
              label: context.t('kemlock.acct.delete.typed', {'email': _profile.email}),
              enabled: !busy,
              keyboard: TextInputType.emailAddress,
              fieldKey: const ValueKey('account-delete-typed'),
            ),
            accountField(
              context,
              controller: _password,
              label: context.t('kemlock.acct.password.current'),
              enabled: !busy,
              obscure: true,
              autofill: const [AutofillHints.password],
              fieldKey: const ValueKey('account-delete-password'),
            ),
            if (_profile.twoStep) ProofField(controller: _proof, enabled: !busy, onSend: _mailCode, sent: _sent, canSend: _profile.mail),
            if (busy) const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }
}
