import 'options.dart';

/// One rank. A person stores [short] (it is what the nota and Excel print).
/// [level]: 1 = highest. Polri is 1-22, PNS 101-117, so Polri sorts first.
class Rank {
  const Rank(
    this.short,
    this.name,
    this.group,
    this.level, [
    this.insignia = '',
  ]);

  /// PNS ranks: the name already contains the golongan, so short == name.
  const Rank.same(String s, this.group, this.level)
    : short = s,
      name = s,
      insignia = '';

  final String short, name, group, insignia;
  final int level;
}

const _pati = 'Perwira Tinggi (Pati)';
const _pamen = 'Perwira Menengah (Pamen)';
const _pama = 'Perwira Pertama (Pama)';
const _g4 = 'PNS Golongan IV (Pembina)';
const _g3 = 'PNS Golongan III (Penata)';
const _g2 = 'PNS Golongan II (Pengatur)';
const _g1 = 'PNS Golongan I (Juru)';

const kRanks = <Rank>[
  // ---- Polri
  Rank('Jenderal Pol.', 'Jenderal Polisi', _pati, 1, 'Bintang 4'),
  Rank('Komjen Pol.', 'Komisaris Jenderal Polisi', _pati, 2, 'Bintang 3'),
  Rank('Irjen Pol.', 'Inspektur Jenderal Polisi', _pati, 3, 'Bintang 2'),
  Rank('Brigjen Pol.', 'Brigadir Jenderal Polisi', _pati, 4, 'Bintang 1'),
  Rank('Kombes Pol.', 'Komisaris Besar Polisi', _pamen, 5, 'Melati 3'),
  Rank('AKBP', 'Ajun Komisaris Besar Polisi', _pamen, 6, 'Melati 2'),
  Rank('Kompol', 'Komisaris Polisi', _pamen, 7, 'Melati 1'),
  Rank('AKP', 'Ajun Komisaris Polisi', _pama, 8, 'Balok emas 3'),
  Rank('Iptu', 'Inspektur Polisi Satu', _pama, 9, 'Balok emas 2'),
  Rank('Ipda', 'Inspektur Polisi Dua', _pama, 10, 'Balok emas 1'),
  Rank(
    'Aiptu',
    'Ajun Inspektur Polisi Satu',
    'Bintara Tinggi',
    11,
    'Balok perak bergelombang 2',
  ),
  Rank(
    'Aipda',
    'Ajun Inspektur Polisi Dua',
    'Bintara Tinggi',
    12,
    'Balok perak bergelombang 1',
  ),
  Rank(
    'Bripka',
    'Brigadir Polisi Kepala',
    'Bintara',
    13,
    'Balok perak huruf V 4',
  ),
  Rank('Brigpol', 'Brigadir Polisi', 'Bintara', 14, 'Balok perak huruf V 3'),
  Rank(
    'Briptu',
    'Brigadir Polisi Satu',
    'Bintara',
    15,
    'Balok perak huruf V 2',
  ),
  Rank('Bripda', 'Brigadir Polisi Dua', 'Bintara', 16, 'Balok perak huruf V 1'),
  Rank('Abrip', 'Ajun Brigadir Polisi', 'Tamtama', 17, 'Balok merah huruf V 3'),
  Rank(
    'Abriptu',
    'Ajun Brigadir Polisi Satu',
    'Tamtama',
    18,
    'Balok merah huruf V 2',
  ),
  Rank(
    'Abripda',
    'Ajun Brigadir Polisi Dua',
    'Tamtama',
    19,
    'Balok merah huruf V 1',
  ),
  Rank('Bharaka', 'Bhayangkara Kepala', 'Tamtama', 20, 'Balok merah miring 3'),
  Rank('Bharatu', 'Bhayangkara Satu', 'Tamtama', 21, 'Balok merah miring 2'),
  Rank('Bharada', 'Bhayangkara Dua', 'Tamtama', 22, 'Balok merah miring 1'),
  // ---- PNS
  Rank.same('Pembina Utama (IV/e)', _g4, 101),
  Rank.same('Pembina Utama Madya (IV/d)', _g4, 102),
  Rank.same('Pembina Utama Muda (IV/c)', _g4, 103),
  Rank.same('Pembina Tingkat I (IV/b)', _g4, 104),
  Rank.same('Pembina (IV/a)', _g4, 105),
  Rank.same('Penata Tingkat I (III/d)', _g3, 106),
  Rank.same('Penata (III/c)', _g3, 107),
  Rank.same('Penata Muda Tingkat I (III/b)', _g3, 108),
  Rank.same('Penata Muda (III/a)', _g3, 109),
  Rank.same('Pengatur Tingkat I (II/d)', _g2, 110),
  Rank.same('Pengatur (II/c)', _g2, 111),
  Rank.same('Pengatur Muda Tingkat I (II/b)', _g2, 112),
  Rank.same('Pengatur Muda (II/a)', _g2, 113),
  Rank.same('Juru Tingkat I (I/d)', _g1, 114),
  Rank.same('Juru (I/c)', _g1, 115),
  Rank.same('Juru Muda Tingkat I (I/b)', _g1, 116),
  Rank.same('Juru Muda (I/a)', _g1, 117),
];

Rank? rankOf(String? short) {
  final s = short?.trim().toLowerCase();
  if (s == null || s.isEmpty) return null;
  for (final r in kRanks) {
    if (r.short.toLowerCase() == s) return r;
  }
  return null;
}

/// Sort key: lower = higher rank. No rank / unknown text sorts last.
int rankOrder(String? short) => rankOf(short)?.level ?? 999;

/// Items for the picker. An old free-text value that is not in the list is
/// kept as an extra entry, so nothing typed earlier is lost.
List<PickItem> rankItems(String? current) => [
  for (final r in kRanks)
    PickItem(
      r.short,
      r.name == r.short ? r.short : '${r.short} - ${r.name}',
      group: r.group,
      subtitle: r.insignia.isEmpty ? null : r.insignia,
    ),
  if (current != null && current.trim().isNotEmpty && rankOf(current) == null)
    PickItem(current, current, group: 'LAINNYA (DATA LAMA)'),
];
