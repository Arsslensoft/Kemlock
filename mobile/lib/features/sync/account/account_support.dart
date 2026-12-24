/// What the Klavidor Server account sheets share: running a call with the open account, the words for what went wrong, and
/// the fields every proof and password step has.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../core/public_suffixes.dart';
import '../../../crypto/account/encoding.dart' show wipe;
import '../../../crypto/account/prf_wrap.dart' show prfEvalInput;
import '../../../i18n/messages.dart';
import '../../../platform/platform_passkeys.dart';
import '../../../platform/secret_selection.dart';
import '../../../platform/security_keys.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../../../vault/vault_providers.dart';
import '../../security_keys/pin_forms.dart';
import '../../settings/auto_lock.dart';
import '../kemlock/km_account.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_auth_api.dart' show KmPasskeyOptions;
import '../kemlock/km_emergency_access.dart';
import '../kemlock/km_fresh_proof.dart';
import '../kemlock/km_models.dart';
import '../kemlock/km_passkey.dart';
import '../kemlock/km_platform_passkey.dart';
import '../kemlock/km_register.dart';
import '../kemlock/km_secret_key_entry.dart';
import '../kemlock/km_two_step_api.dart';
import '../kemlock/km_webauthn_create.dart';
import '../kemlock_flow.dart';
import '../kemlock_host_factory.dart';
import '../kemlock_key_step.dart';
import '../kemlock_setup.dart' show kemlockProblemText;
import '../sync_sheet_frame.dart' show SheetText;
import '../sync_store.dart';
import 'kemlock_secret_keys.dart';
import 'refused_passkey.dart';

export '../../../platform/secret_selection.dart' show SecretSelection, secretTextMenu;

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
  'last-way-in': 'lastWayIn',
  'email-change-stale': 'emailChangeStale',
  // An account with nothing to prove it with (no password, no step, no passkey), and a session too old to add its first passkey
  'add-passkey-first': 'addPasskeyFirst',
  'sign-in-again': 'signInAgain',
  // A code typed while setting up a second step
  'code-wrong': 'codeWrong',
};

/// The server's own words for a fresh proof it refused, as its 400 `detail` says them, and the end of the `kemlock.acct.problem.*`
/// message id each has; null for any other 400. The server gives no slug for the proof's own refusals, so the words are matched, as the
/// browser extension does.
String? _proofRefusal(String detail) {
  final text = detail.toLowerCase();
  // The same two refusals as the slugs `add-passkey-first` and `sign-in-again`, for a server that names them in words only
  if (text.contains('nothing to prove it with') || text.contains('add a passkey first')) return 'addPasskeyFirst';
  if (text.contains('sign in again to add') || text.contains('session is not fresh')) return 'signInAgain';
  if (text.contains('fresh proof is needed')) return 'proofNeeded';
  if (text.contains('not the password')) return 'proofNotPassword';
  if (text.contains('wrong or has run out')) return 'proofWrong';
  if (text.contains('login state') || text.contains('login has expired')) return 'proofExpired';
  return null;
}

/// The words for what stopped an account step: the account's own refusals first, the sign-in and server problems as the
/// sign-in sheet says them.
String accountProblemText(BuildContext context, Object error) => switch (error) {
  KmPasskeyNotAdded(:final cause) => context.t('kemlock.acct.passkeys.notAdded', {'reason': accountProblemText(context, cause)}),
  KmAccountError(:final issue) => context.t('kemlock.acct.problem.${issue.name}'),
  KmRegisterError(:final issue) => context.t('kemlock.acct.register.problem.${issue.name}'),
  KmEmergencyError(:final issue) => context.t('kemlock.acct.emergency.problem.${issue.name}'),
  KmWebauthnError(:final issue) => context.t('kemlock.acct.webauthn.problem.${issue.name}'),
  KmSecretKeyEntryError(:final problem) => context.t('kemlock.acct.secretKey.problem.${problem.name}'),
  KmError(slug: 'email-proof-required') => context.t('kemlock.acct.breach.proofFirst'),
  KmError(:final slug?) when slug == 'add-passkey-first' || slug == 'sign-in-again' => context.t(
    'kemlock.acct.problem.${_refusalSlugs[slug]}',
  ),
  KmError(status: 400, :final message?) when _proofRefusal(message) != null => context.t('kemlock.acct.problem.${_proofRefusal(message)}'),
  KmError(:final slug?) when _refusalSlugs.containsKey(slug) => context.t('kemlock.acct.problem.${_refusalSlugs[slug]}'),
  // A step of an account that is signed in: a 401 is the code or password given for it, a mistyped authenticator code
  // above all, never the sign-in's email and password
  KmError(problem: KmProblem.auth, status: 401) => context.t('kemlock.acct.problem.notAccepted'),
  KmError(problem: KmProblem.server || KmProblem.stale || KmProblem.auth, status: 400 || 403 || 409 || 422) => context.t(
    'kemlock.acct.problem.refused',
  ),
  _ => kemlockProblemText(context, error),
};

/// Runs [action] with the connection to the server in use and the open account, for the vault's Klavidor Server target.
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
    } on SecurityKeyCancelled {
      return null;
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
/// Fields marked [secret] or [obscure] route selection copy/cut through [SecretSelection] and [secretTextMenu].
Widget accountField(
  BuildContext context, {
  required TextEditingController controller,
  required String label,
  bool enabled = true,
  bool obscure = false,
  bool mono = false,
  bool secret = false,
  String? helper,
  TextInputType? keyboard,
  Iterable<String>? autofill,
  ValueChanged<String>? onSubmitted,
  Key? fieldKey,
}) {
  final style = mono ? AppType.mono(fontSize: 14, color: context.palette.text) : null;
  final decoration = InputDecoration(labelText: label, helperText: helper, helperMaxLines: 3);
  if (secret || obscure) {
    return SecretSelection(
      child: TextField(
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
        contextMenuBuilder: secretTextMenu,
        style: style,
        decoration: decoration,
      ),
    );
  }
  return TextField(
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
    style: style,
    decoration: decoration,
  );
}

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

/// Which kind of fresh proof the person is giving in [FreshProofFields].
enum ProofMode { password, passkey, code }

/// Resolves a chosen [mode] against what this account can prove with: master password only when [passwordAllowed],
/// passkey or security key only when [passkeyAllowed], else a code.
ProofMode resolveProofMode(ProofMode mode, {required bool passwordAllowed, required bool passkeyAllowed}) => switch (mode) {
  ProofMode.password when passwordAllowed => ProofMode.password,
  ProofMode.passkey when passkeyAllowed => ProofMode.passkey,
  ProofMode.code => ProofMode.code,
  _ when passwordAllowed => ProofMode.password,
  _ when passkeyAllowed => ProofMode.passkey,
  _ => ProofMode.code,
};

/// The proof a form starts with: master password when allowed (password account with no second step on), a code when a
/// second step is on, or a passkey for a passkey-only account. That account starts with a code too when [codeBeforeKey]:
/// the phone has no passkeys of its own, so a passkey proof would ask for a security key, and a code can be mailed.
ProofMode defaultProofMode({
  required bool passwordAllowed,
  required bool twoStepOn,
  required bool passkeyAllowed,
  bool codeBeforeKey = false,
}) {
  if (passwordAllowed) return ProofMode.password;
  if (twoStepOn) return ProofMode.code;
  if (passkeyAllowed && !codeBeforeKey) return ProofMode.passkey;
  return ProofMode.code;
}

/// Whether the phone's credential provider can be asked for a passkey, which it never can on iOS.
Future<bool> phoneHasPasskeys(WidgetRef ref) async {
  final info = await ref
      .read(platformPasskeysProvider)
      .info()
      .timeout(const Duration(seconds: 3), onTimeout: () => KmPlatformPasskeyInfo.unsupported);
  return info.supported;
}

/// What the person chose as the fresh proof of a change: a code (an authenticator code, a mailed one or the recovery code), the
/// master password, or a passkey / security key assertion. A password is taken as typed, never trimmed.
class TypedProof {
  const TypedProof({this.code = '', this.password, this.passkey = false});

  final String code;

  /// The master password, when the person chose to prove with it; else null.
  final String? password;

  /// Whether the person chose to prove with a passkey or security key (prompted when the request runs).
  final bool passkey;

  bool get isEmpty => !passkey && (password == null || password!.isEmpty) && code.trim().isEmpty;
}

/// The master password proved again as `{loginState, finalization}`: a fresh OPAQUE login, with the Secret Key this phone holds.
/// A login state is single use and short-lived, so call this as late as the request allows. Throws `KmAccountError(wrongPassword)`
/// for a wrong password.
Future<Map<String, Object?>> provePassword(WidgetRef ref, KmConnection connection, String password) async {
  final keys = kemlockSecretKeysOf(ref);
  final target = kemlockTargetOf(ref);
  if (keys == null || target == null) throw const KmError(KmProblem.sessionEnded, reason: 'signed-out');
  final changes = kemlockAccountChanges(ref, connection);
  final profile = await changes.profile();
  final held = await keys.held(Uri.parse(target.home.url), profile.userId);
  try {
    return (await changes.proveCurrent(profile, password, secretKey: held)).body;
  } finally {
    held.wipeKeys();
  }
}

/// Signs [options] for [server] to answer a fresh account proof (`POST /account/two-factor/proof/webauthn/options`),
/// throwing [SecurityKeyCancelled] when the person dismisses the prompt.
typedef KemlockProofAsserter = Future<KmPasskeyAssertion> Function(
  BuildContext context,
  WidgetRef ref,
  KmPasskeyOptions options,
  KmConnection connection,
);

/// The asserter that answers WebAuthn fresh proofs on account sheets. Tests may override this provider, or
/// [platformPasskeysProvider] / [securityKeysProvider].
final kemlockProofAsserterProvider = Provider<KemlockProofAsserter>((ref) => _assertAccountProof);

/// The phone's own passkey where it can work, as sign-in offers it: only when the site's `assetlinks.json` names this app.
/// Otherwise, or when the phone has none for the account or fails, a security key over NFC or USB. A closed prompt is a
/// cancel either way.
Future<KmPasskeyAssertion> _assertAccountProof(
  BuildContext context,
  WidgetRef ref,
  KmPasskeyOptions options,
  KmConnection connection,
) async {
  final server = connection.server;
  final nfcMessage = context.t('kemlock.key.hold.ios');
  final nfcFailure = context.t('securityKeys.nfc.failed');
  final pinBody = context.t('kemlock.key.pin');
  final platform = ref.read(platformPasskeysProvider);
  final keys = ref.read(securityKeysProvider);
  final holds = ref.read(autoLockHoldsProvider);
  final clock = ref.read(clockProvider);
  final suffixes = await ref.read(publicSuffixListProvider.future);
  if (!kmPasskeyRpIdAllowed(options.rpId, server, suffixes: suffixes)) {
    throw KmKeyStepError(KmKeyProblem.otherAddress, rpId: options.rpId);
  }
  final info = await platform.info().timeout(const Duration(seconds: 3), onTimeout: () => KmPlatformPasskeyInfo.unsupported);
  final package = info.package;
  if (info.supported && package != null && await _siteNamesApp(connection, options.rpId, package)) {
    try {
      // The provider's screen covers the app, which must not lock under it
      return await holds.withHeld(() => KmPlatformAsserter(platform, suffixes: suffixes).assertion(options, prfEvalInput, server));
    } on KmPlatformPasskeyError catch (e) {
      // The credential may be on a hardware key, which the provider doesn't hold
      if (!const {'noCredential', 'unsupported', 'failed'}.contains(e.code)) rethrow;
      if (!kmCanReachKey(await keys.capabilities())) rethrow;
    }
  }
  if (!kmCanReachKey(await keys.capabilities())) {
    throw const KmWebauthnError(KmWebauthnIssue.unavailable);
  }
  final step = KmKeyStep(
    keys: keys,
    hold: holds.hold,
    nfcMessage: nfcMessage,
    nfcFailure: nfcFailure,
    now: clock,
    suffixes: suffixes,
    withPrf: false,
    askPin: (wrong) async => context.mounted ? showKeyPinPromptFor(context, body: pinBody, wrong: wrong) : null,
  );
  return step.assertion(options, prfEvalInput, server);
}

/// Whether [rpId]'s `assetlinks.json`, which Credential Manager checks itself, names [package]. A file that can't be
/// read names nothing.
Future<bool> _siteNamesApp(KmConnection connection, String rpId, String package) async {
  try {
    return assetLinksNameApp(await connection.api.assetLinks(connection.server, host: rpId), package);
  } on KmError {
    return false;
  }
}

/// Proves the owner with a passkey or security key registered on the account: fetches single-use options from
/// `POST /account/two-factor/proof/webauthn/options`, asks the phone's credential provider or a security key to sign
/// them, and returns `PublicKeyCredential.toJSON()` for [KmFreshProof.webauthn]. Throws [SecurityKeyCancelled] when
/// the prompt is dismissed, or `KmAccountError(proofNeeded)` when the server reports no credentials (404).
Future<Map<String, Object?>> proveWebauthn(BuildContext context, WidgetRef ref, KmConnection connection) async {
  final options = await KmTwoStepApi(connection).proofWebauthnOptions();
  if (options == null) throw const KmAccountError(KmAccountIssue.proofNeeded);
  if (!context.mounted) throw const SecurityKeyCancelled();
  final asserter = ref.read(kemlockProofAsserterProvider);
  final assertion = await asserter(context, ref, options, connection);
  final prf = assertion.prfOutput;
  try {
    return kmPasskeyCredential(assertion);
  } finally {
    if (prf != null) wipe(prf);
  }
}

/// The fresh proof [typed] stands for, to hand to a call of the account's API, or null when nothing was given (the server then says
/// whether it wanted one). Passwords and passkey assertions are made when the call is about to send them (`KmFreshProof.later`), so
/// after any authenticator touch the call makes first, and their login state or challenge has not run out; the password itself goes
/// no further than this closure.
KmFreshProof? freshProofOf(BuildContext context, WidgetRef ref, KmConnection connection, TypedProof typed) {
  if (typed.passkey) {
    return KmFreshProof.later(() async => KmFreshProof.webauthn(await proveWebauthn(context, ref, connection)));
  }
  final password = typed.password;
  if (password != null && password.isNotEmpty) {
    return KmFreshProof.later(() async => KmFreshProof.password(await provePassword(ref, connection, password)));
  }
  final code = typed.code.trim();
  return code.isEmpty ? null : KmFreshProof.code(code);
}

/// Whether the account has a master password, which may then be the proof; read from the profile. True when it can't be read: the
/// server refuses a proof that doesn't fit, and says so.
Future<bool> accountHasPassword(WidgetRef ref, KmConnection connection) async {
  try {
    return (await kemlockAccountChanges(ref, connection).profile()).hasPassword;
  } catch (_) {
    return true;
  }
}

/// The fresh proof a change asks for: the master password while no second step is on ([passwordAllowed]), a passkey or security key
/// when the account holds one ([passkeyAllowed]), or a code (authenticator, mailed, or recovery).
class FreshProofFields extends StatelessWidget {
  const FreshProofFields({
    super.key,
    required this.code,
    required this.password,
    required this.mode,
    required this.onMode,
    required this.passwordAllowed,
    required this.passkeyAllowed,
    required this.enabled,
    required this.onSend,
    this.sent = false,
    this.canSend = true,
  });

  final TextEditingController code;
  final TextEditingController password;

  /// Which proof the person chose; honoured only when allowed.
  final ProofMode mode;
  final ValueChanged<ProofMode> onMode;
  final bool passwordAllowed;
  final bool passkeyAllowed;
  final bool enabled;
  final VoidCallback onSend;
  final bool sent;
  final bool canSend;

  @override
  Widget build(BuildContext context) {
    final active = resolveProofMode(mode, passwordAllowed: passwordAllowed, passkeyAllowed: passkeyAllowed);
    final switches = <Widget>[
      if (passwordAllowed && active != ProofMode.password)
        TextButton(
          key: const ValueKey('account-proof-use-password'),
          onPressed: enabled ? () => onMode(ProofMode.password) : null,
          child: Text(context.t('kemlock.acct.proof.usePassword')),
        ),
      if (passkeyAllowed && active != ProofMode.passkey)
        TextButton(
          key: const ValueKey('account-proof-use-passkey'),
          onPressed: enabled ? () => onMode(ProofMode.passkey) : null,
          child: Text(context.t('kemlock.acct.proof.usePasskey')),
        ),
      if (active != ProofMode.code)
        TextButton(
          key: const ValueKey('account-proof-use-code'),
          onPressed: enabled ? () => onMode(ProofMode.code) : null,
          child: Text(context.t('kemlock.acct.proof.useCode')),
        ),
    ];
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 8,
      children: [
        switch (active) {
          ProofMode.password => accountField(
            context,
            controller: password,
            label: context.t('kemlock.acct.proof.password'),
            helper: context.t('kemlock.acct.proof.passwordHint'),
            enabled: enabled,
            obscure: true,
            autofill: const [AutofillHints.password],
            fieldKey: const ValueKey('account-proof-password'),
          ),
          ProofMode.passkey => SheetText(context.t('kemlock.acct.proof.passkeyBody'), key: const ValueKey('account-proof-passkey')),
          ProofMode.code => ProofField(controller: code, enabled: enabled, onSend: onSend, sent: sent, canSend: canSend),
        },
        if (switches.isNotEmpty) Wrap(spacing: 8, children: switches),
      ],
    );
  }
}

/// Checks [typed]'s master password before anything is made on the device that it is for (a passkey or a security key that a wrong
/// password would leave orphaned there): a fresh OPAQUE login, finished here, which fails with `KmAccountError(wrongPassword)` when the
/// password is wrong and sends the server nothing it counts as an attempt. Its result is dropped; the proof itself is made later, with
/// a new login state. Does nothing for a code or no proof.
Future<void> checkPasswordFirst(WidgetRef ref, KmConnection connection, TypedProof typed) async {
  final password = typed.password;
  if (password == null || password.isEmpty) return;
  await provePassword(ref, connection, password);
}
