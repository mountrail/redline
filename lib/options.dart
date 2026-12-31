import 'package:flutter/material.dart';

import 'data.dart';
import 'lang.dart';
import 'picker.dart'; // actionButtons, confirmDelete, runGuarded
import 'theme.dart';

class PickItem {
  const PickItem(this.value, this.title, {this.subtitle, this.group});
  final String value, title;
  final String? subtitle, group;
}

/// Full-screen searchable list. Pops with the chosen value, '' for "none",
/// null when cancelled. [onAdd] (optional) creates a new entry from the typed
/// text and returns its value.
Future<String?> pickFrom(
  BuildContext c, {
  required String title,
  required List<PickItem> items,
  String? current,
  Future<String?> Function(String query)? onAdd,
}) => Navigator.push<String>(
  c,
  MaterialPageRoute(
    builder: (_) =>
        _PickScreen(title: title, items: items, current: current, onAdd: onAdd),
  ),
);

class _PickScreen extends StatefulWidget {
  const _PickScreen({
    required this.title,
    required this.items,
    this.current,
    this.onAdd,
  });

  final String title;
  final List<PickItem> items;
  final String? current;
  final Future<String?> Function(String query)? onAdd;

  @override
  State<_PickScreen> createState() => _PickScreenState();
}

class _PickScreenState extends State<_PickScreen> {
  String _q = '';

  Future<void> _add() async {
    try {
      final v = await widget.onAdd!(_q.trim());
      if (v != null && mounted) Navigator.pop(context, v);
    } catch (e) {
      if (mounted)
        ScaffoldMessenger.of(context)
            .showSnackBar(SnackBar(content: Text('$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final q = _q.trim().toLowerCase();
    final shown = [
      for (final i in widget.items)
        if (q.isEmpty ||
            '${i.title} ${i.subtitle ?? ''} ${i.group ?? ''}'
                .toLowerCase()
                .contains(q))
          i,
    ];
    final exact = widget.items.any((i) => i.title.toLowerCase() == q);
    final rows = <Widget>[
      ListTile(
        dense: true,
        title: Text(tr('- NONE -'), style: kLabel),
        onTap: () => Navigator.pop(context, ''),
      ),
      if (widget.onAdd != null && q.isNotEmpty && !exact)
        ListTile(
          leading: const Icon(Icons.add),
          title: Text('${tr('ADD')} "${_q.trim()}"', style: kBold),
          onTap: _add,
        ),
    ];
    String? last;
    for (final i in shown) {
      if (i.group != null && i.group != last) {
        rows.add(
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 4),
            child: Text(i.group!, style: kLabel),
          ),
        );
        last = i.group;
      }
      rows.add(
        ListTile(
          dense: true,
          title: Text(i.title),
          subtitle: i.subtitle == null
              ? null
              : Text(i.subtitle!, style: kLabel),
          trailing: i.value == widget.current
              ? const Icon(Icons.check, size: 18)
              : null,
          onTap: () => Navigator.pop(context, i.value),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(title: Text(tr(widget.title))),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
            child: TextField(
              onChanged: (v) => setState(() => _q = v),
              decoration: InputDecoration(
                hintText: tr('SEARCH...'),
                prefixIcon: const Icon(Icons.search),
              ),
            ),
          ),
          Expanded(child: ListView(children: rows)),
        ],
      ),
    );
  }
}

/// Add / rename / delete the entries of one list (e.g. Leting).
/// Everyone can add; rename and delete are admin only.
class OptionsScreen extends StatelessWidget {
  const OptionsScreen({super.key, required this.kind, required this.title});

  final String kind, title;

  Future<void> _edit(BuildContext c, {String? id}) async {
    final ctl = TextEditingController(
      text: id == null ? '' : Db.optionName(id),
    );
    final ok = await showDialog<bool>(
      context: c,
      builder: (d) => AlertDialog(
        title: Text(tr(id == null ? 'ADD' : 'Edit')),
        content: TextField(
          controller: ctl,
          autofocus: true,
          decoration: InputDecoration(labelText: tr(title)),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(d, false),
            child: Text(tr('CANCEL')),
          ),
          TextButton(
            onPressed: () => Navigator.pop(d, true),
            child: Text(tr('SAVE')),
          ),
        ],
      ),
    );
    if (ok == true && c.mounted)
      await runGuarded(c, () => Db.saveOption(kind, ctl.text, id: id));
  }

  Future<void> _delete(BuildContext c, String id) async {
    final n = Db.optionRefs(id);
    final ok = await confirmDelete(
      c,
      '${tr('Delete')} "${Db.optionName(id)}"?',
      warning: n == 0
          ? null
          : tr('Still used by {} person(s). Change them first.')
                .replaceFirst('{}', '$n'),
    );
    if (!ok || !c.mounted) return;
    await runGuarded(c, () => Db.deleteOption(id));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: Db.watch([Db.options, Db.people]),
    builder: (ctx, _) {
      final list = Db.optionsOf(kind);
      return Scaffold(
        appBar: AppBar(title: Text('REDLINE // ${tr(title)}')),
        floatingActionButton: FloatingActionButton(
          onPressed: () => _edit(ctx),
          child: const Icon(Icons.add),
        ),
        body: list.isEmpty
            ? Center(child: Text(tr('EMPTY'), style: kLabel))
            : ListView.separated(
                padding: const EdgeInsets.fromLTRB(16, 16, 16, 88),
                itemCount: list.length,
                separatorBuilder: (_, __) => const Divider(height: 24),
                itemBuilder: (_, i) {
                  final id = list[i].key as String;
                  return Row(
                    children: [
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(Db.optionName(id), style: kBold),
                            Text(
                              '${Db.optionRefs(id)} ${tr('PERSONNEL')}',
                              style: kLabel,
                            ),
                          ],
                        ),
                      ),
                      if (Db.isAdmin)
                        actionButtons(
                          onEdit: () => _edit(ctx, id: id),
                          onDelete: () => _delete(ctx, id),
                        ),
                    ],
                  );
                },
              ),
      );
    },
  );
}
