import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../core/providers.dart';
import '../../core/toasts.dart';
import '../../i18n/messages.dart';
import '../../models/generated_password.dart';
import '../../platform/network.dart';
import '../../platform/secret_clipboard.dart';
import '../../platform/secret_selection.dart';
import '../../ui/ui.dart';
import '../../vault/vault_controller.dart';
import '../lock/gate_widgets.dart';
import 'forwarders/forwarder.dart';
import 'generator_widgets.dart';
import 'username_generator.dart';
import 'username_settings.dart';
import 'username_state.dart';
import 'word_list.dart';

/// The username half of the generator: a random word, a plus address, a catch-all address or an alias a forwarding service
/// makes, with the choices of each. Words and addresses are made at once and again with "Again"; an alias is made on "Create an
/// alias" only, since each one is a new alias at the service. What the person set, tokens included, is kept encrypted in the vault
/// ([usernameSettingsProvider]); what they copy or use, and each alias as soon as it exists, goes into the history under "Recently
/// generated".
class UsernamePanel extends ConsumerStatefulWidget {
  const UsernamePanel({super.key, this.website, this.page = false, required this.onUse});

  /// Whether it is on the Generator tab: the main button is "Save as login" and sits under the username.
  final bool page;

  /// The website the username is for, as an address or a host, which an alias service shows beside the alias; null when it is not for
  /// one.
  final String? website;

  /// Called with the username when the main button is pressed, after it is in the history.
  final ValueChanged<String> onUse;

  @override
  ConsumerState<UsernamePanel> createState() => _UsernamePanelState();
}

class _UsernamePanelState extends ConsumerState<UsernamePanel> {
  var _value = '';

  /// Raised when the next username rolls in: Again, a new alias and another kind do, typing and a switch don't.
  var _rolls = 0;
  String? _via;
  String? _error;
  var _busy = false;
  var _started = false;

  // Held from the start: `ref` can't be read once the sheet is going, and what was typed last is saved then
  late final UsernameSettingsController _settingsNotifier;

  @override
  void initState() {
    super.initState();
    _settingsNotifier = ref.read(usernameSettingsProvider.notifier);
  }

  @override
  void dispose() {
    // What was typed last is saved before the sheet goes
    _save();
    super.dispose();
  }

  UsernameSettings get _settings => ref.read(usernameSettingsProvider).value ?? const UsernameSettings();

  void _save() => unawaited(_settingsNotifier.save());

  void _apply(UsernameSettings next, {bool now = true}) {
    final otherKind = next.type != _settings.type;
    unawaited(_settingsNotifier.change(next, now: now));
    // A kind that is made at once is made again with the new choices; an alias waits for its button
    if (next.type != UsernameType.forwarded) {
      unawaited(_make(next, roll: otherKind));
    } else {
      setState(() {
        _value = '';
        _via = null;
        _error = null;
      });
    }
  }

  /// A word or an address by [settings].
  Future<void> _make(UsernameSettings settings, {bool roll = false}) async {
    final words = ref.read(wordListProvider).value ?? const <String>[];
    if (settings.type == UsernameType.word && words.isEmpty) {
      // The words load once; the first word is made when they are there
      setState(() => _value = '');
      return;
    }
    try {
      final made = await ref.read(usernameServiceProvider).generate(settings, words: words);
      if (!mounted) return;
      setState(() {
        _value = made.value;
        _via = null;
        _error = null;
        if (roll) _rolls++;
      });
    } on UsernameError catch (error) {
      if (!mounted) return;
      setState(() {
        _value = '';
        _via = null;
        _error = context.t('generator.username.error.${error.reason.name}');
      });
    }
  }

  /// A new alias at the chosen service, for the website; the alias is in the history as soon as it exists.
  Future<void> _create() async {
    final settings = _settings;
    _save();
    if (ref.read(networkGateProvider).offline) {
      setState(() => _error = context.t('generator.username.error.offline'));
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    // What keeping the alias needs is read now: the alias is kept right after the await, when the sheet may have been closed
    final keeper = _keeper();
    try {
      final made = await ref.read(usernameServiceProvider).generate(settings, website: widget.website);
      _remember(made.value, via: made.via, keeper: keeper);
      if (!mounted) return;
      setState(() {
        _value = made.value;
        _via = made.via;
        _rolls++;
      });
    } on ForwarderException catch (error) {
      if (!mounted) return;
      final said = error.detail;
      final message = context.t('generator.username.error.${error.problem.name}');
      setState(() => _error = said == null ? message : '$message ${context.t('generator.username.error.said', {'detail': said})}');
    } on UsernameError catch (error) {
      if (!mounted) return;
      setState(() => _error = context.t('generator.username.error.${error.reason.name}'));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// What keeping a username in the history needs, read while the sheet is alive.
  ({VaultController vault, DateTime Function() clock, String? site}) _keeper() =>
      (vault: ref.read(vaultControllerProvider.notifier), clock: ref.read(clockProvider), site: hostOfWebsite(widget.website));

  void _remember(String value, {String? via, ({VaultController vault, DateTime Function() clock, String? site})? keeper}) {
    final kept = keeper ?? _keeper();
    final at = kept.clock().millisecondsSinceEpoch;
    final item = GeneratedPassword(password: value, site: kept.site, at: at, kind: GeneratedKind.username, via: via);
    unawaited(kept.vault.rememberGenerated(item));
  }

  Future<void> _copy() async {
    if (_value.isEmpty) return;
    _remember(_value, via: _via);
    if (await ref.read(secretClipboardProvider).copy(_value) && mounted) {
      ref.read(toastsProvider.notifier).show(context.t('logins.copied.username'));
    }
  }

  void _use() {
    if (_value.isEmpty) return;
    _save();
    // An alias was kept when it was made; the others when they are used
    if (_via == null) _remember(_value);
    widget.onUse(_value);
  }

  @override
  Widget build(BuildContext context) {
    final p = context.palette;
    final b = context.bmc;
    final loaded = ref.watch(usernameSettingsProvider);
    ref.listen(wordListProvider, (_, next) {
      if (next.hasValue && _settings.type == UsernameType.word && _value.isEmpty) unawaited(_make(_settings));
    });
    final settings = loaded.value;
    if (settings == null) return const Center(child: CircularProgressIndicator());
    if (!_started) {
      _started = true;
      if (settings.type != UsernameType.forwarded) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (mounted) unawaited(_make(settings));
        });
      }
    }
    final forwarded = settings.type == UsernameType.forwarded;
    final id = settings.forwarder ?? ForwarderId.values.first;

    final create = context.t(_busy ? 'generator.username.creating' : 'generator.username.create');
    final onAgain = forwarded ? (_busy ? null : () => unawaited(_create())) : () => unawaited(_make(settings, roll: true));
    final againIcon = forwarded ? Icons.alternate_email_rounded : Icons.refresh_rounded;
    final againLabel = forwarded ? create : context.t('generator.again');
    final onCopy = _value.isEmpty ? null : () => unawaited(_copy());
    final mono = AppType.mono().copyWith(fontSize: widget.page ? 24 : 20, height: widget.page ? 1.45 : 1.35, color: p.text);
    // Named, or a screen reader says only the made-up word, and nothing at all before there is one
    final shown = MergeSemantics(
      child: Semantics(
        label: context.t('identities.field.username'),
        child: Semantics(
          liveRegion: true,
          label: _value,
          child: ExcludeSemantics(
            child: _value.isEmpty
                ? Text(
                    forwarded && !_busy ? context.t('generator.username.placeholder') : '',
                    style: AppType.body1.copyWith(color: b.faint),
                  )
                : RollingText(text: _value, roll: _rolls, style: mono),
          ),
        ),
      ),
    );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        GroupCard(
          child: Padding(
            padding: widget.page ? const EdgeInsets.fromLTRB(18, 20, 18, 16) : const EdgeInsets.fromLTRB(18, 18, 10, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              spacing: widget.page ? 14 : 10,
              children: [
                if (widget.page) ...[
                  ConstrainedBox(constraints: const BoxConstraints(minHeight: 70), child: shown),
                  // A username has no strength to speak of, so there is no bar: a full one called a plain word strong
                  if (_value.isNotEmpty) ResultMeter(value: _value, label: context.t('generator.madeAtRandom'), color: p.textSecondary),
                ] else ...[
                  shown,
                  Row(
                    children: [
                      const Spacer(),
                      TextButton.icon(onPressed: onAgain, icon: Icon(againIcon, size: 18), label: Text(againLabel)),
                      TextButton(onPressed: onCopy, child: Text(context.t('logins.copy'))),
                    ],
                  ),
                ],
              ],
            ),
          ),
        ),
        if (_error != null)
          AppAlert(
            // Nothing typed yet is no mistake: the message says what to type
            severity: switch (settings.type) {
              UsernameType.plusAddress when settings.baseEmail.isEmpty => AlertSeverity.info,
              UsernameType.catchAll when settings.catchAllDomain.isEmpty => AlertSeverity.info,
              _ => AlertSeverity.error,
            },
            child: Text(_error!),
          ),
        if (widget.page)
          PageActions(onSave: _value.isEmpty ? null : _use, againIcon: againIcon, againLabel: againLabel, onAgain: onAgain, onCopy: onCopy),
        SegmentedControl<UsernameType>(
          options: [
            SegmentOption(value: UsernameType.word, label: context.t('generator.username.type.word')),
            SegmentOption(value: UsernameType.plusAddress, label: context.t('generator.username.type.plus')),
            SegmentOption(value: UsernameType.catchAll, label: context.t('generator.username.type.catchall')),
            SegmentOption(value: UsernameType.forwarded, label: context.t('generator.username.type.forwarded')),
          ],
          value: settings.type,
          // The service shown first is the one used until another is picked
          onChanged: (type) => _apply(settings.copyWith(type: type, forwarder: settings.forwarder ?? ForwarderId.values.first)),
          semanticLabel: context.t('generator.username.type.label'),
          size: SegmentSize.small,
          scrollable: true,
        ),
        switch (settings.type) {
          UsernameType.word => Group(
            children: [
              GroupRow(
                first: true,
                primary: context.t('generator.username.capitalise'),
                control: Semantics(
                  label: context.t('generator.username.capitalise'),
                  child: AppSwitch(
                    value: settings.capitalise,
                    onChanged: (on) => _apply(settings.copyWith(capitalise: on)),
                  ),
                ),
              ),
              GroupRow(
                primary: context.t('generator.username.number'),
                control: Semantics(
                  label: context.t('generator.username.number'),
                  child: AppSwitch(
                    value: settings.includeNumber,
                    onChanged: (on) => _apply(settings.copyWith(includeNumber: on)),
                  ),
                ),
              ),
            ],
          ),
          UsernameType.plusAddress => _SettingField(
            key: const ValueKey('plus'),
            labelId: 'generator.username.baseEmail',
            hintId: 'generator.username.baseEmail.hint',
            initial: settings.baseEmail,
            keyboardType: TextInputType.emailAddress,
            onChanged: (text) => _apply(settings.copyWith(baseEmail: text.trim()), now: false),
            onDone: _save,
          ),
          UsernameType.catchAll => _SettingField(
            key: const ValueKey('catchall'),
            labelId: 'generator.username.catchAll',
            hintId: 'generator.username.catchAll.hint',
            initial: settings.catchAllDomain,
            keyboardType: TextInputType.url,
            onChanged: (text) => _apply(settings.copyWith(catchAllDomain: text.trim()), now: false),
            onDone: _save,
          ),
          UsernameType.forwarded => Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            spacing: 12,
            children: [
              DropdownButtonFormField<ForwarderId>(
                isExpanded: true,
                initialValue: id,
                decoration: InputDecoration(labelText: context.t('generator.username.forwarder')),
                items: [for (final forwarder in ForwarderId.values) DropdownMenuItem(value: forwarder, child: Text(forwarder.label))],
                onChanged: (next) => _apply(settings.copyWith(forwarder: next ?? id)),
              ),
              // Keyed by the service, so each has its own fields
              _SettingField(
                key: ValueKey('token:${id.id}'),
                labelId: 'generator.username.token',
                hintId: 'generator.username.token.hint',
                initial: settings.forwarderSettings(id).token,
                obscure: true,
                onChanged: (text) =>
                    _apply(settings.withForwarder(id, settings.forwarderSettings(id).copyWith(token: text.trim())), now: false),
                onDone: _save,
              ),
              if (id.needsDomain)
                _SettingField(
                  key: ValueKey('domain:${id.id}'),
                  labelId: 'generator.username.domain',
                  hintId: 'generator.username.domain.hint',
                  initial: settings.forwarderSettings(id).domain,
                  placeholder: id.defaultDomain,
                  keyboardType: TextInputType.url,
                  onChanged: (text) =>
                      _apply(settings.withForwarder(id, settings.forwarderSettings(id).copyWith(domain: text.trim())), now: false),
                  onDone: _save,
                ),
              if (id.supportsBaseUrl)
                _SettingField(
                  key: ValueKey('base:${id.id}'),
                  labelId: 'generator.username.baseUrl',
                  hintId: 'generator.username.baseUrl.hint',
                  initial: settings.forwarderSettings(id).baseUrl,
                  keyboardType: TextInputType.url,
                  onChanged: (text) =>
                      _apply(settings.withForwarder(id, settings.forwarderSettings(id).copyWith(baseUrl: text.trim())), now: false),
                  onDone: _save,
                ),
            ],
          ),
        },
        Text(context.t('generator.username.note'), style: AppType.caption.copyWith(color: b.faint)),
        if (!widget.page)
          FilledButton(style: largeButtonStyle, onPressed: _value.isEmpty ? null : _use, child: Text(context.t('generator.username.use'))),
      ],
    );
  }
}

/// A text setting with its label and hint. It reads [initial] once; the owner keeps what is typed through [onChanged].
class _SettingField extends StatefulWidget {
  const _SettingField({
    super.key,
    required this.labelId,
    required this.hintId,
    required this.initial,
    required this.onChanged,
    required this.onDone,
    this.obscure = false,
    this.placeholder,
    this.keyboardType,
  });

  final String labelId;
  final String hintId;
  final String initial;
  final ValueChanged<String> onChanged;

  /// Called when the person is done typing (the keyboard's action, or a tap elsewhere).
  final VoidCallback onDone;
  final bool obscure;
  final String? placeholder;
  final TextInputType? keyboardType;

  @override
  State<_SettingField> createState() => _SettingFieldState();
}

class _SettingFieldState extends State<_SettingField> {
  late final _controller = TextEditingController(text: widget.initial);
  var _hidden = true;

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final b = context.bmc;
    final decoration = InputDecoration(
      labelText: context.t(widget.labelId),
      hintText: widget.placeholder,
      suffixIcon: widget.obscure
          ? RevealPasswordButton(name: context.t(widget.labelId), shown: !_hidden, onPressed: () => setState(() => _hidden = !_hidden))
          : null,
    );
    void onEditingComplete() {
      FocusScope.of(context).nextFocus();
      widget.onDone();
    }

    final field = widget.obscure
        ? SecretSelection(
            child: TextField(
              enableIMEPersonalizedLearning: false,
              controller: _controller,
              autocorrect: false,
              enableSuggestions: false,
              autofillHints: null,
              obscureText: _hidden,
              contextMenuBuilder: secretTextMenu,
              keyboardType: widget.keyboardType,
              onChanged: widget.onChanged,
              onEditingComplete: onEditingComplete,
              onTapOutside: (_) => widget.onDone(),
              decoration: decoration,
            ),
          )
        : TextField(
            enableIMEPersonalizedLearning: false,
            controller: _controller,
            autocorrect: false,
            enableSuggestions: false,
            autofillHints: null,
            keyboardType: widget.keyboardType,
            onChanged: widget.onChanged,
            onEditingComplete: onEditingComplete,
            onTapOutside: (_) => widget.onDone(),
            decoration: decoration,
          );
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 4,
      children: [
        field,
        Text(context.t(widget.hintId), style: AppType.caption.copyWith(color: b.faint)),
      ],
    );
  }
}
