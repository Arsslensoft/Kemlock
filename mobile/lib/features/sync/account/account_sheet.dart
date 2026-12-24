/// The Klavidor Server account area, opened from the sync sheet: who the account is, and the places its own settings are:
/// the master password and the sign-in address, two-step login, passkeys, the Secret Key and Emergency Sheet, emergency
/// access, breach monitoring of the account's email, and erasing the account (which Google Play asks to reach from the
/// app). Each opens its own sheet; this one reads the profile and lists them.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../kemlock/km_account_changes.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_credentials.dart';
import 'account_delete.dart';
import 'account_email_breach.dart';
import 'account_emergency_access.dart';
import 'account_passkeys.dart';
import 'account_secret_key.dart';
import 'account_support.dart';
import 'account_two_step.dart';

/// Shows the account area of the vault's Klavidor Server sign-in.
Future<void> showKemlockAccount(BuildContext context) =>
    showAppBottomSheet<void>(context, label: context.t('kemlock.acct.title'), builder: (context) => const KemlockAccountSheet());

class KemlockAccountSheet extends ConsumerStatefulWidget {
  const KemlockAccountSheet({super.key});

  @override
  ConsumerState<KemlockAccountSheet> createState() => _KemlockAccountSheetState();
}

class _KemlockAccountSheetState extends ConsumerState<KemlockAccountSheet> with AccountRun<KemlockAccountSheet> {
  KmProfile? _profile;

  @override
  void initState() {
    super.initState();
    unawaited(_load());
  }

  Future<void> _load() async {
    final profile = await run((connection, account) => kemlockAccountChanges(ref, connection).profile());
    if (profile != null && mounted) setState(() => _profile = profile);
  }

  /// Opens [builder] as a sheet and reads the profile again when it closes: it may have changed the address or the steps.
  Future<void> _open(String label, WidgetBuilder builder) async {
    await showAppBottomSheet<void>(context, label: label, builder: builder);
    if (mounted) unawaited(_load());
  }

  @override
  Widget build(BuildContext context) {
    // The sign-in was removed (turning sync off, or erasing the account): there is nothing left to show
    ref.listen(syncProvider.select((sync) => sync.settings?.kemlock), (previous, next) {
      if (next == null && mounted) Navigator.of(context).maybePop();
    });
    final profile = _profile;
    final target = kemlockTargetOf(ref);
    final passwordless = profile != null && (profile.sso || !profile.hasPassword);
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.manage_accounts_rounded),
        title: context.t('kemlock.acct.title'),
        actions: [accountClose(context, busy: busy)],
        children: [
          SheetText(context.t('kemlock.acct.body', {'email': profile?.email ?? target?.email ?? ''})),
          ?alert,
          if (busy && profile == null) const LinearProgressIndicator(),
          if (profile != null) ...[
            if (profile.pendingEmail != null)
              AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.pendingEmail', {'email': profile.pendingEmail!}))),
            // Also offered where the account has none here: a server that took it over keeps no password record
            if (!passwordless || profile.canSetFirstPassword)
              AccountTile(
                key: const ValueKey('account-password'),
                icon: Icons.password_rounded,
                title: context.t(profile.canSetFirstPassword ? 'kemlock.acct.password.first.title' : 'kemlock.acct.password.title'),
                subtitle: context.t(profile.canSetFirstPassword ? 'kemlock.acct.password.first.hint' : 'kemlock.acct.password.hint'),
                onTap: () => _open(
                  context.t(profile.canSetFirstPassword ? 'kemlock.acct.password.first.title' : 'kemlock.acct.password.title'),
                  (_) => KemlockPasswordSheet(profile: profile),
                ),
              ),
            if (!passwordless)
              AccountTile(
                key: const ValueKey('account-email'),
                icon: Icons.alternate_email_rounded,
                title: context.t('kemlock.acct.email.title'),
                subtitle: context.t('kemlock.acct.email.hint'),
                onTap: () => _open(context.t('kemlock.acct.email.title'), (_) => KemlockEmailSheet(profile: profile)),
              ),
            AccountTile(
              key: const ValueKey('account-two-step'),
              icon: Icons.verified_user_outlined,
              title: context.t('kemlock.acct.twoStep.title'),
              subtitle: context.t(profile.twoStep ? 'kemlock.acct.twoStep.on' : 'kemlock.acct.twoStep.off'),
              onTap: () => _open(context.t('kemlock.acct.twoStep.title'), (_) => const KemlockTwoStepSheet()),
            ),
            AccountTile(
              key: const ValueKey('account-passkeys'),
              icon: Icons.fingerprint_rounded,
              title: context.t('kemlock.acct.passkeys.title'),
              subtitle: context.t('kemlock.acct.passkeys.hint'),
              onTap: () => _open(context.t('kemlock.acct.passkeys.title'), (_) => const KemlockPasskeysSheet()),
            ),
            AccountTile(
              key: const ValueKey('account-secret-key'),
              icon: Icons.vpn_key_outlined,
              title: context.t('kemlock.acct.secretKey.title'),
              subtitle: context.t(profile.hasSecretKey ? 'kemlock.acct.secretKey.hintOn' : 'kemlock.acct.secretKey.hintOff'),
              onTap: () => _open(context.t('kemlock.acct.secretKey.title'), (_) => KemlockSecretKeySheet(profile: profile)),
            ),
            AccountTile(
              key: const ValueKey('account-emergency'),
              icon: Icons.health_and_safety_outlined,
              title: context.t('kemlock.acct.emergency.title'),
              subtitle: context.t('kemlock.acct.emergency.hint'),
              onTap: () => _open(context.t('kemlock.acct.emergency.title'), (_) => const KemlockEmergencySheet()),
            ),
            AccountTile(
              key: const ValueKey('account-breach'),
              icon: Icons.mark_email_unread_outlined,
              title: context.t('kemlock.acct.breach.title'),
              subtitle: context.t('kemlock.acct.breach.hint'),
              onTap: () => _open(context.t('kemlock.acct.breach.title'), (_) => KemlockEmailBreachSheet(email: profile.email)),
            ),
            AccountTile(
              key: const ValueKey('account-delete'),
              icon: Icons.delete_forever_outlined,
              title: context.t('kemlock.acct.delete.title'),
              subtitle: context.t('kemlock.acct.delete.hint'),
              danger: true,
              onTap: () => _open(context.t('kemlock.acct.delete.title'), (_) => KemlockDeleteSheet(profile: profile)),
            ),
          ],
        ],
      ),
    );
  }
}
