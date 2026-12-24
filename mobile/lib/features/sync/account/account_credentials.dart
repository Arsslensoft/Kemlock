/// Changing the master password and the sign-in address of the Klavidor Server account (`km_account_changes.dart`). Both
/// ask the current password again (the server checks it with a fresh OPAQUE login, so a stolen session changes nothing),
/// and a fresh code of the second step when the account has one on. The root key stays: it is wrapped again under the new
/// password, so no item is touched. An address change takes effect only when the link mailed to the new address is opened.
/// The password sheet also sets the first password of an account a server took over without one.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_fresh_proof.dart';
import '../kemlock/km_models.dart' show KemlockTarget;
import '../kemlock/km_register.dart' show kmMasterPasswordMin;
import '../kemlock/km_two_step_api.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_support.dart';

/// Whether [text] looks like an address the server may take: something before and after one `@`, and a dot after it.
bool looksLikeEmail(String text) => RegExp(r'^[^@\s]+@[^@\s]+\.[^@\s]+$').hasMatch(text.trim());

/// What is wrong with the new password, as the end of a `kemlock.acct.password.problem.*` message id, or null.
String? passwordProblem(String current, String next, String again) {
  if (next.length < kmMasterPasswordMin) return 'short';
  if (next != again) return 'mismatch';
  if (next == current) return 'same';
  return null;
}

/// The token in what the person pasted: a link of the confirmation mail (its `token` query value) or the token alone.
String emailTokenOf(String pasted) {
  final text = pasted.trim();
  final uri = Uri.tryParse(text);
  final token = uri?.queryParameters['token'];
  return token != null && token.isNotEmpty ? token : text;
}

class KemlockPasswordSheet extends ConsumerStatefulWidget {
  const KemlockPasswordSheet({super.key, required this.profile});

  final KmProfile profile;

  @override
  ConsumerState<KemlockPasswordSheet> createState() => _KemlockPasswordSheetState();
}

class _KemlockPasswordSheetState extends ConsumerState<KemlockPasswordSheet> with AccountRun<KemlockPasswordSheet> {
  final _current = TextEditingController();
  final _next = TextEditingController();
  final _again = TextEditingController();
  final _proof = TextEditingController();
  var _signOutOthers = true;
  var _sent = false;
  var _done = false;
  var _needsPasskey = false;

  @override
  void initState() {
    super.initState();
    for (final controller in [_current, _next, _again, _proof]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final controller in [_current, _next, _again, _proof]) {
      controller.dispose();
    }
    super.dispose();
  }

  KmProfile get _profile => widget.profile;

  /// The account has no password at this server yet: there is none to ask for or to change.
  bool get _first => _profile.canSetFirstPassword;

  String? get _problem => _next.text.isEmpty ? null : passwordProblem(_current.text, _next.text, _again.text);

  bool get _ready =>
      !busy &&
      _next.text.isNotEmpty &&
      _problem == null &&
      (_first || (_current.text.isNotEmpty && (!_profile.twoStep || _proof.text.trim().isNotEmpty)));

  Future<void> _mailCode() async {
    final sent = await run((connection, account) => kemlockAccountChanges(ref, connection).mailProofCode().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Future<void> _change() async {
    final keys = kemlockSecretKeysOf(ref);
    final target = kemlockTargetOf(ref);
    if (keys == null || target == null) return;
    final held = await keys.held(Uri.parse(target.home.url), _profile.userId);
    // Closed while the keys were read: there is no sheet left to say anything on
    if (!mounted) return held.wipeKeys();
    final bool? changed;
    setState(() => _needsPasskey = false);
    try {
      changed = await run((connection, account) async {
        if (_first) {
          // A passkey or security key of the account proves it, else this phone's copy of the account's signing key
          final keyed = await KmTwoStepApi(connection).proofWebauthnOptions() != null;
          if (!keyed && _profile.twoStep) {
            if (mounted) setState(() => _needsPasskey = true);
            return false;
          }
          if (!mounted) return false;
          await kemlockAccountChanges(ref, connection).setFirstPassword(
            profile: _profile,
            account: account,
            password: _next.text,
            passkey: keyed ? KmFreshProof.later(() async => KmFreshProof.webauthn(await proveWebauthn(context, ref, connection))) : null,
            secretKey: held,
          );
          return true;
        }
        await kemlockAccountChanges(ref, connection).changePassword(
          profile: _profile,
          account: account,
          current: _current.text,
          next: _next.text,
          signOutOthers: _signOutOthers,
          proof: _proof.text,
          secretKey: held,
        );
        return true;
      });
    } finally {
      // The keys were loaded for this change only
      held.wipeKeys();
    }
    if (changed == true && mounted) {
      setState(() {
        _done = true;
        notice = context.t(_first ? 'kemlock.acct.password.first.done' : 'kemlock.acct.password.done');
        for (final controller in [_current, _next, _again, _proof]) {
          controller.clear();
        }
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final problem = _problem;
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.password_rounded),
        title: context.t(_first ? 'kemlock.acct.password.first.title' : 'kemlock.acct.password.title'),
        actions: [
          accountClose(context, busy: busy),
          if (!_done)
            FilledButton(
              key: const ValueKey('account-password-change'),
              onPressed: _ready ? _change : null,
              child: Text(context.t(_first ? 'kemlock.acct.password.first.set' : 'kemlock.acct.password.change')),
            ),
        ],
        children: [
          SheetText(context.t(_first ? 'kemlock.acct.password.first.body' : 'kemlock.acct.password.body')),
          ?alert,
          if (!_done) ...[
            if (_needsPasskey)
              AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.password.first.needsPasskey'))),
            if (!_first)
              accountField(
                context,
                controller: _current,
                label: context.t('kemlock.acct.password.current'),
                enabled: !busy,
                obscure: true,
                autofill: const [AutofillHints.password],
                fieldKey: const ValueKey('account-password-current'),
              ),
            accountField(
              context,
              controller: _next,
              label: context.t('kemlock.acct.password.next'),
              enabled: !busy,
              obscure: true,
              autofill: const [AutofillHints.newPassword],
              helper: context.t('kemlock.acct.password.nextHelper', {'min': kmMasterPasswordMin}),
              fieldKey: const ValueKey('account-password-next'),
            ),
            accountField(
              context,
              controller: _again,
              label: context.t('kemlock.acct.password.again'),
              enabled: !busy,
              obscure: true,
              autofill: const [AutofillHints.newPassword],
              fieldKey: const ValueKey('account-password-again'),
            ),
            if (problem != null)
              AppAlert(
                severity: AlertSeverity.warning,
                child: Text(context.t('kemlock.acct.password.problem.$problem', {'min': kmMasterPasswordMin})),
              ),
            if (!_first)
              SwitchListTile.adaptive(
                contentPadding: EdgeInsets.zero,
                value: _signOutOthers,
                onChanged: busy ? null : (on) => setState(() => _signOutOthers = on),
                title: Text(context.t('kemlock.acct.password.signOutOthers')),
                subtitle: Text(context.t('kemlock.acct.password.signOutOthersHint')),
              ),
            if (!_first && _profile.twoStep)
              ProofField(controller: _proof, enabled: !busy, onSend: _mailCode, sent: _sent, canSend: _profile.mail),
            if (_profile.hasSecretKey) SheetText(context.t('kemlock.acct.password.secretKey')),
            if (busy) const LinearProgressIndicator(),
          ],
        ],
      ),
    );
  }
}

class KemlockEmailSheet extends ConsumerStatefulWidget {
  const KemlockEmailSheet({super.key, required this.profile});

  final KmProfile profile;

  @override
  ConsumerState<KemlockEmailSheet> createState() => _KemlockEmailSheetState();
}

class _KemlockEmailSheetState extends ConsumerState<KemlockEmailSheet> with AccountRun<KemlockEmailSheet> {
  final _email = TextEditingController();
  final _current = TextEditingController();
  final _proof = TextEditingController();
  final _token = TextEditingController();
  var _sent = false;
  String? _pending;
  var _confirmed = false;

  @override
  void initState() {
    super.initState();
    _pending = widget.profile.pendingEmail;
    for (final controller in [_email, _current, _proof, _token]) {
      controller.addListener(() => setState(() {}));
    }
  }

  @override
  void dispose() {
    for (final controller in [_email, _current, _proof, _token]) {
      controller.dispose();
    }
    super.dispose();
  }

  KmProfile get _profile => widget.profile;

  bool get _ready =>
      !busy &&
      looksLikeEmail(_email.text) &&
      _email.text.trim().toLowerCase() != _profile.email.toLowerCase() &&
      _current.text.isNotEmpty &&
      (!_profile.twoStep || _proof.text.trim().isNotEmpty);

  Future<void> _mailCode() async {
    final sent = await run((connection, account) => kemlockAccountChanges(ref, connection).mailProofCode().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Future<void> _request() async {
    final keys = kemlockSecretKeysOf(ref);
    final target = kemlockTargetOf(ref);
    if (keys == null || target == null) return;
    final held = await keys.held(Uri.parse(target.home.url), _profile.userId);
    // Closed while the keys were read: there is no sheet left to say anything on
    if (!mounted) return held.wipeKeys();
    final KmEmailChange? change;
    try {
      change = await run((connection, account) {
        return kemlockAccountChanges(ref, connection).requestEmailChange(
          profile: _profile,
          account: account,
          newEmail: _email.text,
          current: _current.text,
          proof: _proof.text,
          secretKey: held,
        );
      });
    } finally {
      held.wipeKeys();
    }
    final done = change;
    if (done != null && mounted) {
      setState(() {
        _pending = done.pendingEmail;
        notice = context.t('kemlock.acct.email.sent', {'email': done.pendingEmail});
        _current.clear();
        _proof.clear();
        _email.clear();
      });
    }
  }

  Future<void> _cancel() async {
    final done = await run((connection, account) => kemlockAccountChanges(ref, connection).cancelEmailChange().then((_) => true));
    if (done == true && mounted) setState(() => _pending = null);
  }

  Future<void> _confirm() async {
    final target = kemlockTargetOf(ref);
    if (target == null) return;
    final token = emailTokenOf(_token.text);
    final email = await run((connection, account) => KmAccountChanges.confirmEmail(connection.api, connection.server, token));
    if (email != null && mounted) {
      // The server ended every session with the change: this phone signs in again, with the new address
      await _moveTo(target, email);
      if (!mounted) return;
      setState(() {
        _confirmed = true;
        _pending = null;
        _token.clear();
        notice = context.t('kemlock.acct.email.confirmedSignIn', {'email': email});
      });
    }
  }

  /// Makes the phone's own record follow the address: the downgrade pins (kept by server and address) are copied to the new
  /// address, so a server can't answer the new sign-in with less than this phone saw for the account, and the stored target names
  /// it, so signing in again offers it.
  Future<void> _moveTo(KemlockTarget target, String email) async {
    final server = Uri.parse(target.home.url);
    final keys = kemlockSecretKeysOf(ref);
    if (keys != null) {
      await keys.pinSecretKeyVersion(server, email, await keys.minSecretKeyVersion(server, target.email));
      await keys.pinAuthProtocolVersion(server, email, await keys.minAuthProtocolVersion(server, target.email));
    }
    final session = ref.read(vaultControllerProvider).session;
    if (session == null) return;
    final store = ref.read(syncProvider.notifier);
    final settings = store.snapshot.settings ?? noSync;
    final current = settings.kemlock;
    if (current == null) return;
    await store.saveSettings(settings.copyWith(kemlock: current.copyWith(email: email.trim().toLowerCase())), session);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.alternate_email_rounded),
        title: context.t('kemlock.acct.email.title'),
        actions: [
          accountClose(context, busy: busy),
          if (!_confirmed)
            FilledButton(
              key: const ValueKey('account-email-change'),
              onPressed: _ready ? _request : null,
              child: Text(context.t('kemlock.acct.email.change')),
            ),
        ],
        children: [
          SheetText(context.t('kemlock.acct.email.body', {'email': _profile.email})),
          ?alert,
          if (!_profile.mail) AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.email.mailOff'))),
          if (_pending != null) ...[
            AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.email.pending', {'email': _pending!}))),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('account-email-cancel'),
                style: TextButton.styleFrom(foregroundColor: p.error),
                onPressed: busy ? null : _cancel,
                child: Text(context.t('kemlock.acct.email.cancel')),
              ),
            ),
            accountField(
              context,
              controller: _token,
              label: context.t('kemlock.acct.email.token'),
              enabled: !busy,
              helper: context.t('kemlock.acct.email.tokenHelper'),
              fieldKey: const ValueKey('account-email-token'),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: OutlinedButton(
                key: const ValueKey('account-email-confirm'),
                onPressed: busy || _token.text.trim().isEmpty ? null : _confirm,
                child: Text(context.t('kemlock.acct.email.confirm')),
              ),
            ),
          ],
          if (!_confirmed && _profile.mail) ...[
            accountField(
              context,
              controller: _email,
              label: context.t('kemlock.acct.email.new'),
              enabled: !busy,
              keyboard: TextInputType.emailAddress,
              fieldKey: const ValueKey('account-email-new'),
            ),
            accountField(
              context,
              controller: _current,
              label: context.t('kemlock.acct.password.current'),
              enabled: !busy,
              obscure: true,
              autofill: const [AutofillHints.password],
              fieldKey: const ValueKey('account-email-password'),
            ),
            if (_profile.twoStep) ProofField(controller: _proof, enabled: !busy, onSend: _mailCode, sent: _sent),
          ],
          if (busy) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
