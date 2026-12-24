/// Emergency access of a Klavidor Server account (`km_emergency_access.dart`): the people the account trusts, and the accounts
/// that trust this one.
///
/// As the grantor the person invites a contact (to view, after a wait of 1 to 90 days), compares the contact's fingerprint
/// with them over another channel, and confirms, which seals the account's root key to the contact's key on this phone.
/// When the contact asks for access the wait runs, and the person may approve or reject at any time. As the contact the
/// person accepts an invitation, asks for access once it is confirmed, and, when it is approved, opens the sealed key with
/// their own account's key; the reading itself is done in the web vault. A grant made as "take over" reads only, as every
/// grant does.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../core/providers.dart';
import '../../../i18n/messages.dart';
import '../../../platform/network.dart';
import '../../../ui/ui.dart';
import '../../../vault/vault_controller.dart';
import '../kemlock/km_account_changes.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_emergency_access.dart';
import '../kemlock/km_two_step_api.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_credentials.dart' show looksLikeEmail;
import 'account_support.dart';

/// How many emergency access grants wait on the person, a contact to confirm or a request to answer; 0 when it can't
/// be read. The sync sheet says so, or a request would run out its wait unseen.
final emergencyWaitingProvider = FutureProvider.autoDispose<int>((ref) async {
  final host = ref.watch(kemlockHostProvider);
  final target = ref.watch(syncProvider.select((sync) => sync.settings?.kemlock));
  if (host == null || target == null || ref.watch(offlineProvider)) return 0;
  try {
    return await host.withAccount(
      target,
      (connection, account) async => (await KmEmergencyAccess(connection: connection, account: account).overview()).waiting,
    );
  } catch (_) {
    return 0;
  }
});

/// The requests for emergency access that wait on the person's answer. They are read after each sync, which the server's
/// nudge runs: the nudge says nothing of why, and an unanswered request is approved once its wait ends.
final emergencyRequestsProvider = NotifierProvider<EmergencyRequests, List<KmEmergencyView>>(EmergencyRequests.new);

class EmergencyRequests extends Notifier<List<KmEmergencyView>> {
  /// Which read is the newest: an older one that answers late is dropped.
  var _reads = 0;

  @override
  List<KmEmergencyView> build() {
    // Another vault, or another account, has other requests
    ref.watch(vaultControllerProvider.select((state) => state.session));
    ref.watch(syncProvider.select((sync) => sync.settings?.kemlock?.accountId));
    _reads++;
    return const [];
  }

  /// Reads the requests. What was read before stays when the server can't be reached or offline mode is on.
  Future<void> refresh() async {
    final host = ref.read(kemlockHostProvider);
    final target = ref.read(syncProvider).settings?.kemlock;
    if (host == null || target == null || ref.read(offlineProvider)) return;
    final read = ++_reads;
    try {
      final overview = await host.withAccount(
        target,
        (connection, account) => KmEmergencyAccess(connection: connection, account: account).overview(),
      );
      if (ref.mounted && read == _reads) take(overview);
    } catch (_) {
      // The next sync reads them again
    }
  }

  /// Takes the requests from [overview], as read by whoever read it last.
  void take(KmEmergencyOverview overview) {
    _reads++;
    state = [
      for (final view in overview.trusted)
        if (view.grant.state == 'recovery-initiated') view,
    ];
  }

  /// Refuses the request of the grant [id]; false when the server still holds it or can't say.
  Future<bool> refuse(String id) async {
    final host = ref.read(kemlockHostProvider);
    final target = ref.read(syncProvider).settings?.kemlock;
    if (host == null || target == null) return false;
    try {
      await host.withAccount(target, (connection, account) => KmEmergencyAccess(connection: connection, account: account).reject(id));
    } catch (_) {
      // The answer may have been lost after the server took it: the list says which
      await refresh();
      return ref.mounted && !state.any((view) => view.grant.id == id);
    }
    if (ref.mounted) {
      _reads++;
      state = [
        for (final view in state)
          if (view.grant.id != id) view,
      ];
    }
    return true;
  }
}

/// Says that a contact asked for access to the account, and refuses it when asked; nothing without a request.
class EmergencyRequestsNotice extends ConsumerStatefulWidget {
  const EmergencyRequestsNotice({super.key});

  @override
  ConsumerState<EmergencyRequestsNotice> createState() => _EmergencyRequestsNoticeState();
}

class _EmergencyRequestsNoticeState extends ConsumerState<EmergencyRequestsNotice> {
  String? _refusing;
  String? _failed;

  Future<void> _refuse(String id) async {
    setState(() {
      _refusing = id;
      _failed = null;
    });
    final refused = await ref.read(emergencyRequestsProvider.notifier).refuse(id);
    if (!mounted) return;
    setState(() {
      _refusing = null;
      if (!refused) _failed = id;
    });
  }

  @override
  Widget build(BuildContext context) {
    final requests = ref.watch(emergencyRequestsProvider);
    final offline = ref.watch(offlineProvider);
    final now = ref.watch(clockProvider)();
    return Column(
      mainAxisSize: MainAxisSize.min,
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final KmEmergencyView(:grant) in requests)
          Padding(
            padding: const EdgeInsets.only(top: 12),
            child: AppAlert(
              severity: AlertSeverity.warning,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(context.t('kemlock.acct.emergency.requestNotice', {'email': grant.granteeEmail})),
                  if (grant.daysLeft(now) case final left? when left > 0)
                    Text(context.t('kemlock.acct.emergency.state.waiting', {'days': left})),
                  if (_failed == grant.id) Text(context.t('kemlock.acct.emergency.refuseFailed')),
                  TextButton(
                    key: ValueKey('emergency-refuse-${grant.id}'),
                    onPressed: offline || _refusing != null ? null : () => unawaited(_refuse(grant.id)),
                    child: Text(context.t('kemlock.acct.emergency.reject')),
                  ),
                ],
              ),
            ),
          ),
      ],
    );
  }
}

/// Whether the server can send email, from the overview's `mailConfigured`; null from a server that doesn't say.
Future<bool?> _mailConfigured(KmConnection connection) async {
  try {
    final json = await connection.call<Map<String, Object?>?>(
      (token) => connection.api.call('GET', connection.server, '/emergency', token: token),
    );
    final mail = json?['mailConfigured'];
    return mail is bool ? mail : null;
  } on KmError {
    return null;
  }
}

/// The waits the person picks from, in days; the server takes any from 1 to 90.
const kmEmergencyWaits = [1, 3, 7, 14, 30, 60, 90];

/// The sealed key's fingerprint as lines of five groups, as the people read it to each other.
List<String> fingerprintLines(String fingerprint) {
  // Core writes the digits already in groups: the spaces go before they are counted off again
  final digits = fingerprint.replaceAll(RegExp(r'\s'), '');
  final groups = [for (var i = 0; i < digits.length; i += 5) digits.substring(i, i + 5 > digits.length ? digits.length : i + 5)];
  return [for (var i = 0; i < groups.length; i += 4) groups.skip(i).take(4).join(' ')];
}

class KemlockEmergencySheet extends ConsumerStatefulWidget {
  const KemlockEmergencySheet({super.key});

  @override
  ConsumerState<KemlockEmergencySheet> createState() => _KemlockEmergencySheetState();
}

class _KemlockEmergencySheetState extends ConsumerState<KemlockEmergencySheet> with AccountRun<KemlockEmergencySheet> {
  KmEmergencyOverview? _overview;

  /// False when the server said it can't send email.
  bool? _mail;
  final _email = TextEditingController();
  var _wait = 7;

  /// The contact being checked before confirming, and whether the person compared the digits.
  KmContactCheck? _check;
  String? _checking;
  var _compared = false;

  /// What opening a released key said, by grant.
  final _opened = <String, KmEmergencyKey>{};

  /// The request being approved before its wait ends, and what may prove the person who does it.
  String? _approving;
  var _passwordProves = false;
  var _keyProves = false;
  var _mailOffered = true;
  var _sent = false;
  var _proofMode = ProofMode.password;
  final _code = TextEditingController();
  final _password = TextEditingController();

  @override
  void initState() {
    super.initState();
    for (final controller in [_email, _code, _password]) {
      controller.addListener(() => setState(() {}));
    }
    unawaited(_load());
  }

  @override
  void dispose() {
    _email.dispose();
    _code.dispose();
    _password.dispose();
    super.dispose();
  }

  Future<void> _load({String? done}) async {
    final read = await run(
      (connection, account) async =>
          (overview: await KmEmergencyAccess(connection: connection, account: account).overview(), mail: await _mailConfigured(connection)),
      done: done,
    );
    if (read == null || !mounted) return;
    setState(() {
      _overview = read.overview;
      _mail = read.mail;
    });
    // The vault page's notice says the same, without waiting for the next sync
    ref.read(emergencyRequestsProvider.notifier).take(read.overview);
  }

  /// Runs a step on one grant, then reads the overview again.
  Future<void> _step(Future<void> Function(KmEmergencyAccess access) action, String done) async {
    final ok = await run((connection, account) async {
      await action(KmEmergencyAccess(connection: connection, account: account));
      return true;
    });
    if (ok == true && mounted) {
      setState(() {
        _check = null;
        _checking = null;
        _compared = false;
      });
      await _load(done: done);
    }
  }

  Future<void> _invite() => _step((access) async {
    await access.invite(_email.text, 'view', _wait);
    _email.clear();
  }, context.t('kemlock.acct.emergency.invited'));

  Future<void> _beginCheck(KmEmergencyGrant grant) async {
    final check = await run((connection, account) => KmEmergencyAccess(connection: connection, account: account).contact(grant.id));
    if (check != null && mounted) {
      setState(() {
        _check = check;
        _checking = grant.id;
        _compared = false;
      });
    }
  }

  /// Opens the confirmation of an early approval, with the ways this account can prove who confirms it.
  Future<void> _beginApprove(KmEmergencyGrant grant) async {
    final found = await run((connection, account) async {
      final api = KmTwoStepApi(connection);
      final steps = await api.list();
      final passkeys = await api.passkeys();
      return (steps: steps, passkeys: passkeys.isNotEmpty, password: await accountHasPassword(ref, connection));
    });
    if (found == null || !mounted) return;
    setState(() {
      _approving = grant.id;
      _sent = false;
      // As a passkey change: the password alone is refused beside a second step
      _passwordProves = found.password && !found.steps.anyOn;
      _keyProves = found.passkeys || found.steps.enabled('webauthn');
      _mailOffered = found.steps.emailOffered;
      _proofMode = defaultProofMode(passwordAllowed: _passwordProves, twoStepOn: found.steps.anyOn, passkeyAllowed: _keyProves);
      _code.clear();
      _password.clear();
    });
  }

  TypedProof get _typed => switch (resolveProofMode(_proofMode, passwordAllowed: _passwordProves, passkeyAllowed: _keyProves)) {
    ProofMode.password => TypedProof(password: _password.text),
    ProofMode.passkey => const TypedProof(passkey: true),
    ProofMode.code => TypedProof(code: _code.text),
  };

  /// Lets the request through now. It hands the account's key to the contact, so the server takes a fresh proof with it.
  Future<void> _approve(KmEmergencyGrant grant) async {
    final typed = _typed;
    if (typed.isEmpty) return;
    final done = context.t('kemlock.acct.emergency.approved');
    final ok = await run((connection, account) async {
      final proof = await freshProofOf(context, ref, connection, typed)?.resolve();
      if (proof == null) throw const KmAccountError(KmAccountIssue.proofNeeded);
      await connection.call(
        (token) => connection.api.call(
          'POST',
          connection.server,
          '/emergency/grants/${kmPathSegment(grant.id, label: 'grantId')}/approve',
          token: token,
          body: {'proof': proof},
        ),
        // A proof of the password is a one-time login state, which a 401 means wrong rather than a token to renew
        replay: false,
      );
      return true;
    });
    if (!mounted) return;
    _password.clear();
    _code.clear();
    if (ok == true) {
      setState(() => _approving = null);
      await _load(done: done);
    }
  }

  Future<void> _mailProof() async {
    final sent = await run((connection, account) => KmTwoStepApi(connection).mailProof().then((_) => true));
    if (sent == true && mounted) setState(() => _sent = true);
  }

  Widget _approveBox(KmEmergencyGrant grant) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      AppAlert(severity: AlertSeverity.warning, child: Text(context.t('kemlock.acct.emergency.approveNow', {'email': grant.granteeEmail}))),
      FreshProofFields(
        code: _code,
        password: _password,
        mode: _proofMode,
        onMode: (mode) => setState(() => _proofMode = mode),
        passwordAllowed: _passwordProves,
        passkeyAllowed: _keyProves,
        enabled: !busy,
        onSend: _mailProof,
        sent: _sent,
        canSend: _mailOffered,
      ),
      Wrap(
        spacing: 8,
        children: [
          FilledButton(
            key: const ValueKey('emergency-approve-confirm'),
            onPressed: busy || _typed.isEmpty ? null : () => unawaited(_approve(grant)),
            child: Text(context.t('kemlock.acct.emergency.approve')),
          ),
          TextButton(
            key: const ValueKey('emergency-approve-cancel'),
            onPressed: busy ? null : () => setState(() => _approving = null),
            child: Text(context.t('changePw.cancel')),
          ),
        ],
      ),
    ],
  );

  Future<void> _openKey(KmEmergencyGrant grant) async {
    final key = await run((connection, account) => KmEmergencyAccess(connection: connection, account: account).key(grant.id));
    if (key != null && mounted) setState(() => _opened[grant.id] = key);
  }

  String _kindText(String kind) =>
      context.t(kind == 'takeover' ? 'kemlock.acct.emergency.kind.takeover' : 'kemlock.acct.emergency.kind.view');

  String _stateText(KmEmergencyGrant grant) {
    final now = ref.read(clockProvider)();
    final left = grant.daysLeft(now);
    return switch (grant.state) {
      'recovery-initiated' when grant.awaitsWarning(now) => context.t('kemlock.acct.emergency.state.awaitingWarning'),
      'recovery-initiated' when left != null => context.t('kemlock.acct.emergency.state.waiting', {'days': left}),
      'recovery-initiated' => context.t('kemlock.acct.emergency.state.recoveryInitiated'),
      final state => context.t('kemlock.acct.emergency.state.$state'),
    };
  }

  Widget _row(KmEmergencyView view, {required bool mine}) {
    final p = context.palette;
    final grant = view.grant;
    final who = mine ? grant.granteeEmail : (view.grantorEmail ?? grant.grantorId);
    final opened = _opened[grant.id];
    final actions = <Widget>[
      if (mine) ...[
        // Not while its check is open: that has the button that confirms
        if (grant.state == 'accepted' && _checking != grant.id)
          FilledButton(
            key: ValueKey('emergency-review-${grant.id}'),
            onPressed: busy ? null : () => _beginCheck(grant),
            child: Text(context.t('kemlock.acct.emergency.review')),
          ),
        if (grant.state == 'recovery-initiated') ...[
          if (_approving != grant.id)
            FilledButton(
              key: ValueKey('emergency-approve-${grant.id}'),
              onPressed: busy ? null : () => unawaited(_beginApprove(grant)),
              child: Text(context.t('kemlock.acct.emergency.approve')),
            ),
          OutlinedButton(
            key: ValueKey('emergency-reject-${grant.id}'),
            onPressed: busy ? null : () => _step((access) => access.reject(grant.id), context.t('kemlock.acct.emergency.rejected')),
            child: Text(context.t('kemlock.acct.emergency.reject')),
          ),
        ],
        TextButton(
          key: ValueKey('emergency-remove-${grant.id}'),
          style: TextButton.styleFrom(foregroundColor: p.error),
          onPressed: busy ? null : () => _step((access) => access.revoke(grant.id), context.t('kemlock.acct.emergency.removed')),
          child: Text(context.t('kemlock.acct.emergency.remove')),
        ),
      ] else ...[
        if (grant.state == 'invited')
          FilledButton(
            key: ValueKey('emergency-accept-${grant.id}'),
            onPressed: busy ? null : () => _step((access) => access.accept(grant.id), context.t('kemlock.acct.emergency.accepted')),
            child: Text(context.t('kemlock.acct.emergency.accept')),
          ),
        if (grant.state == 'confirmed' || grant.state == 'rejected')
          FilledButton(
            key: ValueKey('emergency-initiate-${grant.id}'),
            onPressed: busy ? null : () => _step((access) => access.initiate(grant.id), context.t('kemlock.acct.emergency.requested')),
            child: Text(context.t('kemlock.acct.emergency.request')),
          ),
        if (grant.state == 'approved')
          FilledButton(
            key: ValueKey('emergency-key-${grant.id}'),
            onPressed: busy ? null : () => _openKey(grant),
            child: Text(context.t('kemlock.acct.emergency.openKey')),
          ),
        TextButton(
          key: ValueKey('emergency-leave-${grant.id}'),
          style: TextButton.styleFrom(foregroundColor: p.error),
          onPressed: busy ? null : () => _step((access) => access.revoke(grant.id), context.t('kemlock.acct.emergency.left')),
          child: Text(context.t(grant.state == 'invited' ? 'kemlock.acct.emergency.decline' : 'kemlock.acct.emergency.leave')),
        ),
      ],
    ];
    return Column(
      key: ValueKey('emergency-${grant.id}'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 6,
      children: [
        Text(
          who,
          style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
        ),
        SheetText(
          context.t('kemlock.acct.emergency.detail', {'kind': _kindText(grant.kind), 'days': grant.waitDays, 'state': _stateText(grant)}),
        ),
        if (opened != null)
          AppAlert(
            severity: opened.opens ? AlertSeverity.success : AlertSeverity.warning,
            child: Text(context.t(opened.opens ? 'kemlock.acct.emergency.keyOpens' : 'kemlock.acct.emergency.keyDoesNotOpen')),
          ),
        if (_checking == grant.id && _check != null) _checkBox(grant, _check!),
        if (_approving == grant.id && grant.state == 'recovery-initiated') _approveBox(grant),
        if (actions.isNotEmpty) Wrap(spacing: 8, runSpacing: 4, children: actions),
      ],
    );
  }

  /// The fingerprint to compare, and the confirmation that seals the key.
  Widget _checkBox(KmEmergencyGrant grant, KmContactCheck check) => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    spacing: 8,
    children: [
      AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.emergency.compare', {'email': check.email}))),
      Container(
        key: const ValueKey('emergency-fingerprint'),
        padding: const EdgeInsets.all(12),
        decoration: BoxDecoration(
          color: context.palette.paper,
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: context.palette.divider),
        ),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            for (final line in fingerprintLines(check.fingerprint))
              Text(line, style: AppType.mono(fontSize: 15, color: context.palette.text)),
          ],
        ),
      ),
      CheckboxListTile(
        key: const ValueKey('emergency-compared'),
        contentPadding: EdgeInsets.zero,
        controlAffinity: ListTileControlAffinity.leading,
        value: _compared,
        onChanged: busy ? null : (value) => setState(() => _compared = value ?? false),
        title: Text(context.t('kemlock.acct.emergency.comparedBox')),
      ),
      Row(
        spacing: 8,
        children: [
          FilledButton(
            key: const ValueKey('emergency-confirm'),
            onPressed: busy || !_compared
                ? null
                : () => _step((access) => access.confirm(grant.id, check.fingerprint), context.t('kemlock.acct.emergency.confirmed')),
            child: Text(context.t('kemlock.acct.emergency.confirm')),
          ),
          TextButton(
            onPressed: busy
                ? null
                : () => setState(() {
                    _check = null;
                    _checking = null;
                  }),
            child: Text(context.t('changePw.cancel')),
          ),
        ],
      ),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final overview = _overview;
    return PopScope(
      canPop: !busy,
      child: SyncSheetFrame(
        icon: const Icon(Icons.health_and_safety_outlined),
        title: context.t('kemlock.acct.emergency.title'),
        actions: [accountClose(context, busy: busy)],
        children: [
          SheetText(context.t('kemlock.acct.emergency.body')),
          ?alert,
          if (busy && overview == null) const LinearProgressIndicator(),
          if (overview != null) ...[
            Text(
              context.t('kemlock.acct.emergency.trusted'),
              style: AppType.body1.copyWith(color: context.palette.text, fontWeight: FontWeight.w700),
            ),
            if (overview.trusted.isEmpty) SheetText(context.t('kemlock.acct.emergency.noneTrusted')),
            for (final view in overview.trusted) _row(view, mine: true),
            if (_mail == false)
              AppAlert(
                key: const ValueKey('emergency-no-mail'),
                severity: AlertSeverity.info,
                child: Text(context.t('kemlock.acct.emergency.noMail')),
              ),
            accountField(
              context,
              controller: _email,
              label: context.t('kemlock.acct.emergency.contactEmail'),
              enabled: !busy,
              keyboard: TextInputType.emailAddress,
              autofill: const [AutofillHints.email],
              fieldKey: const ValueKey('emergency-email'),
            ),
            SheetText(context.t('kemlock.acct.emergency.kind.viewHint')),
            DropdownButtonFormField<int>(
              key: const ValueKey('emergency-wait'),
              initialValue: _wait,
              decoration: InputDecoration(
                labelText: context.t('kemlock.acct.emergency.wait'),
                helperText: context.t('kemlock.acct.emergency.waitHint'),
              ),
              items: [
                for (final days in kmEmergencyWaits)
                  DropdownMenuItem(value: days, child: Text(context.t('kemlock.acct.emergency.waitDays', {'days': days}))),
              ],
              onChanged: busy ? null : (days) => setState(() => _wait = days ?? _wait),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: FilledButton(
                key: const ValueKey('emergency-invite'),
                onPressed: busy || !looksLikeEmail(_email.text) ? null : _invite,
                child: Text(context.t('kemlock.acct.emergency.invite')),
              ),
            ),
            const Divider(),
            Text(
              context.t('kemlock.acct.emergency.grantors'),
              style: AppType.body1.copyWith(color: context.palette.text, fontWeight: FontWeight.w700),
            ),
            if (overview.grantors.isEmpty) SheetText(context.t('kemlock.acct.emergency.noneGrantors')),
            for (final view in overview.grantors) _row(view, mine: false),
          ],
          if (busy && overview != null) const LinearProgressIndicator(),
        ],
      ),
    );
  }
}
