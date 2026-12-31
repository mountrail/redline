import 'dart:typed_data';

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'data.dart';
import 'lang.dart';
import 'theme.dart';

const _skip = {'upd', 'sv', 'deleted', 'rev', 'dev', 'status', 'holder_id'};
const _who = {'from_id', 'to_id', 'back_from_id', 'back_to_id'};
const _kinds = {
  'both_edited': 'SAME RECORD EDITED ON 2 DEVICES',
  'edit_vs_delete': 'EDITED HERE, DELETED ON ANOTHER DEVICE',
  'delete_vs_edit': 'DELETED HERE, EDITED ON ANOTHER DEVICE',
  'duplicate': 'ALREADY EXISTS ON ANOTHER DEVICE (SAME NRP / NAME / SN)',
};

String _canon(dynamic v) {
  if (v is Uint8List)
    return 'b${v.length}:${v.fold<int>(0, (h, x) => (h * 31 + x) & 0x7fffffff)}';
  if (v is Map) {
    final k = v.keys.map((e) => '$e').toList()..sort();
    return '{${k.map((x) => '$x:${_canon(v[x])}').join(',')}}';
  }
  if (v is List) return '[${v.map(_canon).join(',')}]';
  return '$v';
}

String _num(Map m) => m['log_number'] == null
    ? tr('PENDING')
    : m['log_number'].toString().padLeft(3, '0');
String _d(dynamic ms) => ms == null
    ? '-'
    : DateTime.fromMillisecondsSinceEpoch((ms as num).toInt())
          .toString()
          .substring(0, 16);

// ============================================================ stored clashes

/// A record changed on two devices (or deleted on one), or a duplicate NRP /
/// name / SN. Both versions are kept until the user decides.
class Clash {
  static Box<Map> box(String key) => [
    Db.people,
    Db.types,
    Db.units,
    Db.options,
    Db.logs,
  ].firstWhere((b) => b.name == key.split('/').first);
  static String id(String key) => key.substring(key.indexOf('/') + 1);

  /// Same content apart from bookkeeping fields -> not a real conflict.
  static bool same(Map a, Map b) {
    Map s(Map m) => {
      for (final e in m.entries)
        if (e.value != null && !_skip.contains(e.key)) e.key: e.value,
    };
    return _canon(s(a)) == _canon(s(b));
  }

  static Future<void> open(
    String key,
    String kind,
    Map? local,
    Map? remote,
    int ru, {
    String? owner,
  }) => Db.clash.put(key, {
    'kind': kind,
    'local': local,
    'remote': remote,
    'ru': ru,
    if (owner != null) 'owner': owner,
  });

  /// Our version wins: it is written as remote rev + 1 on the next sync.
  static Future<void> keepLocal(String key) async {
    final c = Db.clash.get(key) as Map,
        b = box(key),
        i = id(key),
        ru = c['ru'] as int;
    final cur = b.get(i);
    if (cur == null) {
      await Db.pending.put(key, {'del': true, 'rev': ru, 'at': Db.now()});
    } else {
      await b.put(i, {...cur, 'rev': ru});
      await Db.pending.put(key, {'at': Db.now()});
    }
    await Db.clash.delete(key);
  }

  /// The remote version wins (a remote delete deletes it here).
  static Future<void> keepRemote(String key) async {
    final c = Db.clash.get(key) as Map, b = box(key), i = id(key);
    final r = c['remote'] as Map?;
    if (r == null) {
      await b.delete(i);
    } else {
      await b.put(i, {...Map<String, dynamic>.from(r), 'rev': c['ru']});
    }
    await Db.pending.delete(key);
    await Db.clash.delete(key);
    await Db.recomputeUnits();
  }

  /// Person / item name only: fill empty fields from the other side, union additional items.
  static Future<void> merge(String key) async {
    final c = Db.clash.get(key) as Map, b = box(key), i = id(key);
    final l = Map<dynamic, dynamic>.from((b.get(i) ?? c['local']) as Map),
        r = c['remote'] as Map;
    for (final e in r.entries) {
      if (_skip.contains(e.key)) continue;
      final lv = l[e.key];
      if (e.key == 'accessories' && lv is List) {
        final seen = lv.map((x) => '$x'.toLowerCase()).toSet();
        l[e.key] = [
          ...lv,
          for (final x in e.value as List)
            if (seen.add('$x'.toLowerCase())) x,
        ];
      } else if (lv == null || (lv is String && lv.isEmpty)) {
        l[e.key] = e.value;
      }
    }
    await b.put(i, {...l, 'rev': c['ru']});
    await Db.pending.put(key, {'at': Db.now()});
    await Db.clash.delete(key);
  }

  /// Duplicate: our record is the same real thing as the existing one. Logs and
  /// units that pointed at ours are re-pointed, ours is deleted. Returns an error text.
  static Future<String?> mergeInto(String key) async {
    final c = Db.clash.get(key) as Map,
        b = box(key),
        from = id(key),
        into = c['owner'] as String;
    final target = b.get(into);
    if (target == null)
      return tr('Target not downloaded yet. Sync again first.');
    dynamic sw(dynamic v) => v == from ? into : v;
    List ids(dynamic raw) =>
        <dynamic>{for (final u in (raw as List? ?? const [])) sw(u)}.toList();

    if (b == Db.types) {
      final acc = List<String>.from(target['accessories'] ?? const []);
      final seen = acc.map((a) => a.toLowerCase()).toSet();
      final add = [
        for (final a in List<String>.from(
          b.get(from)?['accessories'] ?? const [],
        ))
          if (seen.add(a.toLowerCase())) a,
      ];
      if (add.isNotEmpty)
        await Db.stamp(b, into, {
          ...target,
          'accessories': [...acc, ...add],
        });
      for (final e in Db.units.toMap().entries) {
        if (e.value['type_id'] == from)
          await Db.stamp(Db.units, e.key as String, {
            ...e.value,
            'type_id': into,
          });
      }
    }
    if (b == Db.options) {
      for (final e in Db.people.toMap().entries) {
        if (e.value['leting_id'] == from) {
          await Db.stamp(Db.people, e.key as String, {
            ...e.value,
            'leting_id': into,
          });
        }
      }
    }
    for (final e in Db.logs.toMap().entries) {
      final l = Map<dynamic, dynamic>.from(e.value),
          n = Map<dynamic, dynamic>.from(e.value);
      if (b == Db.people) {
        for (final k in _who) {
          if (l[k] != null) n[k] = sw(l[k]);
        }
      }
      if (b == Db.units) n['unit_ids'] = ids(l['unit_ids']);
      if (l['lines'] != null && b != Db.people) {
        n['lines'] = [
          for (final ln in l['lines'] as List)
            {
              ...Map.from(ln),
              if (b == Db.types) 'type_id': sw(ln['type_id']),
              if (b == Db.units) 'unit_ids': ids(ln['unit_ids']),
            },
        ];
      }
      if (_canon(n) != _canon(l)) await Db.stamp(Db.logs, e.key as String, n);
    }
    await Db.erase(b, from);
    await Db.clash.delete(key);
    await Db.recomputeUnits();
    return null;
  }
}

// ======================================== same unit in two overlapping logs

class Overlap {
  Overlap(this.a, this.b);
  final String a, b; // log ids, [a] is the older log
  final units = <String>{};
}

int _start(Map m) => (m['date'] as num?)?.toInt() ?? 0;
int _end(Map m) => m['back_from_id'] == null
    ? (1 << 62)
    : ((m['back_date'] as num?)?.toInt() ?? (1 << 62));
bool _okPair(MapEntry x, MapEntry y) =>
    List.from(x.value['ok_with'] ?? const []).contains(y.key) ||
    List.from(y.value['ok_with'] ?? const []).contains(x.key);

List<Overlap> findOverlaps() {
  final byUnit = <String, List<MapEntry<dynamic, Map>>>{};
  for (final e in Db.logs.toMap().entries) {
    for (final u in (e.value['unit_ids'] as List? ?? const [])) {
      (byUnit[u as String] ??= []).add(e);
    }
  }
  final out = <String, Overlap>{};
  for (final en in byUnit.entries) {
    final l = en.value;
    for (var i = 0; i < l.length; i++) {
      for (var j = i + 1; j < l.length; j++) {
        final x = l[i], y = l[j];
        if (!(_start(x.value) < _end(y.value) &&
                _start(y.value) < _end(x.value)) ||
            _okPair(x, y))
          continue;
        final older = _start(x.value) <= _start(y.value);
        final a = older ? x : y, b = older ? y : x;
        (out['${a.key}|${b.key}'] ??= Overlap(
          a.key as String,
          b.key as String,
        )).units.add(en.key);
      }
    }
  }
  return out.values.toList();
}

int conflictCount() => Db.clash.length + findOverlaps().length;

/// Removes [drop] units from a log; a log left with no unit is deleted.
Future<void> _dropUnits(String logId, Set<String> drop) async {
  final log = Db.logs.get(logId);
  if (log == null) return;
  final ids = [
    for (final u in (log['unit_ids'] as List? ?? const []))
      if (!drop.contains(u)) u as String,
  ];
  if (ids.isEmpty) return Db.erase(Db.logs, logId);
  final next = Map<dynamic, dynamic>.from(log)..['unit_ids'] = ids;
  if (log['lines'] != null) {
    final out = <Map>[];
    for (final l in Db.logLines(log)) {
      final uids = l['unit_ids'] as List<String>,
          sns = l['sns'] as List<String>;
      final keep = [
        for (var i = 0; i < uids.length; i++)
          if (!drop.contains(uids[i])) i,
      ];
      if (keep.isEmpty) continue;
      out.add({
        ...l,
        'unit_ids': [for (final i in keep) uids[i]],
        'sns': [for (final i in keep) i < sns.length ? sns[i] : '?'],
      });
    }
    next['lines'] = out;
  }
  await Db.stamp(Db.logs, logId, next);
}

Future<void> _keepBoth(String a, String b) async {
  for (final (x, y) in [(a, b), (b, a)]) {
    final l = Db.logs.get(x);
    if (l == null) continue;
    final ok = <String>{...List<String>.from(l['ok_with'] ?? const []), y};
    await Db.stamp(Db.logs, x, {...l, 'ok_with': ok.toList()});
  }
}

// ==================================================================== UI

Future<void> _ask(
  BuildContext c,
  String text,
  Future<String?> Function() run,
) async {
  final yes = await showDialog<bool>(
    context: c,
    builder: (d) => AlertDialog(
      content: Text(text),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(d, false),
          child: Text(tr('CANCEL')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(d, true),
          child: Text(tr('CONFIRM')),
        ),
      ],
    ),
  );
  if (yes != true) return;
  String? err;
  try {
    err = await run();
  } catch (e) {
    err = '$e';
  }
  if (err != null && c.mounted)
    ScaffoldMessenger.of(c).showSnackBar(SnackBar(content: Text(err)));
}

String _show(String k, dynamic v) {
  if (v == null) return '-';
  if (v is Uint8List) return '[${(v.length / 1024).round()} KB]';
  if (_who.contains(k)) return Db.name(v as String?);
  if (k == 'type_id') return '${Db.types.get(v)?['name'] ?? v}';
  final s = '$v';
  return s.length > 80 ? '${s.substring(0, 80)}...' : s;
}

String _title(String key, Map? m) {
  if (m == null) return Clash.id(key);
  if (key.startsWith('${Db.logs.name}/')) return 'LOG ${_num(m)}';
  if (key.startsWith('${Db.units.name}/'))
    return '${Db.types.get(m['type_id'])?['name'] ?? '?'} ${Db.label(m)}';
  return '${m['name'] ?? '?'}';
}

Widget _box(List<Widget> kids) => Container(
  width: double.infinity,
  padding: const EdgeInsets.all(10),
  margin: const EdgeInsets.only(top: 8),
  decoration: BoxDecoration(border: Border.all(color: kDim)),
  child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: kids),
);

Widget _side(String label, Map? m, List<String> keys) => _box([
  Text(tr(label), style: kBold),
  if (m == null) Text(tr('(deleted)'), style: kLabel),
  if (m != null)
    for (final k in keys) Text('$k: ${_show(k, m[k])}', style: kLabel),
]);

Widget _clashCard(BuildContext c, String key) {
  final e = Db.clash.get(key) as Map?;
  if (e == null) return const SizedBox.shrink();
  final kind = e['kind'] as String;
  final l = (Clash.box(key).get(Clash.id(key)) ?? e['local']) as Map?,
      r = e['remote'] as Map?;
  final keys =
      <String>{...?l?.keys.map((k) => '$k'), ...?r?.keys.map((k) => '$k')}
          .where((k) => !_skip.contains(k))
          .where((k) => l == null || r == null || _canon(l[k]) != _canon(r[k]))
          .toList()
        ..sort();
  final canMerge =
      kind == 'both_edited' &&
      (key.startsWith('${Db.people.name}/') ||
          key.startsWith('${Db.types.name}/'));
  Widget btn(String label, String ask, Future<String?> Function() run) =>
      TextButton(onPressed: () => _ask(c, ask, run), child: Text(tr(label)));
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr(_kinds[kind] ?? kind), style: kBold),
      Text(_title(key, l ?? r), style: kLabel),
      _side('LOCAL', l, keys),
      _side('REMOTE', r, keys),
      if (kind == 'duplicate')
        Padding(
          padding: const EdgeInsets.only(top: 8),
          child: Text(
            tr(
              'Merge into the existing record, or edit the NRP / name / serial number here.',
            ),
            style: kLabel,
          ),
        ),
      Wrap(
        spacing: 4,
        children: [
          if (kind == 'duplicate')
            btn(
              'MERGE INTO REMOTE',
              tr(
                'Merge into the existing record. Logs that use this one will point to it.',
              ),
              () => Clash.mergeInto(key),
            )
          else ...[
            btn(
              'KEEP LOCAL',
              tr(
                'Keep the version on this device. It replaces the remote one.',
              ),
              () async => Clash.keepLocal(key).then((_) => null),
            ),
            btn(
              'KEEP REMOTE',
              tr('Keep the remote version. The local one is discarded.'),
              () async => Clash.keepRemote(key).then((_) => null),
            ),
            if (canMerge)
              btn(
                'MERGE',
                tr('Fill empty fields from the other version.'),
                () async => Clash.merge(key).then((_) => null),
              ),
          ],
        ],
      ),
    ],
  );
}

String _unitName(String id) {
  final u = Db.units.get(id);
  return u == null
      ? '?'
      : '${Db.types.get(u['type_id'])?['name'] ?? '?'} ${Db.label(u)}';
}

Widget _logBox(Map m) => _box([
  Text(
    'LOG ${_num(m)}  [${tr(m['back_from_id'] == null ? 'OPEN' : 'CLOSED')}]',
    style: kBold,
  ),
  Text(_d(m['date']), style: kLabel),
  Text('${m['note']}'),
  Text(
    [
      for (final l in Db.logLines(m))
        '${Db.lineName(l)} (${(l['unit_ids'] as List).length})',
    ].join(', '),
    style: kLabel,
  ),
  Text(
    '${tr('OUT')}: ${Db.name(m['from_id'])} -> ${Db.name(m['to_id'])}',
    style: kLabel,
  ),
]);

Widget _overlapCard(BuildContext c, Overlap o) {
  final a = Db.logs.get(o.a), b = Db.logs.get(o.b);
  if (a == null || b == null) return const SizedBox.shrink();
  Widget keep(Map k, Map d, String dropId) => TextButton(
    onPressed: () => _ask(
      c,
      '${tr('Keep')} LOG ${_num(k)}.\n${tr('The conflicting units will be removed from')} LOG ${_num(d)}.',
      () async {
        await _dropUnits(dropId, o.units);
        await Db.recomputeUnits();
        return null;
      },
    ),
    child: Text('${tr('KEEP')} LOG ${_num(k)}'),
  );
  return Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Text(tr('SAME ITEM IN 2 LOGS'), style: kBold),
      Text(o.units.map(_unitName).join(', '), style: kLabel),
      _logBox(a),
      _logBox(b),
      Wrap(
        spacing: 4,
        children: [
          keep(a, b, o.b),
          keep(b, a, o.a),
          TextButton(
            onPressed: () =>
                _ask(c, tr('Both logs stay as they are.'), () async {
                  await _keepBoth(o.a, o.b);
                  return null;
                }),
            child: Text(tr('KEEP BOTH')),
          ),
        ],
      ),
    ],
  );
}

/// Logistics tab: everything that needs a human decision.
class DataConflictTab extends StatelessWidget {
  const DataConflictTab({super.key});

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Db.watch([
      Db.logs,
      Db.units,
      Db.types,
      Db.people,
      Db.options,
      Db.clash,
    ]),
    builder: (ctx, _) {
      final keys = Db.clash.keys.cast<String>().toList()..sort();
      final ov = findOverlaps();
      if (keys.isEmpty && ov.isEmpty)
        return Center(child: Text(tr('NO CONFLICTS'), style: kLabel));
      return ListView.separated(
        padding: const EdgeInsets.fromLTRB(16, 16, 16, 24),
        itemCount: keys.length + ov.length,
        separatorBuilder: (_, __) => const Divider(height: 32),
        itemBuilder: (_, i) => i < keys.length
            ? _clashCard(ctx, keys[i])
            : _overlapCard(ctx, ov[i - keys.length]),
      );
    },
  );
}
