// The password managers the app imports from, read by Kemlock-core: Bitwarden (also its password-protected export), 1Password,
// LastPass, Dashlane, Proton Pass, Enpass, the browsers' CSV files and a CSV whose columns the person maps. The rest of the import
// code here (`importers.dart`, `import_merge.dart`) is the app's own copy and has types of its own for what a file held and why an
// entry was left out; this file is the one seam between the two, so the import sheet reads these files the way it reads the others:
// a [detectManager] before the older detection, a [readManager] that gives the app's [ImportPreview].
//
// Nothing here reads a file's text by itself or keeps it.
import 'dart:typed_data';

import 'package:kemlock_core/features/import/formats/generic_csv.dart' as core show csvMappingFields;
import 'package:kemlock_core/features/import/import_file.dart' as core show ImportReadError, detectImport, foreignArchiveText;
import 'package:kemlock_core/features/import/importers.dart' as core show ForeignImport, ImportError, ImportSource;
import 'package:kemlock_core/features/import/password_managers.dart' as core show csvColumnsOf, readPasswordManager;

import '../../core/ids.dart';
import 'formats/import_extras.dart';
import 'import_merge.dart';
import 'importers.dart' show ImportError, ImportErrorCode;

/// The password managers and CSV files Kemlock-core reads.
enum ManagerSource {
  bitwarden(core.ImportSource.bitwarden),
  onePassword(core.ImportSource.onePassword),
  lastPass(core.ImportSource.lastPass),
  dashlane(core.ImportSource.dashlane),
  protonPass(core.ImportSource.protonPass),
  enpass(core.ImportSource.enpass),

  /// A CSV of logins from a browser or another manager whose columns have the usual names.
  csv(core.ImportSource.csv),

  /// A CSV whose columns the person says: the sheet asks which is which before it reads the file.
  genericCsv(core.ImportSource.genericCsv);

  const ManagerSource(this.coreSource);

  final core.ImportSource coreSource;
}

/// What a file was found to be, without reading it: the manager, and whether it needs a password.
typedef DetectedManager = ({ManagerSource source, bool encrypted});

/// The manager [text] is an export of, or null when it is not one (a Kemlock export, an authenticator's backup, a list of links, a
/// Credential Exchange file: the older detection tells those).
DetectedManager? detectManager(String text) {
  final found = core.detectImport(text);
  final source = found?.source;
  if (found == null || source == null) return null;
  for (final manager in ManagerSource.values) {
    if (manager.coreSource == source) return (source: manager, encrypted: found.encrypted);
  }
  return null;
}

/// The text of the data of a zip another manager wrote (1Password's `.1pux`, Proton Pass's, Dashlane's, Bitwarden's), or null for
/// any other file. Throws [core.ImportReadError] for an archive of one that is damaged or too large.
String? managerArchiveText(Uint8List bytes) => core.foreignArchiveText(bytes);

/// Whether [error] is a manager's archive that can't be opened.
bool isArchiveReadError(Object error) => error is core.ImportReadError;

/// The fields a column of a CSV may be said to hold, in the order the sheet lists them.
List<String> get mappingFields => core.csvMappingFields;

/// The header of the CSV [text] and the column each field most likely is in (field name to column index).
({List<String> header, Map<String, int> suggested}) csvColumns(String text) => core.csvColumnsOf(text);

/// [text] read as an export of [source]: every item with its id, the codes of its logins linked to them. [password] opens a
/// password-protected Bitwarden export, [mapping] says which column of a [ManagerSource.genericCsv] is which. Throws [ImportError].
Future<ImportPreview> readManager(
  ManagerSource source,
  String text, {
  String? password,
  Map<String, int>? mapping,
  String Function()? newId,
  required int now,
}) async {
  final core.ForeignImport result;
  try {
    result = await core.readPasswordManager(
      source.coreSource,
      text,
      password: password == null || password.isEmpty ? null : password,
      mapping: mapping,
      newId: newId ?? newUuid,
      now: now,
    );
  } on core.ImportError catch (error) {
    // The same codes, by name
    throw ImportError(ImportErrorCode.values.byName(error.code.name));
  }
  return ImportPreview(
    accounts: result.accounts,
    backupServices: const [],
    skipped: result.skipped,
    passkeys: result.passkeys,
    keys: result.keys,
    notes: result.notes,
    logins: result.logins,
    cards: result.cards,
    identities: result.identities,
    skips: [for (final skip in result.skips) ImportSkip(skip.title, SkipReason.values.byName(skip.reason.name), detail: skip.detail)],
    notices: [for (final notice in result.notices) ImportNotice(notice.title, NoticeReason.values.byName(notice.reason.name))],
    units: [for (final unit in result.units) ImportUnit(id: unit.id, name: unit.name, shared: unit.shared)],
    unitOf: result.unitOf,
  );
}
