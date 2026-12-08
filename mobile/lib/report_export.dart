import 'dart:convert';
import 'dart:io';

import 'package:archive/archive.dart';
import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:share_plus/share_plus.dart';

import 'api.dart';

String _xml(String value) => value.replaceAll('&', '&amp;').replaceAll('<', '&lt;')
    .replaceAll('>', '&gt;').replaceAll('"', '&quot;').replaceAll("'", '&apos;');

String _time(dynamic value) {
  final date = DateTime.tryParse(value?.toString() ?? '')?.toLocal();
  if (date == null) return 'Unavailable';
  String two(int n) => n.toString().padLeft(2, '0');
  return '${date.year}-${two(date.month)}-${two(date.day)} ${two(date.hour)}:${two(date.minute)}';
}

String _duration(dynamic value) {
  if (value is! num) return '—';
  final seconds = value.toInt();
  return '${seconds ~/ 60}m ${seconds % 60}s';
}

List<String> _row(JsonRow row) => [
  row['userName']?.toString() ?? '',
  row['contactName']?.toString() ?? '',
  row['direction']?.toString() ?? '',
  row['status']?.toString() ?? '',
  _time(row['startedAt']),
  _duration(row['duration']),
];

const _headers = ['Staff Name', 'Contact Name', 'Direction', 'Status', 'Date & Time', 'Duration'];

Future<void> exportCallReport({
  required BuildContext context,
  required String format,
  required List<JsonRow> calls,
  required List<JsonRow> summary,
  required String staffLabel,
  required String dateLabel,
}) async {
  final total = summary.fold<int>(0, (v, r) => v + ((r['total'] as num?)?.toInt() ?? 0));
  final connected = summary.fold<int>(0, (v, r) => v + ((r['connected'] as num?)?.toInt() ?? 0));
  final missed = summary.fold<int>(0, (v, r) => v + ((r['missed'] as num?)?.toInt() ?? 0));
  final unanswered = summary.fold<int>(0, (v, r) => v + ((r['notAnswered'] as num?)?.toInt() ?? 0));
  final duration = summary.fold<int>(0, (v, r) => v + ((r['seconds'] as num?)?.toInt() ?? 0));
  final stats = <List<String>>[
    ['Staff filter', staffLabel], ['Date range', dateLabel],
    ['Total calls', '$total'], ['Connected', '$connected'], ['Missed', '$missed'],
    ['Not answered', '$unanswered'], ['Total call duration', _duration(duration)],
  ];
  final rows = calls.map(_row).toList();
  final directory = await getTemporaryDirectory();
  final stamp = DateTime.now().toLocal().toIso8601String().replaceAll(':', '-').split('.').first;
  late final String filename;
  late final List<int> bytes;

  if (format == 'xlsx') {
    final book = Excel.createExcel();
    final sheet = book['Call Report'];
    sheet.appendRow([TextCellValue('STAR POWER SALEM — CALL ACTIVITY REPORT')]);
    for (final stat in stats) {
      sheet.appendRow(stat.map((v) => TextCellValue(v)).toList());
    }
    sheet.appendRow([TextCellValue('')]);
    sheet.appendRow(_headers.map((v) => TextCellValue(v)).toList());
    for (final row in rows) {
      sheet.appendRow(row.map((v) => TextCellValue(v)).toList());
    }
    final encoded = book.encode();
    if (encoded == null) throw Exception('Could not create the Excel workbook.');
    bytes = encoded;
    filename = 'star-power-call-report-$stamp.xlsx';
  } else if (format == 'pdf') {
    final doc = pw.Document();
    doc.addPage(pw.MultiPage(build: (_) => [
      pw.Header(level: 0, child: pw.Text('STAR POWER SALEM — CALL ACTIVITY REPORT')),
      pw.Text('Staff: $staffLabel'),
      pw.Text('Dates: $dateLabel'),
      pw.SizedBox(height: 12),
      pw.Table.fromTextArray(data: [['Metric', 'Value'], ...stats]),
      pw.SizedBox(height: 18),
      pw.Header(level: 1, child: pw.Text('Call details')),
      pw.Table.fromTextArray(headers: _headers, data: rows,
        headerStyle: pw.TextStyle(fontWeight: pw.FontWeight.bold),
        cellStyle: const pw.TextStyle(fontSize: 7),
        headerDecoration: pw.BoxDecoration(color: PdfColor.fromInt(0xFFE8EEF8))),
    ]));
    bytes = await doc.save();
    filename = 'star-power-call-report-$stamp.pdf';
  } else {
    String paragraph(String text, {bool bold = false}) =>
      '<w:p><w:r>${bold ? '<w:rPr><w:b/></w:rPr>' : ''}<w:t xml:space="preserve">${_xml(text)}</w:t></w:r></w:p>';
    String table(List<List<String>> tableRows) => '<w:tbl><w:tblPr><w:tblBorders>'
      '<w:top w:val="single" w:sz="4"/><w:left w:val="single" w:sz="4"/>'
      '<w:bottom w:val="single" w:sz="4"/><w:right w:val="single" w:sz="4"/>'
      '<w:insideH w:val="single" w:sz="4"/><w:insideV w:val="single" w:sz="4"/>'
      '</w:tblBorders></w:tblPr>${tableRows.map((r) => '<w:tr>${r.map((c) =>
        '<w:tc><w:tcPr><w:tcW w:w="1800" w:type="dxa"/></w:tcPr>${paragraph(c)}</w:tc>').join()}</w:tr>').join()}</w:tbl>';
    final document = '<?xml version="1.0" encoding="UTF-8" standalone="yes"?>'
      '<w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main">'
      '<w:body>${paragraph('STAR POWER SALEM — CALL ACTIVITY REPORT', bold: true)}'
      '${paragraph('Staff: $staffLabel')}${paragraph('Dates: $dateLabel')}'
      '${paragraph('Summary', bold: true)}${table([['Metric', 'Value'], ...stats])}'
      '${paragraph('Call details', bold: true)}${table([_headers, ...rows])}'
      '<w:sectPr><w:pgSz w:w="11906" w:h="16838"/></w:sectPr></w:body></w:document>';
    final archive = Archive();
    void add(String name, String content) {
      final data = utf8.encode(content);
      archive.addFile(ArchiveFile(name, data.length, data));
    }
    add('[Content_Types].xml', '<?xml version="1.0" encoding="UTF-8"?>'
      '<Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types">'
      '<Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/>'
      '<Default Extension="xml" ContentType="application/xml"/>'
      '<Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/>'
      '</Types>');
    add('_rels/.rels', '<?xml version="1.0" encoding="UTF-8"?>'
      '<Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships">'
      '<Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/>'
      '</Relationships>');
    add('word/document.xml', document);
    bytes = ZipEncoder().encode(archive);
    filename = 'star-power-call-report-$stamp.docx';
  }

  final file = File('${directory.path}/$filename');
  await file.writeAsBytes(bytes, flush: true);
  await Share.shareXFiles([XFile(file.path)], subject: 'Star Power Salem call report');
}
