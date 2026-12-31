import 'dart:math';
import 'dart:typed_data';
import 'dart:convert';

import 'package:crypto/crypto.dart';

import 'package:flutter/foundation.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'lang.dart';

/// Local storage + logistics logic. Records are plain maps.
///
///  people : name, nrp, satuan_kerja (unit), phone, photo (jpeg bytes)
///  types  : name, accessories [String]            e.g. HT -> Clipper, Battery
///  units  : type_id, sn (nullable), no, status (IN_STORE/OUT), holder_id
///           one row per physical unit; no = per-type number, shown as #no while sn is null
///  logs   : log_number, date, note, from_id, to_id, unit_ids,
///           lines [{type_id, type_name, unit_ids, sns, acc {name: qty}}],
///           back_date, back_from_id, back_to_id
///           (old logs have a single top-level `acc` instead of `lines`)
class Db {
  static bool isAdmin = false;
  static late Box<Map> people, types, units, logs, options;
  static late Box meta, pending, clash;

  static Future<void> init() async {
    await Hive.initFlutter();
    people = await Hive.openBox<Map>('personel');
    types = await Hive.openBox<Map>('item_types');
    units = await Hive.openBox<Map>('item_units');
    logs = await Hive.openBox<Map>('log_book');
    options = await Hive.openBox<Map>('options');
    meta = await Hive.openBox('meta');
    pending = await Hive.openBox(
      'sync_pending',
    ); // key -> {at} edited, or {del, rev, at} deleted
    clash = await Hive.openBox('sync_clash'); // unresolved data conflicts
    if (meta.get('device') == null) await meta.put('device', _id());
  }

  static final _rng = Random();
  static String _id([int? t]) =>
      '${t ?? DateTime.now().microsecondsSinceEpoch}${_rng.nextInt(0x10000).toRadixString(36).padLeft(4, '0')}';
  static String? _n(String? s) =>
      (s == null || s.trim().isEmpty) ? null : s.trim();
  static int now() => DateTime.now().millisecondsSinceEpoch;
  static String get device => meta.get('device') as String;

  static Listenable watch(List<Box> boxes) =>
      Listenable.merge([for (final b in boxes) b.listenable()]);

  /// Save + mark as changed. `rev` (last version agreed with Firestore) is kept.
  static Future<void> stamp(Box<Map> b, String id, Map v) async {
    final key = '${b.name}/$id', rev = b.get(id)?['rev'];
    await b.put(id, {...v, if (rev != null) 'rev': rev, 'upd': now()});
    await pending.put(key, {'at': now()});
    if ((clash.get(key) as Map?)?['kind'] == 'duplicate')
      await clash.delete(key);
  }

  /// Delete + remember it for sync. rev -1 = never agreed with Firestore.
  static Future<void> erase(Box<Map> b, String id) async {
    final rev = b.get(id)?['rev'];
    await b.delete(id);
    await pending.put('${b.name}/$id', {
      'del': true,
      'rev': rev ?? -1,
      'at': now(),
    });
    await clash.delete('${b.name}/$id');
  }

  /// Unit status is derived (never synced): OUT while an open log holds it.
  static Future<void> recomputeUnits() async {
    final open = <String, Map>{};
    for (final l in logs.values) {
      if (l['back_from_id'] != null) continue;
      for (final u in (l['unit_ids'] as List? ?? const [])) {
        final cur = open[u as String];
        if (cur == null ||
            ((l['date'] as num?) ?? 0) > ((cur['date'] as num?) ?? 0))
          open[u] = l;
      }
    }
    for (final e in units.toMap().entries) {
      final l = open[e.key],
          want = l == null ? 'IN_STORE' : 'OUT',
          holder = l?['to_id'];
      if (e.value['status'] != want || e.value['holder_id'] != holder) {
        await units.put(e.key, {
          ...e.value,
          'status': want,
          'holder_id': holder,
        });
      }
    }
  }

  static String name(String? id) =>
      id == null ? '-' : (people.get(id)?['name'] ?? tr('(deleted)'));

  // ------------------------------------------------------------ people

  static Future<String> savePerson({
    String? id,
    required String name,
    String? rank,
    String? nrp,
    String? letingId,
    String? unit,
    String? phone,
    Uint8List? photo,
  }) async {
    if (name.trim().isEmpty) throw tr('Name is required');
    final cleanNrp = _n(nrp);
    if (cleanNrp != null &&
        people.toMap().entries.any(
          (e) => e.key != id && e.value['nrp'] == cleanNrp,
        )) {
      throw tr('NRP is already registered');
    }
    id ??= _id();
    await stamp(people, id, {
      'name': name.trim(),
      'pangkat': _n(rank),
      'nrp': cleanNrp,
      'leting_id': letingId,
      'satuan_kerja': _n(unit),
      'phone': _n(phone),
      'photo': photo,
    });
    return id;
  }

  /// Number of logs that mention this person.
  static int personRefs(String id) => logs.values
      .where(
        (l) =>
            l['from_id'] == id ||
            l['to_id'] == id ||
            l['back_from_id'] == id ||
            l['back_to_id'] == id,
      )
      .length;

  static Future<void> deletePerson(String id) => erase(people, id);
  // ------------------------------------------------------- option lists (leting)
  static List<MapEntry<dynamic, Map>> optionsOf(String kind) =>
      options.toMap().entries.where((e) => e.value['kind'] == kind).toList()
        ..sort(
          (a, b) => '${a.value['name']}'.toLowerCase().compareTo(
            '${b.value['name']}'.toLowerCase(),
          ),
        );

  static String optionName(String? id) => id == null
      ? '-'
      : (options.get(id)?['name'] ?? tr('(deleted)')).toString();

  static int optionRefs(String id) =>
      people.values.where((p) => p['leting_id'] == id).length;

  static Future<String> saveOption(
    String kind,
    String name, {
    String? id,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw tr('Name is required');
    if (id != null && !isAdmin) throw tr('Only the admin can edit lists.');
    final dup = options.toMap().entries.any(
      (e) =>
          e.key != id &&
          e.value['kind'] == kind &&
          '${e.value['name']}'.toLowerCase() == n.toLowerCase(),
    );
    if (dup) throw '"$n" ${tr('already exists')}';
    id ??= _id();
    await stamp(options, id, {'kind': kind, 'name': n});
    return id;
  }

  static Future<void> deleteOption(String id) async {
    if (!isAdmin) throw tr('Only the admin can edit lists.');
    final n = optionRefs(id);
    if (n > 0)
      throw tr('Still used by {} person(s). Change them first.')
          .replaceFirst('{}', '$n');
    await erase(options, id);
  }
  // ------------------------------------------------------------- items

  static List<String> _cleanAcc(List<String> accessories) {
    final out = <String>[];
    final seen = <String>{};
    for (final a in accessories) {
      final t = a.trim();
      if (t.isEmpty) continue;
      if (!seen.add(t.toLowerCase()))
        throw '${tr('Duplicate additional item')}: $t';
      out.add(t);
    }
    return out;
  }

  /// Creates a type, or updates it when [id] is given.
  static Future<String> saveType(
    String name,
    List<String> accessories, {
    String? id,
  }) async {
    final n = name.trim();
    if (n.isEmpty) throw tr('Item name is required');
    final dup = types.toMap().entries.any(
      (e) =>
          e.key != id &&
          e.value['name'].toString().toLowerCase() == n.toLowerCase(),
    );
    if (dup) throw '"$n" ${tr('already exists')}';
    final acc = _cleanAcc(accessories);
    id ??= _id();
    await stamp(types, id, {'name': n, 'accessories': acc});
    return id;
  }

  static Future<void> setAccessories(String typeId, List<String> acc) async {
    await saveType(types.get(typeId)!['name'], acc, id: typeId);
  }

  /// Deletes the type and all its serial numbers. Refuses while any is out.
  static Future<void> deleteType(String id) async {
    final mine = units
        .toMap()
        .entries
        .where((e) => e.value['type_id'] == id)
        .toList();
    if (mine.any((e) => e.value['status'] == 'OUT')) {
      throw tr(
        'Some units of this item are still out. Close their logs first.',
      );
    }
    for (final e in mine) {
      await erase(units, e.key as String);
    }
    await erase(types, id);
  }

  /// Shown name of a unit: its serial number, or #no when it has none.
  static String label(Map u) => (u['sn'] as String?) ?? '#${u['no']}';

  /// Serial-numbered units first (A-Z), then #1, #2, ...
  static int cmpUnit(Map a, Map b) {
    final x = a['sn'] as String?, y = b['sn'] as String?;
    if (x == null && y == null) {
      return ((a['no'] as int?) ?? 0).compareTo((b['no'] as int?) ?? 0);
    }
    if (x == null) return 1;
    if (y == null) return -1;
    return x.compareTo(y);
  }

  static int _nextNo(String typeId) =>
      units.values
          .where((u) => u['type_id'] == typeId)
          .fold<int>(0, (m, u) => max(m, (u['no'] as int?) ?? 0)) +
      1;

  /// Adds units with the given serial numbers, plus [blank] units that have
  /// none yet (they show as #1, #2, ... and can get a serial number later).
  static Future<void> addUnits(
    String typeId,
    List<String> sns, {
    int blank = 0,
  }) async {
    final clean = {
      for (final s in sns)
        if (s.trim().isNotEmpty) s.trim(),
    };
    if (clean.isEmpty && blank < 1) {
      throw tr('Enter a serial number or a quantity');
    }
    final have = units.values
        .where((u) => u['type_id'] == typeId && u['sn'] != null)
        .map((u) => u['sn'].toString().toLowerCase())
        .toSet();
    final dup = clean.where((s) => have.contains(s.toLowerCase()));
    if (dup.isNotEmpty) throw '${tr('Already exists')}: ${dup.join(', ')}';
    var no = _nextNo(typeId) - 1;
    var seed = DateTime.now().microsecondsSinceEpoch;
    for (final sn in [...clean, for (var i = 0; i < blank; i++) null]) {
      await stamp(units, _id(seed++), {
        'type_id': typeId,
        'sn': sn,
        'no': ++no,
        'status': 'IN_STORE',
      });
    }
  }

  /// Empty [sn] clears the serial number (the unit falls back to #no).
  static Future<void> updateUnit(String id, String sn) async {
    final s = _n(sn);
    final u = units.get(id)!;
    if (s != null &&
        units.toMap().entries.any(
          (e) =>
              e.key != id &&
              e.value['type_id'] == u['type_id'] &&
              e.value['sn']?.toString().toLowerCase() == s.toLowerCase(),
        )) {
      throw '${tr('Already exists')}: $s';
    }
    await stamp(units, id, {
      ...u,
      'sn': s,
      'no': u['no'] ?? _nextNo(u['type_id']),
    });
  }

  static Future<void> deleteUnit(String id) async {
    if (units.get(id)?['status'] == 'OUT') {
      throw tr('This unit is out. Close its log first.');
    }
    await erase(units, id);
  }

  /// Units of [typeId] currently in store, sorted by serial number.
  static List<MapEntry<dynamic, Map>> freeUnits(
    String typeId, {
    Set<String> exclude = const {},
  }) {
    return units
        .toMap()
        .entries
        .where(
          (e) =>
              e.value['type_id'] == typeId &&
              e.value['status'] != 'OUT' &&
              !exclude.contains(e.key),
        )
        .toList()
      ..sort((a, b) => cmpUnit(a.value, b.value));
  }

  /// "HT (2)  SN: ht001, ht002" — one line per item type.
  static List<String> lines(List unitIds) {
    final groups = <String, List<String>>{};
    for (final u in unitIds) {
      final m = units.get(u);
      if (m != null) (groups[m['type_id']] ??= []).add(label(m));
    }
    return [
      for (final e in groups.entries)
        '${types.get(e.key)?['name'] ?? '?'} (${e.value.length})  SN: ${e.value.join(', ')}',
    ];
  }

  // -------------------------------------------------------------- logs

  /// Normalised item lines of a log: {type_id, type_name, unit_ids, sns, acc}.
  /// Old logs (no `lines`) are rebuilt from their units, without additionals.
  static List<Map> logLines(Map log) {
    final raw = log['lines'] as List?;
    if (raw != null) {
      return [
        for (final l in raw)
          {
            'type_id': l['type_id'],
            'type_name': l['type_name'],
            'unit_ids': List<String>.from(l['unit_ids'] ?? const []),
            'sns': List<String>.from(l['sns'] ?? const []),
            'acc': Map<String, int>.from(l['acc'] ?? const {}),
          },
      ];
    }
    final groups = <String, List<String>>{};
    for (final u in (log['unit_ids'] as List? ?? const [])) {
      final m = units.get(u);
      if (m != null) (groups[m['type_id']] ??= []).add(u);
    }
    return [
      for (final e in groups.entries)
        {
          'type_id': e.key,
          'type_name': types.get(e.key)?['name'],
          'unit_ids': e.value,
          'sns': [for (final u in e.value) label(units.get(u)!)],
          'acc': <String, int>{},
        },
    ];
  }

  static String lineName(Map l) =>
      (types.get(l['type_id'])?['name'] ?? l['type_name'] ?? '?').toString();

  /// Serial numbers of a line: live value if the unit exists, else snapshot.
  static List<String> lineSns(Map l) {
    final ids = l['unit_ids'] as List;
    final snap = l['sns'] as List;
    return [
      for (var i = 0; i < ids.length; i++)
        units.get(ids[i]) != null
            ? label(units.get(ids[i])!)
            : '${i < snap.length ? snap[i] : '?'}',
    ];
  }

  /// Short tamper-evidence code over what was signed (printed on the nota).
  static String seal(String id, Map log) {
    final b = StringBuffer(
      '$id|${log['date']}|${log['note']}|${log['from_id']}|${log['to_id']}',
    );
    for (final l in logLines(log)) {
      final acc =
          (l['acc'] as Map).entries.map((e) => '${e.key}=${e.value}').toList()
            ..sort();
      final sns = List<String>.from(l['sns'])..sort();
      b.write('|${l['type_id']}:${sns.join(',')}:${acc.join(',')}');
    }
    final h = sha256
        .convert(utf8.encode(b.toString()))
        .toString()
        .toUpperCase();
    return '${h.substring(0, 4)}-${h.substring(4, 8)}-${h.substring(8, 12)}';
  }

  static bool sealOk(String id) {
    final l = logs.get(id);
    return l == null || l['seal'] == null || seal(id, l) == l['seal'];
  }

  /// [lines]: [{type_id, unit_ids: List<String>, acc: Map<String,int>}]
  static Future<void> openLog({
    required String note,
    required String fromId,
    required String toId,
    required List<Map<String, dynamic>> lines,
    Uint8List? sigFrom,
    Uint8List? sigTo,
  }) async {
    final all = [for (final l in lines) ...(l['unit_ids'] as List<String>)];
    for (final u in all) {
      if (units.get(u)?['status'] != 'IN_STORE') {
        throw tr('A selected unit is not in store');
      }
    }
    final stored = [
      for (final l in lines)
        {
          'type_id': l['type_id'],
          'type_name': types.get(l['type_id'])?['name'],
          'unit_ids': l['unit_ids'],
          'sns': [
            for (final u in l['unit_ids'] as List<String>) label(units.get(u)!),
          ],
          'acc': l['acc'],
        },
    ];
    final id = _id();
    final rec = <String, dynamic>{
      'log_number': null, // Firestore assigns the next number on first sync
      'date': now(),
      'note': note,
      'from_id': fromId,
      'to_id': toId,
      'unit_ids': all,
      'lines': stored,
    };
    Map snap(String pid) {
      final p = people.get(pid);
      return {
        for (final k in ['name', 'pangkat', 'nrp', 'satuan_kerja', 'phone'])
          k: p?[k],
      };
    }

    rec['from_info'] = snap(fromId); // who they were when they signed
    rec['to_info'] = snap(toId);
    if (sigFrom != null && sigTo != null) {
      rec['sig_from'] = sigFrom;
      rec['sig_to'] = sigTo;
      rec['sig_at'] = now();
      rec['seal'] = seal(id, rec);
    }
    await stamp(logs, id, rec);
    await recomputeUnits();
  }

  static Future<void> closeLog(String id, String fromId, String toId) async {
    final log = logs.get(id)!;
    await stamp(logs, id, {
      ...log,
      'back_date': DateTime.now().millisecondsSinceEpoch,
      'back_from_id': fromId,
      'back_to_id': toId,
    });
    for (final u in log['unit_ids']) {
      final unit = units.get(u);
      if (unit != null)
        await units.put(u, {...unit, 'status': 'IN_STORE', 'holder_id': null});
    }
  }

  /// Edits the note and the people of a log (return people only if closed).
  static Future<void> updateLog(
    String id, {
    required String note,
    required String fromId,
    required String toId,
    String? backFromId,
    String? backToId,
  }) async {
    if (note.trim().isEmpty) throw tr('Description is required');
    final log = logs.get(id)!;
    final closed = log['back_from_id'] != null;
    if (log['sig_at'] != null &&
        (note.trim() != log['note'] ||
            fromId != log['from_id'] ||
            toId != log['to_id'])) {
      throw tr(
        'This log is signed. Description and handover people cannot be changed.',
      );
    }
    await stamp(logs, id, {
      ...log,
      'note': note.trim(),
      'from_id': fromId,
      'to_id': toId,
      if (closed) 'back_from_id': backFromId ?? log['back_from_id'],
      if (closed) 'back_to_id': backToId ?? log['back_to_id'],
    });
    await recomputeUnits();
  }

  /// Deletes a log. An open log first puts its units back in store.
  static Future<void> deleteLog(String id) async {
    if (!isAdmin) throw tr('Only the admin can delete logs.');
    final log = logs.get(id);
    if (log == null) return;
    await erase(logs, id);
    await recomputeUnits();
  }
}
