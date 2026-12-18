/// What the Kemlock Server account sheets share: running a call with the open account, the words for what went wrong, and
/// the fields every proof and password step has.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../../../vault/vault_providers.dart';
import '../kemlock/km_account.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_emergency_access.dart';
import '../kemlock/km_models.dart';
import '../kemlock/km_register.dart';
import '../kemlock/km_secret_key_entry.dart';
import '../kemlock/km_webauthn_create.dart';
import '../kemlock_flow.dart';
import '../kemlock_host_factory.dart';
import '../kemlock_setup.dart' show kemlockProblemText;
import '../sync_sheet_frame.dart' show SheetText;
import '../sync_store.dart';
import 'kemlock_secret_keys.dart';

/// The server's own refusals of an account step, by the problem's slug (the end of its `type`), and the end of the
/// `kemlock.acct.problem.*` message id each has. [KmApi] files a 401 or 403 as `auth` and a 409 as `stale`, whatever the slug,
/// so these are matched on the slug alone.
const _refusalSlugs = {
  'sso-managed': 'ssoManaged',
  'no-password': 'noPassword',
  'email-taken': 'emailTaken',
  'mail-off': 'mailOff',
  'account-changed': 'accountChanged',
  'passwordless-not-ready': 'passwordlessNotReady',
  'key-version-stale': 'keyVersionStale',
};

/// The words for what stopped an account step: the account's own refusals first, the sign-in and server problems as the
/// sign-in sheet says them.
String accountProblemText(BuildContext context, Object error) => switch (error) {
  KmAccountError(:final issue) => context.t('kemlock.acct.problem.${issue.name}'),
  KmRegisterError(:final issue) => context.t('kemlock.acct.register.problem.${issue.name}'),
  KmEmergencyError(:final issue) => context.t('kemlock.acct.emergency.problem.${issue.name}'),
  KmWebauthnError(:final issue) => context.t('kemlock.acct.webauthn.problem.${issue.name}'),
  KmSecretKeyEntryError(:final problem) => context.t('kemlock.acct.secretKey.problem.${problem.name}'),
  KmError(slug: 'email-proof-required') => context.t('kemlock.acct.breach.proofFirst'),
  KmError(:final slug?) when _refusalSlugs.containsKey(slug) => context.t('kemlock.acct.problem.${_refusalSlugs[slug]}'),
  KmError(problem: KmProblem.server || KmProblem.stale || KmProblem.auth, status: 400 || 403 || 409 || 422) => context.t(
    'kemlock.acct.problem.refused',
  ),
  _ => kemlockProblemText(context, error),
};

/// Runs [action] with the connection to the server in use and the open account, for the vault's Kemlock Server target.
/// Throws a `sessionEnded` [KmError] when the vault has none (signed out, locked, offline).
Future<T> kemlockAccountRun<T>(WidgetRef ref, Future<T> Function(KmConnection connection, KmAccount account) action) {
  final host = ref.read(kemlockHostProvider);
  final target = ref.read(syncProvider).settings?.kemlock;
  if (host == null || target == null) throw const KmError(KmProblem.sessionEnded, reason: 'signed-out');
  return host.withAccount(target, action);
}

/// The vault's Secret Keys and pins, over its sealed values. Null while the vault is locked.
VaultKmSecretKeyStore? kemlockSecretKeysOf(WidgetRef ref) {
  final session = ref.read(vaultControllerProvider).session;
  if (session == null) return null;
  return VaultKmSecretKeyStore(VaultKmValues(ref.read(vaultStoreProvider), session));
}

/// The account's own changes over [connection], with the phone's OPAQUE and key derivation.
///
/// The downgrade pins the sign-in left (the Secret Key version, the protocol, the server's `opaque2` identity key) are passed
/// along, so a server that answers a password proof or a new record with less than this phone saw is refused, never trusted for
/// the profile it says.
KmAccountChanges kemlockAccountChanges(WidgetRef ref, KmConnection connection) {
  final parts = ref.read(kemlockSetupPartsProvider);
  final keys = kemlockSecretKeysOf(ref);
  return KmAccountChanges(
    connection: connection,
    opaque: parts.opaque,
    opaque2: parts.opaque2,
    pins: keys,
    loadPinnedOpaque2ServerKey: keys?.opaque2ServerKey,
    argon2: parts.argon2,
    clock: ref.read(clockProvider),
  );
}

/// The server and account the vault signs in with, or null.
KemlockTarget? kemlockTargetOf(WidgetRef ref) => ref.read(syncProvider).settings?.kemlock;

/// State every account sheet has: whether a call runs, what it failed with and what it said when it went well.
mixin AccountRun<T extends ConsumerStatefulWidget> on ConsumerState<T> {
  var busy = false;
  Object? error;
  String? notice;

  /// Runs [action] with the open account. Returns its result, or null after showing what failed. A [keepNotice] run, such as
  /// the list read again behind a step that just went well, leaves what the sheet said of that step on screen.
  Future<R?> run<R>(Future<R> Function(KmConnection connection, KmAccount account) action, {String? done, bool keepNotice = false}) async {
    setState(() {
      busy = true;
      error = null;
      if (!keepNotice) notice = null;
    });
    try {
      final result = await kemlockAccountRun(ref, action);
      if (mounted && done != null) setState(() => notice = done);
      return result;
    } catch (e) {
      if (mounted) setState(() => error = e);
      return null;
    } finally {
      if (mounted) setState(() => busy = false);
    }
  }

  /// The alert for what failed or went well, or nothing.
  Widget? get alert {
    if (error case final problem?) {
      return AppAlert(severity: AlertSeverity.error, child: Text(accountProblemText(context, problem)));
    }
    if (notice case final text?) return AppAlert(severity: AlertSeverity.success, child: Text(text));
    return null;
  }
}

/// A text field of the account sheets: no suggestions, no learning, the keyboard of what it takes.
Widget accountField(
  BuildContext context, {
  required TextEditingController controller,
  required String label,
  bool enabled = true,
  bool obscure = false,
  bool mono = false,
  String? helper,
  TextInputType? keyboard,
  Iterable<String>? autofill,
  ValueChanged<String>? onSubmitted,
  Key? fieldKey,
}) => TextField(
  key: fieldKey,
  enableIMEPersonalizedLearning: false,
  controller: controller,
  enabled: enabled,
  obscureText: obscure,
  autocorrect: false,
  enableSuggestions: false,
  keyboardType: keyboard,
  autofillHints: autofill,
  onSubmitted: onSubmitted,
  style: mono ? AppType.mono(fontSize: 14, color: context.palette.text) : null,
  decoration: InputDecoration(labelText: label, helperText: helper, helperMaxLines: 3),
);

/// The fresh proof of a second step: a code typed, with "Send me a code" when the server can mail one.
class ProofField extends StatelessWidget {
  const ProofField({
    super.key,
    required this.controller,
    required this.enabled,
    required this.onSend,
    this.sent = false,
    this.canSend = true,
  });

  final TextEditingController controller;
  final bool enabled;

  /// Mails the code.
  final VoidCallback onSend;
  final bool sent;
  final bool canSend;

  @override
  Widget build(BuildContext context) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      SheetText(context.t('kemlock.acct.proof.body')),
      accountField(
        context,
        controller: controller,
        label: context.t('kemlock.acct.proof.field'),
        enabled: enabled,
        keyboard: TextInputType.visiblePassword,
        autofill: const [AutofillHints.oneTimeCode],
        fieldKey: const ValueKey('account-proof'),
      ),
      if (canSend)
        Align(
          alignment: AlignmentDirectional.centerStart,
          child: TextButton(
            key: const ValueKey('account-proof-send'),
            onPressed: enabled ? onSend : null,
            child: Text(context.t(sent ? 'kemlock.acct.proof.sendAgain' : 'kemlock.acct.proof.send')),
          ),
        ),
    ],
  );
}

/// The row of a hub list: an icon, a title with what it is for, and a chevron.
class AccountTile extends StatelessWidget {
  const AccountTile({super.key, required this.icon, required this.title, required this.subtitle, required this.onTap, this.danger = false});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback? onTap;
  final bool danger;

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return ListTile(
      contentPadding: EdgeInsets.zero,
      leading: Icon(icon, color: danger ? p.error : p.textSecondary),
      title: Text(
        title,
        style: AppType.body1.copyWith(color: danger ? p.error : p.text, fontWeight: FontWeight.w600),
      ),
      subtitle: Text(subtitle, style: AppType.body2.copyWith(color: p.textSecondary)),
      trailing: const Icon(Icons.chevron_right_rounded),
      onTap: onTap,
    );
  }
}

/// A close button for a sheet, disabled while [busy].
Widget accountClose(BuildContext context, {required bool busy}) =>
    FilledButton(onPressed: busy ? null : () => Navigator.of(context).pop(), child: Text(context.t('export.close')));
