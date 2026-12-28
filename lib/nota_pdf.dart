import 'dart:typed_data';

import 'package:barcode/barcode.dart';
import 'package:flutter/material.dart' show BuildContext;
import 'package:flutter/services.dart' show rootBundle;
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pw;
import 'package:printing/printing.dart';

import 'data.dart';

const _unit1 = 'RESIMEN I PASUKAN PELOPOR';
const _unit2 = 'URUSAN TEKNOLOGI INFORMASI DAN KOMUNIKASI';

String _two(int n) => n.toString().padLeft(2, '0');

String _dt(int ms, {bool time = true}) {
  final d = DateTime.fromMillisecondsSinceEpoch(ms);
  final date = '${_two(d.day)}-${_two(d.month)}-${d.year}';
  return time ? '$date ${_two(d.hour)}:${_two(d.minute)}' : date;
}

/// Opens the OS print dialog (print, save as PDF or share) with the nota of
/// log [id]: 2 copies, one A4 page each (more pages if the item list is long).
Future<void> printNota(BuildContext context, String id) async {
  final log = Db.logs.get(id);
  if (log == null) return;
  final bytes = await buildNota(id, log);
  final no = log['log_number'] == null
      ? id
      : log['log_number'].toString().padLeft(3, '0');
  await Printing.layoutPdf(
    name: 'Berita-Acara-$no',
    format: PdfPageFormat.a4,
    onLayout: (_) async => bytes,
  );
}

Future<Uint8List> buildNota(String id, Map log) async {
  final logoA = pw.MemoryImage(
    (await rootBundle.load('assets/logos/logo_kesatuan.png')).buffer
        .asUint8List(),
  );
  final logoB = pw.MemoryImage(
    (await rootBundle.load('assets/logos/logo_tik.png')).buffer.asUint8List(),
  );

  final code = (log['seal'] as String?) ?? Db.seal(id, log);
  final number = log['log_number'] == null
      ? '-'
      : log['log_number'].toString().padLeft(3, '0');
  final printed = _dt(Db.now());

  // ---- items: one row per item type
  final rows = <List<String>>[];
  for (final l in Db.logLines(log)) {
    final acc = (l['acc'] as Map).entries
        .map((e) => '${e.key} x${e.value}')
        .join(', ');
    rows.add([
      Db.lineName(l),
      Db.lineSns(l).join(', '),
      '${(l['unit_ids'] as List).length}',
      acc.isEmpty ? '-' : acc,
    ]);
  }
  final legacy = log['lines'] == null
      ? (log['acc'] as Map?) ?? const {}
      : const {};
  if (legacy.isNotEmpty) {
    rows.add([
      '-',
      '-',
      '-',
      legacy.entries.map((e) => '${e.key} x${e.value}').join(', '),
    ]);
  }

  Map? person(String? pid) => pid == null ? null : Db.people.get(pid);

  final doc = pw.Document(title: 'Berita Acara $number', author: 'REDLINE');
  for (final copy in [1, 2]) {
    doc.addPage(
      pw.MultiPage(
        pageFormat: PdfPageFormat.a4,
        margin: const pw.EdgeInsets.fromLTRB(
          15 * PdfPageFormat.mm,
          12 * PdfPageFormat.mm,
          15 * PdfPageFormat.mm,
          12 * PdfPageFormat.mm,
        ),
        header: (_) => _header(logoA, logoB),
        footer: (ctx) => _footer(id, code, printed, ctx),
        build: (_) => [
          pw.SizedBox(height: 8),
          _info(number, _dt(log['date'] as int), '${log['note']}', code, copy),
          pw.SizedBox(height: 10),
          _items(rows),
          pw.SizedBox(height: 12),
          // one block: never split between pages
          pw.Container(
            child: pw.Column(
              crossAxisAlignment: pw.CrossAxisAlignment.start,
              children: [
                pw.Text('A. PENYERAHAN BARANG', style: _b(11)),
                pw.SizedBox(height: 4),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _sig(
                      'Yang Menyerahkan',
                      log['sig_from'] as Uint8List?,
                      (log['from_info'] as Map?) ?? person(log['from_id']),
                    ),
                    _sig(
                      'Yang Menerima',
                      log['sig_to'] as Uint8List?,
                      (log['to_info'] as Map?) ?? person(log['to_id']),
                    ),
                  ],
                ),
                pw.SizedBox(height: 12),
                pw.Text('B. PENGEMBALIAN BARANG', style: _b(11)),
                pw.SizedBox(height: 4),
                _returnBox(),
                pw.SizedBox(height: 6),
                pw.Row(
                  crossAxisAlignment: pw.CrossAxisAlignment.start,
                  children: [
                    _sig('Yang Menyerahkan', null, null),
                    pw.SizedBox(width: 12),
                    _sig('Yang Menerima', null, null),
                  ],
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
  return doc.save();
}

// ------------------------------------------------------------------ pieces

pw.TextStyle _b(double s) =>
    pw.TextStyle(fontSize: s, fontWeight: pw.FontWeight.bold);
pw.TextStyle _n(double s) => pw.TextStyle(fontSize: s);

pw.Widget _header(pw.ImageProvider a, pw.ImageProvider b) => pw.Column(
  children: [
    pw.Row(
      crossAxisAlignment: pw.CrossAxisAlignment.center,
      children: [
        pw.SizedBox(
          width: 62,
          height: 62,
          child: pw.Image(a, fit: pw.BoxFit.contain),
        ),
        pw.Expanded(
          child: pw.Column(
            children: [
              pw.Text(_unit1, style: _b(13), textAlign: pw.TextAlign.center),
              pw.Text(_unit2, style: _b(10), textAlign: pw.TextAlign.center),
              pw.SizedBox(height: 6),
              pw.Text(
                'BERITA ACARA SERAH TERIMA BARANG',
                style: _b(15),
                textAlign: pw.TextAlign.center,
              ),
            ],
          ),
        ),
        pw.SizedBox(
          width: 62,
          height: 62,
          child: pw.Image(b, fit: pw.BoxFit.contain),
        ),
      ],
    ),
    pw.SizedBox(height: 6),
    pw.Container(height: 2.2, color: PdfColors.black),
  ],
);

pw.Widget _check(bool on) => pw.Container(
  width: 10,
  height: 10,
  decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.9)),
  alignment: pw.Alignment.center,
  child: on ? pw.Text('X', style: _b(8)) : null,
);

/// label : value with a thin line under the value (blank = a line to write on).
pw.Widget _kv(String k, String v, {double w = 62, double size = 9.5}) =>
    pw.Padding(
      padding: const pw.EdgeInsets.only(bottom: 4),
      child: pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.SizedBox(
            width: w,
            child: pw.Text(k, style: _b(size)),
          ),
          pw.Text(': ', style: _n(size)),
          pw.Expanded(
            child: pw.Container(
              constraints: const pw.BoxConstraints(minHeight: 12),
              decoration: const pw.BoxDecoration(
                border: pw.Border(
                  bottom: pw.BorderSide(width: 0.4, color: PdfColors.grey700),
                ),
              ),
              child: pw.Text(v, style: _n(size)),
            ),
          ),
        ],
      ),
    );

pw.Widget _info(
  String number,
  String date,
  String note,
  String code,
  int copy,
) => pw.Row(
  crossAxisAlignment: pw.CrossAxisAlignment.start,
  children: [
    pw.Expanded(
      flex: 11,
      child: pw.Column(
        children: [
          _kv('No. Registrasi', number, w: 74),
          _kv('Tanggal / Jam', date, w: 74),
          _kv('Keperluan', note, w: 74),
        ],
      ),
    ),
    pw.SizedBox(width: 16),
    pw.Expanded(
      flex: 9,
      child: pw.Column(
        children: [
          _kv('Kode Verifikasi', code, w: 76),
          pw.Row(
            children: [
              pw.SizedBox(width: 76, child: pw.Text('Lembar', style: _b(9.5))),
              pw.Text(': ', style: _n(9.5)),
              _check(copy == 1),
              pw.SizedBox(width: 4),
              pw.Text('1 - Penyerah', style: _n(9.5)),
              pw.SizedBox(width: 8),
              _check(copy == 2),
              pw.SizedBox(width: 4),
              pw.Text('2 - Penerima', style: _n(9.5)),
            ],
          ),
        ],
      ),
    ),
  ],
);

pw.Widget _cell(
  String t, {
  bool bold = false,
  pw.Alignment al = pw.Alignment.centerLeft,
}) => pw.Container(
  alignment: al,
  padding: const pw.EdgeInsets.symmetric(horizontal: 4, vertical: 4),
  child: pw.Text(t, style: bold ? _b(9.5) : _n(9.5)),
);

pw.Widget _items(List<List<String>> rows) => pw.Column(
  children: [
    pw.Table(
      border: pw.TableBorder.all(width: 0.7),
      columnWidths: const {
        0: pw.FixedColumnWidth(24),
        1: pw.FlexColumnWidth(2.2),
        2: pw.FlexColumnWidth(2.8),
        3: pw.FixedColumnWidth(44),
        4: pw.FlexColumnWidth(2.2),
      },
      children: [
        pw.TableRow(
          repeat: true,
          decoration: const pw.BoxDecoration(color: PdfColors.grey200),
          children: [
            _cell('No', bold: true, al: pw.Alignment.center),
            _cell('Nama Barang', bold: true, al: pw.Alignment.center),
            _cell('Nomor Seri (SN)', bold: true, al: pw.Alignment.center),
            _cell('Jumlah', bold: true, al: pw.Alignment.center),
            _cell('Kelengkapan', bold: true, al: pw.Alignment.center),
          ],
        ),
        for (var i = 0; i < rows.length; i++)
          pw.TableRow(
            children: [
              _cell('${i + 1}', al: pw.Alignment.center),
              _cell(rows[i][0]),
              _cell(rows[i][1]),
              _cell(rows[i][2], al: pw.Alignment.center),
              _cell(rows[i][3]),
            ],
          ),
      ],
    ),
    pw.SizedBox(height: 3),
    pw.Text(
      '- akhir daftar -',
      style: pw.TextStyle(fontSize: 8, color: PdfColors.grey700),
    ),
  ],
);

/// Signature box. [sig] null = empty box to sign by pen; [p] null = blank lines.
pw.Widget _sig(String title, Uint8List? sig, Map? p) => pw.Expanded(
  child: pw.Container(
    decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.7)),
    child: pw.Column(
      crossAxisAlignment: pw.CrossAxisAlignment.stretch,
      children: [
        pw.Container(
          color: PdfColors.grey200,
          padding: const pw.EdgeInsets.symmetric(vertical: 4),
          alignment: pw.Alignment.center,
          child: pw.Text(title, style: _b(10)),
        ),
        pw.Container(
          height: 64,
          margin: const pw.EdgeInsets.fromLTRB(10, 4, 10, 0),
          decoration: const pw.BoxDecoration(
            border: pw.Border(bottom: pw.BorderSide(width: 0.9)),
          ),
          alignment: pw.Alignment.center,
          child: sig == null
              ? null
              : pw.Image(pw.MemoryImage(sig), fit: pw.BoxFit.contain),
        ),
        pw.Padding(
          padding: const pw.EdgeInsets.fromLTRB(10, 6, 10, 4),
          child: pw.Column(
            children: [
              _kv('Nama', '${p?['name'] ?? ''}', w: 38, size: 9),
              _kv('Pangkat', '${p?['pangkat'] ?? ''}', w: 38, size: 9),
              pw.Row(
                children: [
                  pw.Expanded(
                    flex: 11,
                    child: _kv('NRP', '${p?['nrp'] ?? ''}', w: 38, size: 9),
                  ),
                  pw.SizedBox(width: 8),
                  pw.Expanded(
                    flex: 9,
                    child: _kv('Telp', '${p?['phone'] ?? ''}', w: 26, size: 9),
                  ),
                ],
              ),
              _kv('Satuan', '${p?['satuan_kerja'] ?? ''}', w: 38, size: 9),
            ],
          ),
        ),
      ],
    ),
  ),
);

pw.Widget _returnBox() => pw.Container(
  padding: const pw.EdgeInsets.fromLTRB(8, 6, 8, 2),
  decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.7)),
  child: pw.Column(
    children: [
      pw.Row(
        crossAxisAlignment: pw.CrossAxisAlignment.end,
        children: [
          pw.Expanded(flex: 2, child: _kv('Tanggal Kembali', '', w: 74)),
          pw.SizedBox(width: 12),
          pw.Expanded(
            flex: 3,
            child: pw.Padding(
              padding: const pw.EdgeInsets.only(bottom: 4),
              child: pw.Row(
                children: [
                  pw.Text('Kondisi Barang : ', style: _b(9.5)),
                  _check(false),
                  pw.Text(' Baik   ', style: _n(9.5)),
                  _check(false),
                  pw.Text(' Rusak   ', style: _n(9.5)),
                  _check(false),
                  pw.Text(' Tidak Lengkap', style: _n(9.5)),
                ],
              ),
            ),
          ),
        ],
      ),
      _kv('Catatan', '', w: 74),
      _kv('', '', w: 74),
    ],
  ),
);

pw.Widget _footer(
  String id,
  String code,
  String printed,
  pw.Context ctx,
) => pw.Container(
  padding: const pw.EdgeInsets.only(top: 4),
  child: pw.Row(
    crossAxisAlignment: pw.CrossAxisAlignment.center,
    children: [
      pw.Container(
        width: 42,
        height: 42,
        padding: const pw.EdgeInsets.all(2),
        decoration: pw.BoxDecoration(border: pw.Border.all(width: 0.7)),
        child: pw.BarcodeWidget(
          barcode: Barcode.qrCode(),
          data: 'REDLINE|$id|$code',
          drawText: false,
        ),
      ),
      pw.SizedBox(width: 8),
      pw.Expanded(
        child: pw.Column(
          crossAxisAlignment: pw.CrossAxisAlignment.start,
          children: [
            pw.Text(
              'Dokumen ini dicetak dari aplikasi REDLINE. Kode Verifikasi harus sesuai dengan data pada aplikasi.',
              style: pw.TextStyle(
                fontSize: 7.5,
                fontStyle: pw.FontStyle.italic,
                color: PdfColors.grey800,
              ),
            ),
            pw.Text(
              'Kode Verifikasi: $code     Halaman ${ctx.pageNumber}/${ctx.pagesCount}',
              style: _b(8),
            ),
          ],
        ),
      ),
      pw.Text('Dicetak : $printed', style: _b(8.5)),
    ],
  ),
);
