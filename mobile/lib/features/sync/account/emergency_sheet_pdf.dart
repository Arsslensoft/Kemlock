/// The Emergency Sheet on paper: the server, the account, when the sheet was made, the Secret Key as text and as the QR
/// code a new phone scans (`kemlock-sk://v1?...`, `KmEmergencySheetText.toQrUri`), and a line to write the master password
/// on. The words come from the caller (the app's language); the fonts are the app's Geist, as the other printouts use.
library;

import 'dart:math' as math;
import 'dart:typed_data';

import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;

import '../../export/qr_printout.dart' show QrPdfFonts;

/// What goes on the page, already in words.
class EmergencySheetPage {
  const EmergencySheetPage({
    required this.title,
    required this.keep,
    required this.never,
    required this.rows,
    required this.qr,
    required this.scanHint,
    required this.passwordLabel,
  });

  final String title;

  /// "Keep this sheet somewhere safe and offline."
  final String keep;

  /// "The server never has your Secret Key."
  final String never;

  /// Label and value pairs: server, account, created, Secret Key.
  final List<({String label, String value})> rows;

  /// The QR payload.
  final String qr;
  final String scanHint;

  /// The label above the line the master password is written on.
  final String passwordLabel;
}

const _muted = PdfColor.fromInt(0xFF555555);

/// The sheet as a PDF on paper of [format].
Future<Uint8List> buildEmergencySheetPdf(EmergencySheetPage page, PdfPageFormat format, QrPdfFonts fonts, {bool compress = true}) {
  final margin = math.max(format.marginLeft, 0.6 * PdfPageFormat.inch);
  final doc = pw.Document(
    title: page.title,
    compress: compress,
    version: PdfVersion.pdf_1_4,
    theme: pw.ThemeData.withFont(base: fonts.regular, bold: fonts.bold),
  );
  doc.addPage(
    pw.Page(
      pageFormat: format.copyWith(marginLeft: margin, marginRight: margin, marginTop: margin, marginBottom: margin),
      build: (context) => pw.Column(
        crossAxisAlignment: pw.CrossAxisAlignment.start,
        children: [
          pw.Text(page.title, style: pw.TextStyle(fontSize: 20, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 6),
          pw.Text(page.keep, style: const pw.TextStyle(fontSize: 10, color: _muted)),
          pw.Text(page.never, style: const pw.TextStyle(fontSize: 10, color: _muted)),
          pw.SizedBox(height: 18),
          for (final row in page.rows)
            pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 6),
              child: pw.Row(
                crossAxisAlignment: pw.CrossAxisAlignment.start,
                children: [
                  pw.SizedBox(
                    width: 96,
                    child: pw.Text(row.label, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
                  ),
                  pw.Expanded(child: pw.Text(row.value, style: const pw.TextStyle(fontSize: 11))),
                ],
              ),
            ),
          pw.SizedBox(height: 16),
          pw.Center(
            child: pw.Column(
              children: [
                pw.BarcodeWidget(
                  barcode: pw.Barcode.qrCode(errorCorrectLevel: pw.BarcodeQRCorrectionLevel.medium),
                  data: page.qr,
                  width: 170,
                  height: 170,
                  drawText: false,
                ),
                pw.SizedBox(height: 6),
                pw.Text(page.scanHint, style: const pw.TextStyle(fontSize: 9, color: _muted)),
              ],
            ),
          ),
          pw.SizedBox(height: 24),
          pw.Text(page.passwordLabel, style: pw.TextStyle(fontSize: 11, fontWeight: pw.FontWeight.bold)),
          pw.SizedBox(height: 22),
          pw.Divider(thickness: 0.6, color: _muted),
        ],
      ),
    ),
  );
  return doc.save();
}
