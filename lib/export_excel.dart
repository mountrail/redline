import 'dart:io';
import 'dart:typed_data';

import 'package:excel/excel.dart';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';

import 'data.dart';
import 'lang.dart';

String _two(int n) => n.toString().padLeft(2, '0');

String _dt(dynamic ms) {
  if (ms == null) return '';
  final d = DateTime.fromMillisecondsSinceEpoch((ms as num).toInt());
  return '${d.year}-${_two(d.month)}-${_two(d.day)} ${_two(d.hour)}:${_two(d.minute)}';
}

String _no(Map l) => l['log_number'] == null
    ? 'MENUNGGU'
    : l['log_number'].toString().padLeft(3, '0');

String _p(String? id, String f) {
  final p = id == null ? null : Db.people.get(id);
  return p == null ? (id == null ? '' : '(dihapus)') : '${p[f] ?? ''}';
}

void _sheet(
  Excel ex,
  String name,
  List<String> head,
  List<List<Object?>> rows,
) {
  final s = ex[name];
  s.appendRow([for (final h in head) TextCellValue(h)]);
  for (final r in rows) {
    s.appendRow([
      for (final v in r)
        v is int ? IntCellValue(v) : TextCellValue(v == null ? '' : '$v'),
    ]);
  }
}

/// Whole database as one .xlsx (no photos, no signature images) and opens the
/// share sheet (save to Files / Drive, send by WhatsApp, ...).
Future<void> exportExcel(BuildContext context) async {
  final messenger = ScaffoldMessenger.of(context);
  if (!Db.isAdmin) {
    messenger.showSnackBar(SnackBar(content: Text(tr('Admin only'))));
    return;
  }
  try {
    final ex = Excel.createExcel();
    final logs = Db.logs.toMap().entries.toList()
      ..sort(
        (a, b) => ((a.value['date'] as num?) ?? 0).compareTo(
          (b.value['date'] as num?) ?? 0,
        ),
      );

    _sheet(
      ex,
      'BUKU LOG',
      [
        'No Log',
        'Tanggal Keluar',
        'Keperluan',
        'Diserahkan Oleh',
        'NRP',
        'Diterima Oleh',
        'NRP',
        'Status',
        'Tanggal Kembali',
        'Dikembalikan Oleh',
        'Diterima Kembali Oleh',
        'Ditandatangani',
        'Waktu TTD',
        'Kode Verifikasi',
        'Kode Cocok',
        'ID',
      ],
      [
        for (final e in logs)
          [
            _no(e.value),
            _dt(e.value['date']),
            e.value['note'],
            _p(e.value['from_id'], 'name'),
            _p(e.value['from_id'], 'nrp'),
            _p(e.value['to_id'], 'name'),
            _p(e.value['to_id'], 'nrp'),
            e.value['back_from_id'] == null ? 'TERBUKA' : 'DITUTUP',
            _dt(e.value['back_date']),
            _p(e.value['back_from_id'], 'name'),
            _p(e.value['back_to_id'], 'name'),
            e.value['sig_at'] == null ? 'TIDAK' : 'YA',
            _dt(e.value['sig_at']),
            e.value['seal'] ?? '',
            e.value['seal'] == null
                ? ''
                : (Db.seal(e.key as String, e.value) == e.value['seal']
                      ? 'YA'
                      : 'TIDAK (DATA BERUBAH)'),
            e.key,
          ],
      ],
    );

    _sheet(
      ex,
      'RINCIAN LOG',
      ['No Log', 'Barang', 'Nomor Seri', 'Kelengkapan (per jenis barang)'],
      [
        for (final e in logs)
          for (final l in Db.logLines(e.value))
            for (var i = 0; i < Db.lineSns(l).length; i++)
              [
                _no(e.value),
                Db.lineName(l),
                Db.lineSns(l)[i],
                i == 0
                    ? (l['acc'] as Map).entries
                          .map((a) => '${a.key} x${a.value}')
                          .join(', ')
                    : '',
              ],
      ],
    );

    final types = Db.types.toMap().entries.toList()
      ..sort(
        (a, b) => '${a.value['name']}'.toLowerCase().compareTo(
          '${b.value['name']}'.toLowerCase(),
        ),
      );
    final unitRows = <List<Object?>>[];
    final typeRows = <List<Object?>>[];
    for (final t in types) {
      final us =
          Db.units
              .toMap()
              .entries
              .where((u) => u.value['type_id'] == t.key)
              .toList()
            ..sort((a, b) => Db.cmpUnit(a.value, b.value));
      for (final u in us) {
        unitRows.add([
          t.value['name'],
          u.value['sn'] ?? '',
          u.value['no'] ?? '',
          u.value['status'] == 'OUT' ? 'KELUAR' : 'DI GUDANG',
          u.value['status'] == 'OUT' ? _p(u.value['holder_id'], 'name') : '',
        ]);
      }
      typeRows.add([
        t.value['name'],
        List<String>.from(t.value['accessories'] ?? const []).join(', '),
        us.length,
        us.where((u) => u.value['status'] != 'OUT').length,
      ]);
    }
    _sheet(ex, 'UNIT', [
      'Barang',
      'Nomor Seri',
      'No Urut',
      'Status',
      'Dipegang Oleh',
    ], unitRows);
    _sheet(ex, 'BARANG', [
      'Nama Barang',
      'Kelengkapan',
      'Total Unit',
      'Di Gudang',
    ], typeRows);

    final people = Db.people.toMap().entries.toList()
      ..sort(
        (a, b) => '${a.value['name']}'.toLowerCase().compareTo(
          '${b.value['name']}'.toLowerCase(),
        ),
      );
    _sheet(
      ex,
      'PERSONEL',
      ['Nama', 'Pangkat', 'Leting', 'NRP', 'Satuan Kerja', 'Telepon'],
      [
        for (final e in people)
          [
            e.value['name'],
            e.value['pangkat'],
            e.value['leting_id'] == null
                ? ''
                : Db.optionName(e.value['leting_id']),
            e.value['nrp'],
            e.value['satuan_kerja'],
            e.value['phone'],
          ],
      ],
    );

    ex.delete('Sheet1');
    final bytes = ex.encode();
    if (bytes == null) throw 'Excel encode failed';
    final d = DateTime.now();
    final name =
        'REDLINE_${d.year}${_two(d.month)}${_two(d.day)}_${_two(d.hour)}${_two(d.minute)}.xlsx';
    final file = File('${(await getTemporaryDirectory()).path}/$name');
    await file.writeAsBytes(Uint8List.fromList(bytes), flush: true);
    await Share.shareXFiles([XFile(file.path)], subject: name);
  } catch (e) {
    messenger.showSnackBar(SnackBar(content: Text('$e')));
  }
}
