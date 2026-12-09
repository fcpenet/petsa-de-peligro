import '../../../core/db/database.dart';
import '../../budget/domain/item_tree.dart';

/// Live tags as a two-level tree: main tags and their subtags.
class TagTree {
  TagTree(Iterable<Tag> tags)
    : byId = {
        for (final t in tags)
          if (t.deletedAt == null) t.id: t,
      } {
    for (final t in byId.values) {
      final parent = t.parentId;
      // A subtag whose main tag is gone is shown as a main tag.
      if (parent != null && byId.containsKey(parent)) {
        (_children[parent] ??= []).add(t);
      } else {
        _roots.add(t);
      }
    }
    int order(Tag a, Tag b) {
      final bySort = a.sortOrder.compareTo(b.sortOrder);
      return bySort != 0
          ? bySort
          : a.name.toLowerCase().compareTo(b.name.toLowerCase());
    }

    _roots.sort(order);
    for (final list in _children.values) {
      list.sort(order);
    }
  }

  final Map<String, Tag> byId;
  final _roots = <Tag>[];
  final _children = <String, List<Tag>>{};

  bool get isEmpty => byId.isEmpty;

  /// Main tags, in order.
  List<Tag> get roots => _roots;

  List<Tag> childrenOf(String id) => _children[id] ?? const [];

  /// The main tag of [id] (itself when it is one), or null when unknown.
  Tag? rootOf(String? id) {
    final tag = id == null ? null : byId[id];
    if (tag == null) return null;
    final parent = tag.parentId == null ? null : byId[tag.parentId];
    return parent ?? tag;
  }

  /// 'Food › Groceries', or 'Food'.
  String? label(String? id) {
    final tag = id == null ? null : byId[id];
    if (tag == null) return null;
    final root = rootOf(id)!;
    return root.id == tag.id ? tag.name : '${root.name} › ${tag.name}';
  }

  /// Every tag in display order: each main tag, then its subtags.
  late final List<Tag> ordered = [
    for (final r in _roots) ...[r, ...childrenOf(r.id)],
  ];

  late final Map<String, int> _rank = {
    for (final (i, t) in ordered.indexed) t.id: i,
  };

  /// [ids] that are live tags, once each, in display order.
  List<String> sortIds(Iterable<String> ids) =>
      {...ids.where(byId.containsKey)}.toList()
        ..sort((a, b) => _rank[a]!.compareTo(_rank[b]!));

  /// The main tags of [ids] (a subtag stands for its main tag), once each,
  /// in display order.
  List<String> rootIds(Iterable<String> ids) =>
      sortIds([for (final id in ids) ?rootOf(id)?.id]);
}

/// The tags [item] counts under: its own, else its line's, else its
/// collection's (the nearest that has any). Tags that no longer exist are
/// skipped. In display order.
List<String> effectiveTagIds(BudgetItem item, ItemTree tree, TagTree tags) {
  BudgetItem? i = item;
  for (var hops = 0; hops < 3 && i != null; hops++) {
    final live = tags.sortIds(i.tagIds);
    if (live.isNotEmpty) return live;
    i = tree.parentOf(i);
  }
  return const [];
}

/// What expenses with exactly [tagIds] add up to, per status.
class TagSpend {
  TagSpend(this.tagIds);

  /// In display order; empty for untagged.
  final List<String> tagIds;
  final perStatus = {for (final s in ItemStatus.values) s: 0};

  int sum(Set<ItemStatus> statuses) =>
      [for (final s in statuses) perStatus[s]!].fold(0, (a, b) => a + b);
}

/// Spending per combination of tags (keyed by [comboKey]). Collections and
/// budget lines don't count themselves; what's under them does, plus what's
/// left of an open one. Each expense counts once.
Map<String, TagSpend> spendingByTags(
  Iterable<BudgetItem> items,
  TagTree tags, {
  bool Function(BudgetItem item)? include,
}) {
  final tree = ItemTree(items);
  final out = <String, TagSpend>{};
  for (final leaf in tree.leaves()) {
    if (leaf.cents == 0) continue;
    if (include != null && !include(leaf.item)) continue;
    final ids = effectiveTagIds(leaf.item, tree, tags);
    final spend = out.putIfAbsent(comboKey(ids), () => TagSpend(ids));
    spend.perStatus[leaf.status] = spend.perStatus[leaf.status]! + leaf.cents;
  }
  return out;
}

/// 'id1+id2' for a combination of tags; 'none' for no tags.
String comboKey(List<String> ids) => ids.isEmpty ? 'none' : ids.join('+');

/// One slice of the tag chart: expenses with exactly this combination of
/// main tags, or untagged ones, or several small slices folded into Other.
class TagSlice {
  TagSlice({
    required this.key,
    required this.tags,
    required this.cents,
    this.parts = const [],
    this.isOther = false,
  });

  /// [comboKey] of [tags]; 'none' for untagged, 'other' for Other.
  final String key;

  /// The combination (main tags for a slice, the exact tags for a part).
  final List<Tag> tags;
  final int cents;

  /// What it's made of, biggest first: for a slice, its combinations with
  /// subtags (empty when it has none); for Other, the slices folded in.
  final List<TagSlice> parts;
  final bool isOther;

  bool get isUntagged => tags.isEmpty && !isOther;

  /// 'Food + Misc', 'Untagged', 'Other'.
  String get label => isOther
      ? 'Other'
      : tags.isEmpty
      ? 'Untagged'
      : tags.map((t) => t.name).join(' + ');
}

/// The main tags that have spending in [statuses], in display order: what
/// the chart can be filtered by.
List<Tag> reportedMainTags(
  Map<String, TagSpend> spending,
  TagTree tags,
  Set<ItemStatus> statuses,
) {
  final ids = <String>{
    for (final spend in spending.values)
      if (spend.sum(statuses) > 0) ...tags.rootIds(spend.tagIds),
  };
  return [for (final id in tags.sortIds(ids)) tags.byId[id]!];
}

/// The chart: one slice per combination of main tags (a subtag counts as its
/// main tag; [TagSlice.parts] tells them apart), biggest first, at most
/// [maxSlices] before the rest fold into Other, then Untagged. Only
/// [statuses] count. With [anyOf], only combinations that include at least
/// one of those main tags, and no Untagged.
List<TagSlice> tagReport(
  Map<String, TagSpend> spending,
  TagTree tags,
  Set<ItemStatus> statuses, {
  Set<String> anyOf = const {},
  int maxSlices = 7,
}) {
  final byRoots = <String, Map<String, int>>{}; // roots key → exact key → ¢
  final exactIds = <String, List<String>>{};
  var untagged = 0;
  for (final spend in spending.values) {
    final cents = spend.sum(statuses);
    if (cents == 0) continue;
    final roots = tags.rootIds(spend.tagIds);
    if (roots.isEmpty) {
      if (anyOf.isEmpty) untagged += cents;
      continue;
    }
    if (anyOf.isNotEmpty && !roots.any(anyOf.contains)) continue;
    final exact = tags.sortIds(spend.tagIds);
    final key = comboKey(exact);
    exactIds[key] = exact;
    final parts = byRoots[comboKey(roots)] ??= {};
    parts[key] = (parts[key] ?? 0) + cents;
  }

  List<Tag> tagsOf(List<String> ids) => [for (final id in ids) tags.byId[id]!];
  int biggestFirst(TagSlice a, TagSlice b) => b.cents.compareTo(a.cents);

  final slices = <TagSlice>[
    for (final MapEntry(key: key, value: parts) in byRoots.entries)
      () {
        final partSlices = [
          for (final MapEntry(key: k, value: cents) in parts.entries)
            TagSlice(key: k, tags: tagsOf(exactIds[k]!), cents: cents),
        ]..sort(biggestFirst);
        final onlyItself =
            partSlices.length == 1 && partSlices.single.key == key;
        return TagSlice(
          key: key,
          tags: tagsOf(key.split('+')),
          cents: parts.values.fold(0, (a, b) => a + b),
          parts: onlyItself ? const [] : partSlices,
        );
      }(),
  ]..sort(biggestFirst);

  final out = slices.length > maxSlices
      ? [
          ...slices.take(maxSlices - 1),
          TagSlice(
            key: 'other',
            tags: const [],
            cents: slices
                .skip(maxSlices - 1)
                .fold(0, (sum, s) => sum + s.cents),
            parts: slices.skip(maxSlices - 1).toList(),
            isOther: true,
          ),
        ]
      : slices;
  if (untagged > 0) {
    out.add(TagSlice(key: 'none', tags: const [], cents: untagged));
  }
  return out;
}
