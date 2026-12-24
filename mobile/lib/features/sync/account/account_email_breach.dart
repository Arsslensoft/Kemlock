/// Breach monitoring of the Klavidor Server account's own email address (`km_email_breach.dart`): the server asks Have I Been
/// Pwned with its own key, so the address goes to the person's server and no third party sees it from this phone.
///
/// Nothing is asked until the person taps "Check my email": the lookup is theirs to start. When the operator asks for it, the
/// address is proven first with a code mailed to it. [EmailBreachPanel] is the check and its result; [KemlockEmailBreachSheet]
/// holds it in the account area, and [EmailBreachSection] puts it in the Security hub's breach area.
library;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../i18n/messages.dart';
import '../../../ui/ui.dart';
import '../kemlock/km_api.dart';
import '../kemlock/km_email_breach.dart';
import '../sync_sheet_frame.dart';
import '../sync_store.dart';
import 'account_support.dart';

/// What a check found out.
enum _Stage { idle, off, proof, done }

/// The check of [email]: the button, the proof when the server asks for one, and the breaches found.
class EmailBreachPanel extends ConsumerStatefulWidget {
  const EmailBreachPanel({super.key, required this.email});

  final String email;

  @override
  ConsumerState<EmailBreachPanel> createState() => _EmailBreachPanelState();
}

class _EmailBreachPanelState extends ConsumerState<EmailBreachPanel> with AccountRun<EmailBreachPanel> {
  var _stage = _Stage.idle;
  List<KmEmailBreach> _found = const [];
  final _code = TextEditingController();
  var _sent = false;

  @override
  void initState() {
    super.initState();
    _code.addListener(() => setState(() {}));
  }

  @override
  void dispose() {
    _code.dispose();
    super.dispose();
  }

  Future<void> _check() async {
    final outcome = await run<(_Stage, List<KmEmailBreach>)>((connection, account) async {
      final api = KmEmailBreachApi(connection);
      final config = await api.config();
      if (!config.enabled) return (_Stage.off, const <KmEmailBreach>[]);
      if (!config.ownReady) {
        await api.startProof();
        return (_Stage.proof, const <KmEmailBreach>[]);
      }
      try {
        return (_Stage.done, await api.breaches(widget.email));
      } on KmError catch (e) {
        if (e.slug != kmEmailProofRequired) rethrow;
        await api.startProof();
        return (_Stage.proof, const <KmEmailBreach>[]);
      }
    });
    if (outcome != null && mounted) {
      setState(() {
        _stage = outcome.$1;
        _found = outcome.$2;
        _sent = outcome.$1 == _Stage.proof;
      });
    }
  }

  Future<void> _prove() async {
    final found = await run<List<KmEmailBreach>>((connection, account) async {
      final api = KmEmailBreachApi(connection);
      await api.finishProof(_code.text);
      return api.breaches(widget.email);
    });
    if (found != null && mounted) {
      setState(() {
        _stage = _Stage.done;
        _found = found;
        _code.clear();
      });
    }
  }

  Future<void> _resend() async {
    final ok = await run(
      (connection, account) => KmEmailBreachApi(connection).startProof().then((_) => true),
      done: context.t('kemlock.acct.breach.sent'),
    );
    if (ok == true && mounted) setState(() => _sent = true);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        SheetText(context.t('kemlock.acct.breach.body', {'email': widget.email})),
        ?alert,
        if (_stage == _Stage.off) AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.breach.off'))),
        if (_stage == _Stage.proof) ...[
          AppAlert(severity: AlertSeverity.info, child: Text(context.t('kemlock.acct.breach.proof', {'email': widget.email}))),
          accountField(
            context,
            controller: _code,
            label: context.t('kemlock.acct.breach.code'),
            enabled: !busy,
            keyboard: TextInputType.number,
            autofill: const [AutofillHints.oneTimeCode],
            fieldKey: const ValueKey('breach-code'),
          ),
          // A wrap, not a row: the two buttons go under each other where a narrow phone or a longer word
          // (the French) leaves no room for both
          Wrap(
            spacing: 8,
            runSpacing: 4,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              FilledButton(
                key: const ValueKey('breach-prove'),
                onPressed: busy || _code.text.trim().isEmpty ? null : _prove,
                child: Text(context.t('kemlock.acct.breach.prove')),
              ),
              TextButton(
                key: const ValueKey('breach-resend'),
                onPressed: busy ? null : _resend,
                child: Text(context.t(_sent ? 'kemlock.acct.proof.sendAgain' : 'kemlock.acct.proof.send')),
              ),
            ],
          ),
        ] else if (_stage != _Stage.off)
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: FilledButton.icon(
              key: const ValueKey('breach-check'),
              onPressed: busy ? null : _check,
              icon: const Icon(Icons.mark_email_unread_outlined, size: 18),
              label: Text(context.t(_stage == _Stage.done ? 'kemlock.acct.breach.again' : 'kemlock.acct.breach.check')),
            ),
          ),
        if (busy) const LinearProgressIndicator(),
        if (_stage == _Stage.done && _found.isEmpty)
          AppAlert(key: const ValueKey('breach-none'), severity: AlertSeverity.success, child: Text(context.t('kemlock.acct.breach.none'))),
        if (_stage == _Stage.done && _found.isNotEmpty) ...[
          AppAlert(
            key: const ValueKey('breach-some'),
            severity: AlertSeverity.warning,
            child: Text(context.t('kemlock.acct.breach.some', {'count': _found.length})),
          ),
          for (final breach in _found)
            Column(
              key: ValueKey('breach-${breach.name}'),
              crossAxisAlignment: CrossAxisAlignment.start,
              spacing: 2,
              children: [
                Text(
                  breach.title.isEmpty ? breach.name : breach.title,
                  style: AppType.body1.copyWith(color: p.text, fontWeight: FontWeight.w600),
                ),
                SheetText(
                  [
                    if (breach.domain.isNotEmpty) breach.domain,
                    breach.breachDate,
                    if (!breach.verified) context.t('kemlock.acct.breach.unverified'),
                  ].join(' · '),
                ),
                if (breach.dataClasses.isNotEmpty) SheetText(breach.dataClasses.join(', ')),
              ],
            ),
        ],
      ],
    );
  }
}

/// The account area's sheet for the check.
class KemlockEmailBreachSheet extends StatelessWidget {
  const KemlockEmailBreachSheet({super.key, required this.email});

  final String email;

  @override
  Widget build(BuildContext context) => SyncSheetFrame(
    icon: const Icon(Icons.mark_email_unread_outlined),
    title: context.t('kemlock.acct.breach.title'),
    actions: [FilledButton(onPressed: () => Navigator.of(context).pop(), child: Text(context.t('export.close')))],
    children: [EmailBreachPanel(email: email)],
  );
}

/// The Security hub's part for the account's email: a heading and the check. Nothing without a Klavidor Server sign-in.
class EmailBreachSection extends ConsumerWidget {
  const EmailBreachSection({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final target = ref.watch(syncProvider.select((sync) => sync.settings?.kemlock));
    if (target == null) return const SizedBox.shrink();
    final p = context.palette;
    return Column(
      key: const ValueKey('email-breach'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Padding(
          padding: const EdgeInsets.fromLTRB(6, 26, 6, 10),
          child: Row(
            spacing: 10,
            children: [
              ExcludeSemantics(child: Icon(Icons.mark_email_unread_outlined, size: 20, color: p.textSecondary)),
              Expanded(
                child: Semantics(
                  header: true,
                  child: Text(context.t('kemlock.acct.breach.section'), style: AppType.h6.copyWith(color: p.text)),
                ),
              ),
            ],
          ),
        ),
        EmailBreachPanel(email: target.email),
      ],
    );
  }
}
