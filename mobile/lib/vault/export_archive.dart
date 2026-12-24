/// The `.zip` an export of a vault with attached files is saved as.
///
/// It is stored, not compressed, and holds `export.json`, the ordinary
/// export, then each attached file: in an encrypted export, the `KMA1`
/// file as the phone keeps it, at `files/<attachment id>`, whose key is
/// inside the sealed payload, so nothing is encrypted again and the
/// archive tells only sizes. Unzipped, `export.json` opens in any version
/// of Klavidor. A plain export never carries files; an archive an older
/// version wrote with plain files (`files/<attachment id>/<name>`) still
/// opens.
///
/// The names, the limits, the types and the reading of an archive are the
/// core's, which the browser extension reads too: archives come from
/// anywhere when imported, so reading refuses one with too many entries,
/// an entry too large or of a name it doesn't expect, before any content
/// is read. This file adds what needs a file system: writing the archive
/// to a path, a file at a time, and reading it from one.
library;

import 'dart:convert';
import 'dart:io';

import 'package:archive/archive_io.dart';
import 'package:kemlock_core/vault/export_archive.dart';

export 'package:kemlock_core/vault/export_archive.dart';

/// Writes an archive of [exportJson] and [files] to [path], one file at a
/// time, so only one is in memory at once. A file is named `files/<id>`,
/// or `files/<id>/<name>` when it has a [ArchiveAttachment.name]. Returns
/// the ids of files that weren't there to write.
Future<List<String>> writeExportArchive(String path, {required String exportJson, required List<ArchiveAttachment> files}) async {
  final missing = <String>[];
  final encoder = ZipFileEncoder()..create(path, level: ZipFileEncoder.store);
  try {
    final json = utf8.encode(exportJson);
    encoder.addArchiveFile(ArchiveFile.noCompress(exportArchiveJson, json.length, json));
    for (final file in files) {
      final bytes = await file.bytes();
      if (bytes == null) {
        missing.add(file.id);
        continue;
      }
      final name = file.name == null ? 'files/${file.id}' : 'files/${file.id}/${_safeFileName(file.name!)}';
      encoder.addArchiveFile(ArchiveFile.noCompress(name, bytes.length, bytes));
    }
  } finally {
    await encoder.close();
  }
  return missing;
}

/// A file's name as an archive entry: no folders, nothing empty.
String _safeFileName(String name) {
  final base = name.split(RegExp(r'[/\\]')).where((part) => part.isNotEmpty && part != '.' && part != '..').lastOrNull ?? '';
  return base.isEmpty ? 'file' : base;
}

/// Reads the archive at [path]; see [readExportArchive].
Future<ExportArchive> readExportArchiveFile(String path) async => readExportArchive(await File(path).readAsBytes());
