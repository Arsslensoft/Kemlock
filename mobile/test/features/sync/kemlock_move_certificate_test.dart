// A move that reads a WebDAV folder whose certificate changed offers to compare the new one.
import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/sync/kemlock_move_sheet.dart';
import 'package:kemlock/features/sync/kemlock_setup.dart';
import 'package:kemlock/features/sync/sync.dart';
import 'package:kemlock/features/sync/sync_store.dart';
import 'package:kemlock/features/sync/webdav.dart';
import 'package:kemlock/platform/pinned_http.dart';
import 'package:material_ui/material_ui.dart';

import '../../helpers/test_app.dart';
import 'sync_screen_kit.dart';

void main() {
  testWidgets('the folder a move couldn’t reach can have its certificate compared and trusted', (tester) async {
    final kit = SyncSheetKit();
    await kit.pump(
      tester,
      (context) => showDialog<void>(
        context: context,
        builder: (_) => const Dialog(
          child: SingleChildScrollView(child: KemlockMoveCertificate(error: DavError(DavProblem.network))),
        ),
      ),
      overrides: [kemlockCertificateProbeProvider.overrideWithValue((server) async => 'AB12')],
    );
    await kit.save(
      const SyncSettings(
        personal: SyncTarget(
          dav: DavAccount(url: folder, username: 'me', password: 'app-pw'),
          file: 'kemlock.json',
          key: 'k',
        ),
      ),
    );
    await kit.open(tester);
    expect(find.text('AB12'), findsOneWidget);

    await tapButton(tester, t('kemlock.cert.trust'));

    expect(kit.container.read(certificatePinsProvider).pinFor(Uri.parse(folder)), 'AB12');
    // The folder is a saved connection's, so the certificate is still there at the next start
    expect((CertificatePins(kit.kv)..sweep()).pinFor(Uri.parse(folder)), 'AB12');
  });
}
