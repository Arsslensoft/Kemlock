/// The one way to trust a certificate the phone doesn't: the person compares its fingerprint and says so, for that one
/// server. It shows nothing for a server the phone trusts, or whose certificate is the one already trusted.
/// [TrustedCertificate] takes such a certificate back.
library;

import 'dart:async';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../i18n/messages.dart';
import '../../platform/pinned_http.dart';
import '../../ui/ui.dart';
import 'kemlock_setup.dart' show kemlockCertificateProbeProvider;
import 'sync_sheet_frame.dart';
import 'sync_store.dart';

class CertificateTrust extends ConsumerStatefulWidget {
  const CertificateTrust({super.key, required this.url, required this.onTrusted, this.pin, this.keep});

  /// The server's address.
  final String url;

  /// The certificate its saved target trusts, if it has one.
  final String? pin;

  /// Runs once the person has trusted the certificate shown.
  final VoidCallback onTrusted;

  /// Takes the fingerprint in place of the phone's trusted certificates, for a connection that isn't saved.
  final ValueChanged<String>? keep;

  @override
  ConsumerState<CertificateTrust> createState() => _CertificateTrustState();
}

class _CertificateTrustState extends ConsumerState<CertificateTrust> {
  String? _offered;
  var _changed = false;

  Uri? get _server {
    final server = Uri.tryParse(widget.url.trim());
    return server == null || server.scheme != 'https' || server.host.isEmpty ? null : server;
  }

  @override
  void initState() {
    super.initState();
    unawaited(_look());
  }

  @override
  void didUpdateWidget(CertificateTrust old) {
    super.didUpdateWidget(old);
    // Another address typed since: what was shown is another server's
    if (old.url != widget.url) {
      _offered = null;
      unawaited(_look());
    }
  }

  Future<void> _look() async {
    final server = _server;
    if (server == null) return;
    final String? shown;
    try {
      shown = await ref.read(kemlockCertificateProbeProvider)(server);
    } catch (_) {
      return; // Offline, or no answer: nothing to ask
    }
    // The address changed while this one was asked
    if (shown == null || !mounted || server != _server) return;
    final trusted = ref.read(certificatePinsProvider).trustedFor(server, widget.pin);
    if (trusted != null && normalizeFingerprint(trusted) == normalizeFingerprint(shown)) return;
    setState(() {
      _offered = shown;
      _changed = trusted != null;
    });
  }

  void _trust() {
    final server = _server;
    final offered = _offered;
    if (server == null || offered == null) return;
    if (widget.keep case final keep?) {
      keep(offered);
    } else {
      ref.read(syncProvider.notifier).trustCertificate(server, offered);
    }
    setState(() => _offered = null);
    widget.onTrusted();
  }

  @override
  Widget build(BuildContext context) {
    final offered = _offered;
    final server = _server;
    // Trusted meanwhile, from another of these for the same server
    if (offered == null || server == null || ref.read(certificatePinsProvider).pinFor(server) == offered) {
      return const SizedBox.shrink();
    }
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      spacing: 12,
      children: [
        Text(context.t('kemlock.cert.title'), style: AppType.h6),
        SheetText(context.t('kemlock.cert.body')),
        AppAlert(severity: AlertSeverity.warning, child: Text(context.t(_changed ? 'kemlock.cert.changed' : 'kemlock.cert.warning'))),
        SelectableText(offered, style: AppType.mono(fontSize: 13, color: context.palette.text)),
        OutlinedButton(key: const ValueKey('certificate-trust'), onPressed: _trust, child: Text(context.t('kemlock.cert.trust'))),
      ],
    );
  }
}

/// The row, where a connection is shown, that says a certificate is trusted for its server, with the way to take it
/// back. Nothing for a server the phone trusts by itself.
class TrustedCertificate extends ConsumerStatefulWidget {
  const TrustedCertificate({super.key, required this.url, required this.onTakenBack, this.pin});

  /// The server's address.
  final String url;

  /// The certificate its saved target trusts, if it has one.
  final String? pin;

  /// Runs once the certificate has been taken back.
  final VoidCallback onTakenBack;

  @override
  ConsumerState<TrustedCertificate> createState() => _TrustedCertificateState();
}

class _TrustedCertificateState extends ConsumerState<TrustedCertificate> {
  @override
  Widget build(BuildContext context) {
    final server = Uri.tryParse(widget.url.trim());
    final pins = ref.read(certificatePinsProvider);
    if (server == null || server.host.isEmpty || pins.trustedFor(server, widget.pin) == null) return const SizedBox.shrink();
    return Wrap(
      spacing: 8,
      crossAxisAlignment: WrapCrossAlignment.center,
      children: [
        Text(
          context.t('kemlock.cert.trusted', {'host': server.host}),
          style: AppType.caption.copyWith(color: context.palette.textSecondary),
        ),
        TextButton(
          key: ValueKey('certificate-forget-${server.host}'),
          onPressed: () {
            pins.takeBack(server);
            setState(() {});
            widget.onTakenBack();
          },
          child: Text(context.t('kemlock.cert.forget')),
        ),
      ],
    );
  }
}
