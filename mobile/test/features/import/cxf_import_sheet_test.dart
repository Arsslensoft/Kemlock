import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:kemlock/features/import/import_sheet.dart';

import '../../fakes/fake_files.dart';
import '../../helpers/test_app.dart';
import '../export/transfer_harness.dart';

// Klavidor's own sample of a CXF 1.0 payload; see the fixtures folder's README.
final _sample = File('test/fixtures/import/cxf/sample.json').readAsStringSync();

Future<void> _read(WidgetTester tester, FakeFiles files, String content) async {
  files.nextPick = FakeFiles.text('export.json', content);
  await tapOn(tester, find.text(t('import.browse')));
}

void main() {
  testWidgets('names a Credential Exchange file after its exporter and previews what it brings and what it leaves out', (tester) async {
    final files = FakeFiles();
    await openSheet(tester, showImportSheet, vault: RecordingVault(), files: files);

    await _read(tester, files, _sample);
    expect(find.text(t('import.detected.cxf', {'app': 'Larkspur Vault'})), findsOneWidget);
    await tapOn(tester, find.text(t('import.read')));

    expect(find.text(t('export.chip.logins', {'count': 1})), findsOneWidget);
    expect(find.text(t('export.chip.cards', {'count': 1})), findsOneWidget);
    expect(find.text(t('export.chip.identities', {'count': 5})), findsOneWidget);
    expect(find.text(t('import.cxf.skipped', {'count': 4})), findsOneWidget);
    expect(find.textContaining(t('import.cxf.skip.wifi')), findsOneWidget);
    expect(find.textContaining(t('import.cxf.skip.file')), findsOneWidget);
    expect(find.text(t('import.cxf.notice.passkeyExtras', {'title': 'Tidewater Forum'})), findsOneWidget);
    // Another app's entries are only ever added
    expect(find.text(t('import.mode.replace')), findsNothing);
  });

  testWidgets('says that a version Klavidor does not read is not read, naming it', (tester) async {
    final files = FakeFiles();
    await openSheet(tester, showImportSheet, vault: RecordingVault(), files: files);
    final v2 = jsonEncode({
      ...(jsonDecode(_sample) as Map<String, Object?>),
      'version': {'major': 2, 'minor': 0},
    });

    await _read(tester, files, v2);
    await tapOn(tester, find.text(t('import.read')));

    expect(find.text(t('import.error.cxf.version', {'version': '2.0'})), findsOneWidget);
  });
}
