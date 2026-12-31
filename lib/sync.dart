import 'dart:math' as math;
import 'dart:typed_data';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';

import 'auth.dart';
import 'conflicts.dart';
import 'data.dart';
import 'lang.dart';
import 'theme.dart';

List<(Box<Map>, String)> get _sets => [
  (Db.people, 'rl_people'),
  (Db.types, 'rl_types'),
  (Db.units, 'rl_units'),
  (Db.logs, 'rl_logs'),
  (Db.options, 'rl_options'),
];

const _derived = {'status', 'holder_id'}; // recomputed from logs, never synced
const _strip = {'rev', 'sv', 'deleted', 'dev', 'by', ..._derived};

dynamic _toRemote(dynamic v) {
  if (v is Uint8List) return Blob(v);
  if (v is Map)
    return {for (final e in v.entries) '${e.key}': _toRemote(e.value)};
  if (v is List) return [for (final x in v) _toRemote(x)];
  return v;
}

dynamic _fromRemote(dynamic v) {
  if (v is Blob) return v.bytes;
  if (v is Map)
    return {for (final e in v.entries) '${e.key}': _fromRemote(e.value)};
  if (v is List) return [for (final x in v) _fromRemote(x)];
  return v;
}

/// Uniqueness claim of a record (NRP / item name / serial number), or null.
String? _claim(String col, Map m) {
  String? k(String p, Object? v) {
    final s = '$v'.trim().toLowerCase();
    return v == null || s.isEmpty ? null : '$p~$s'.replaceAll('/', '_');
  }

  return switch (col) {
    'rl_people' => k('nrp', m['nrp']),
    'rl_types' => k('type', m['name']),
    'rl_options' => k('opt', '${m['kind']}~${m['name']}'),
    'rl_units' =>
      m['sn'] == null ? null : k('sn', '${m['type_id']}~${m['sn']}'),
    _ => null,
  };
}

Future<bool> _alive(
  Transaction t,
  FirebaseFirestore fs,
  String col,
  String owner,
  String ck,
) async {
  final d = (await t.get(fs.collection(col).doc(owner))).data();
  return d != null && d['deleted'] != true && _claim(col, d) == ck;
}

class SyncResult {
  const SyncResult(this.pulled, this.pushed, this.conflicts);
  final int pulled, pushed, conflicts;
}

/// Version-based two-way sync. Rules of the game:
///  * `rev` = version of a record in Firestore; every write must be exactly
///    rev+1 (enforced by the security rules too). Device clocks decide nothing.
///  * Local `rev` = last version this device agreed on. A record is "changed
///    here" when it is in Db.pending (or never agreed: rev == null).
///  * Changed here AND changed remotely (different content) -> conflict, both
///    versions kept in Db.clash, nothing is overwritten.
///  * Writes are compare-and-set transactions. Deletes are soft.
///  * Unit status is derived from logs and never synced.
class Sync {
  static final busy = ValueNotifier<bool>(false);
  static const _page = 50;
  static const _margin =
      2 * 60 * 1000; // re-read the last 2 min; merge is idempotent
  static int _refused = 0;

  static Future<SyncResult> run() async {
    if (busy.value) throw tr('Sync already running');
    busy.value = true;
    try {
      return await _run();
    } finally {
      busy.value = false;
    }
  }

  static Future<SyncResult> _run() async {
    final auth = FirebaseAuth.instance;
    if (auth.currentUser == null) throw tr('Not logged in');
    final fs = FirebaseFirestore.instance;
    var pulled = 0, pushed = 0;
    for (var pass = 0; pass < 3; pass++) {
      _refused =
          0; // a refused write = someone changed it meanwhile: pull again
      pulled += await _pull(fs);
      await _seedClaims(fs);
      pushed += await _push(fs);
      if (_refused == 0) break;
    }
    await Db.recomputeUnits();
    await Db.meta.put('sync_last', Db.now());
    return SyncResult(pulled, pushed, conflictCount());
  }

  // ------------------------------------------------------------------ pull

  static Future<int> _pull(FirebaseFirestore fs) async {
    var n = 0;
    for (final (box, col) in _sets) {
      final ck = 'cur_$col';
      final cursor = (Db.meta.get(ck) as int?) ?? 0;
      var maxSv = cursor;
      final q = fs
          .collection(col)
          .where(
            'sv',
            isGreaterThanOrEqualTo: Timestamp.fromMillisecondsSinceEpoch(
              math.max(0, cursor - _margin),
            ),
          )
          .orderBy('sv')
          .limit(_page);
      QueryDocumentSnapshot<Map<String, dynamic>>? last;
      while (true) {
        final snap = await (last == null ? q : q.startAfterDocument(last)).get(
          const GetOptions(source: Source.server),
        );
        for (final d in snap.docs) {
          final sv = d.data()['sv'];
          if (sv is Timestamp)
            maxSv = math.max(maxSv, sv.millisecondsSinceEpoch);
          if (await _merge(box, d.id, d.data())) n++;
        }
        if (snap.docs.length < _page) break;
        last = snap.docs.last;
      }
      await Db.meta.put(ck, maxSv); // only after the whole collection was read
    }
    return n;
  }

  /// Applies one remote doc. Returns true when the local record changed.
  static Future<bool> _merge(
    Box<Map> box,
    String id,
    Map<String, dynamic> r,
  ) async {
    final key = '${box.name}/$id';
    if (Db.clash.containsKey(key)) return false; // waiting for the user
    final rr = (r['rev'] as num?)?.toInt() ?? 0; // old docs have no rev
    final gone = r['deleted'] == true;
    final local = box.get(id);
    final pend = Db.pending.get(key) as Map?;

    Map<String, dynamic> remote() =>
        Map<String, dynamic>.from(_fromRemote(r) as Map)
          ..removeWhere(
            (k, _) => k == 'sv' || k == 'deleted' || k == 'dev' || k == 'by',
          )
          ..['rev'] = rr;
    Future<bool> take() async {
      await box.put(id, remote());
      await Db.pending.delete(key);
      return true;
    }

    Future<bool> clash(String kind) async {
      await Clash.open(key, kind, local, gone ? null : remote(), rr);
      return false;
    }

    if (local == null) {
      if (pend?['del'] == true) {
        // deleted here
        if (gone) {
          await Db.pending.delete(key);
          return false;
        }
        return rr == pend!['rev']
            ? false
            : clash('delete_vs_edit'); // else our delete is pushed
      }
      return gone ? false : take(); // new from another device
    }
    final base = local['rev'] as int?; // null = never agreed with Firestore
    final dirty = base == null || pend != null;
    if (base != null && rr == base) return false; // nothing new remotely
    if (gone) {
      if (dirty) return clash('edit_vs_delete');
      await box.delete(id);
      return true;
    }
    if (!dirty) return take();
    return Clash.same(local, remote()) ? take() : clash('both_edited');
  }

  // ------------------------------------------------------------ claims seed

  /// One time: records that existed before claims did get their claim.
  static Future<void> _seedClaims(FirebaseFirestore fs) async {
    if (Db.meta.get('claims_seeded') == true) return;
    for (final (box, col) in _sets) {
      if (box == Db.logs) continue;
      for (final e in box.toMap().entries) {
        final id = e.key as String, key = '${box.name}/$id';
        final ck = _claim(col, e.value);
        if (ck == null ||
            e.value['rev'] == null ||
            Db.pending.containsKey(key) ||
            Db.clash.containsKey(key))
          continue;
        final owner = await fs.runTransaction<String?>((t) async {
          final ref = fs.collection('rl_claims').doc(ck);
          final o = (await t.get(ref)).data()?['owner'] as String?;
          if (o == id) return null;
          if (o != null && await _alive(t, fs, col, o, ck)) return o;
          t.set(ref, {'owner': id});
          return null;
        });
        if (owner != null) await _dup(fs, box, col, id, owner);
      }
    }
    await Db.meta.put('claims_seeded', true);
  }

  static Future<void> _dup(
    FirebaseFirestore fs,
    Box<Map> box,
    String col,
    String id,
    String owner,
  ) async {
    final d =
        (await fs
                .collection(col)
                .doc(owner)
                .get(const GetOptions(source: Source.server)))
            .data();
    final rr = (d?['rev'] as num?)?.toInt() ?? 0;
    final remote = d == null
        ? null
        : (Map<String, dynamic>.from(_fromRemote(d) as Map)
            ..removeWhere(
              (k, _) => k == 'sv' || k == 'deleted' || k == 'dev' || k == 'by',
            )
            ..['rev'] = rr);
    await Clash.open(
      '${box.name}/$id',
      'duplicate',
      box.get(id),
      remote,
      rr,
      owner: owner,
    );
  }

  // ------------------------------------------------------------------ push

  static Future<int> _push(FirebaseFirestore fs) async {
    var n = 0;
    for (final (box, col) in _sets) {
      final prefix = '${box.name}/';
      final keys = <String>{
        for (final k in Db.pending.keys.cast<String>())
          if (k.startsWith(prefix)) k,
        for (final k in box.keys.cast<String>())
          if (box.get(k)!['rev'] == null) '$prefix$k',
      }.where((k) => !Db.clash.containsKey(k)).toList();
      int dateOf(String k) =>
          (box.get(k.substring(prefix.length))?['date'] as num?)?.toInt() ?? 0;
      if (box == Db.logs)
        keys.sort(
          (a, b) => dateOf(a).compareTo(dateOf(b)),
        ); // numbers in creation order
      for (final key in keys) {
        if (await _pushOne(fs, box, col, key.substring(prefix.length))) n++;
      }
    }
    return n;
  }

  /// Compare-and-set write of one record (or its soft delete).
  static Future<bool> _pushOne(
    FirebaseFirestore fs,
    Box<Map> box,
    String col,
    String id,
  ) async {
    final key = '${box.name}/$id';
    final uid = FirebaseAuth.instance.currentUser!.uid;
    final pend = Db.pending.get(key) as Map?;
    final seen = pend?['at'];
    final del = pend?['del'] == true;
    final local = box.get(id);
    if (!del && local == null) {
      await Db.pending.delete(key);
      return false;
    }
    final ref = fs.collection(col).doc(id);
    DocumentReference<Map<String, dynamic>> claim(String k) =>
        fs.collection('rl_claims').doc(k);
    String? dupOwner;
    int? newRev, number;

    final ok = await fs.runTransaction<bool>((t) async {
      dupOwner = null;
      number = null;
      final snap = await t.get(ref);
      final rem = snap.data();
      final live = rem != null && rem['deleted'] != true;
      final rrev = (rem?['rev'] as num?)?.toInt() ?? 0;
      final oldCk = live ? _claim(col, rem) : null;

      if (del) {
        final oc = oldCk == null ? null : await t.get(claim(oldCk));
        if (!live) return true; // already gone remotely
        if (pend!['rev'] != rrev) return false; // changed remotely: re-pull
        if (oc != null && oc.data()?['owner'] == id) t.delete(claim(oldCk!));
        newRev = rrev + 1;
        t.set(ref, {
          'deleted': true,
          'rev': newRev,
          'upd': Db.now(),
          'dev': Db.device,
          'by': uid,
          'sv': FieldValue.serverTimestamp(),
        });
        return true;
      }

      final base = local!['rev'] as int?;
      if (base == null ? snap.exists : (snap.exists && rrev != base))
        return false; // stale
      final data = <String, dynamic>{
        for (final e in local.entries)
          if (!_strip.contains(e.key)) '${e.key}': _toRemote(e.value),
      };
      final newCk = _claim(col, data);
      DocumentSnapshot<Map<String, dynamic>>? nc, oc, cn;
      if (newCk != null && newCk != oldCk) {
        nc = await t.get(claim(newCk));
        final o = nc.data()?['owner'] as String?;
        if (o != null && o != id && await _alive(t, fs, col, o, newCk)) {
          dupOwner = o; // same NRP / name / SN already used by another record
          return false;
        }
      }
      if (oldCk != null && oldCk != newCk) oc = await t.get(claim(oldCk));
      final needNo = box == Db.logs && data['log_number'] == null;
      if (needNo) cn = await t.get(fs.collection('rl_meta').doc('log_counter'));

      // ---- all reads done; writes from here
      if (nc != null && nc.data()?['owner'] != id)
        t.set(claim(newCk!), {'owner': id});
      if (oc != null && oc.data()?['owner'] == id) t.delete(claim(oldCk!));
      if (needNo) {
        final top = Db.logs.values.fold<int>(
          0,
          (m, l) => math.max(m, (l['log_number'] as num?)?.toInt() ?? 0),
        );
        number = math.max((cn!.data()?['n'] as num?)?.toInt() ?? 0, top) + 1;
        data['log_number'] = number;
        t.set(fs.collection('rl_meta').doc('log_counter'), {'n': number});
      }
      newRev = snap.exists ? rrev + 1 : 1;
      t.set(ref, {
        ...data,
        'rev': newRev,
        'upd': (local['upd'] as num?)?.toInt() ?? Db.now(),
        'dev': Db.device,
        'by': uid,
        'sv': FieldValue.serverTimestamp(),
      });
      return true;
    });

    final dup = dupOwner;
    if (dup != null) {
      await _dup(fs, box, col, id, dup);
      return false;
    }
    if (!ok) {
      _refused++;
      return false;
    }
    final cur = box.get(id);
    if (!del && cur != null) {
      await box.put(id, {
        ...cur,
        'rev': newRev,
        if (number != null) 'log_number': number,
      });
    }
    final p = Db.pending.get(key) as Map?;
    if (p != null && p['at'] == seen)
      await Db.pending.delete(key); // edited again meanwhile -> stays pending
    return true;
  }
}

// ================================================================ button

class SyncButton extends StatelessWidget {
  const SyncButton({super.key});

  Future<void> _go(BuildContext c) async {
    final m = ScaffoldMessenger.of(c);
    try {
      final r = await Sync.run();
      m.showSnackBar(
        SnackBar(
          content: Text(
            '${tr('SYNCED')}  v${r.pulled}  ^${r.pushed}'
            '${r.conflicts > 0 ? '  !! ${r.conflicts} ${tr('CONFLICTS')}' : ''}',
          ),
        ),
      );
    } catch (e) {
      if (e is FirebaseException && e.code == 'permission-denied')
        Auth.recheck();
      m.showSnackBar(SnackBar(content: Text('${tr('SYNC FAILED')}: $e')));
    }
  }

  int _pending() =>
      Db.pending.length +
      [Db.people, Db.types, Db.units, Db.options, Db.logs].fold<int>(
        0,
        (n, b) => n + b.values.where((m) => m['rev'] == null).length,
      );

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Listenable.merge([
      Sync.busy,
      Db.watch([
        Db.people,
        Db.types,
        Db.units,
        Db.options,
        Db.logs,
        Db.pending,
        Db.clash,
      ]),
    ]),
    builder: (ctx, _) {
      final busy = Sync.busy.value;
      final n = conflictCount();
      final label = busy
          ? tr('SYNCING...')
          : n > 0
          ? '$n ${tr(n == 1 ? 'CONFLICT' : 'CONFLICTS')}'
          : (Db.meta.get('sync_last') == null || _pending() > 0)
          ? tr('SYNC')
          : tr('SYNCED');
      return TextButton.icon(
        onPressed: busy ? null : () => _go(ctx),
        icon: busy
            ? const SizedBox(
                width: 14,
                height: 14,
                child: CircularProgressIndicator(strokeWidth: 2),
              )
            : Icon(
                Icons.sync,
                size: 18,
                color: n > 0 ? Theme.of(ctx).colorScheme.error : null,
              ),
        label: Text(label, style: kLabel),
      );
    },
  );
}
