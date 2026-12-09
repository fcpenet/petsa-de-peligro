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
  List<Tag> get ordered => [
    for (final r in _roots) ...[r, ...childrenOf(r.id)],
  ];
}

/// The tag [item] counts under: its own, else its line's, else its
/// collection's. Tags that no longer exist are skipped.
String? effectiveTagId(BudgetItem item, ItemTree tree, TagTree tags) {
  BudgetItem? i = item;
  for (var hops = 0; hops < 3 && i != null; hops++) {
    final tag = i.tagId;
    if (tag != null && tags.byId.containsKey(tag)) return tag;
    i = tree.parentOf(i);
  }
  return null;
}

/// Spending per tag: for each tag an expense counts under (null =
/// untagged), cents per status. Collections and budget lines don't count
/// themselves; what's under them does, plus what's left of an open one.
Map<String?, Map<ItemStatus, int>> spendingByTag(
  Iterable<BudgetItem> items,
  TagTree tags, {
  bool Function(BudgetItem item)? include,
}) {
  final tree = ItemTree(items);
  final out = <String?, Map<ItemStatus, int>>{};
  for (final leaf in tree.leaves()) {
    if (leaf.cents == 0) continue;
    if (include != null && !include(leaf.item)) continue;
    final tag = effectiveTagId(leaf.item, tree, tags);
    final perStatus = out.putIfAbsent(
      tag,
      () => {for (final s in ItemStatus.values) s: 0},
    );
    perStatus[leaf.status] = perStatus[leaf.status]! + leaf.cents;
  }
  return out;
}

/// One row of the tag report.
class TagRow {
  TagRow({required this.tag, required this.cents, this.subtags = const []});

  /// Null for untagged.
  final Tag? tag;

  /// Including its subtags.
  final int cents;

  /// What each subtag adds, biggest first, then (with a null tag) what's
  /// tagged with the main tag itself. Empty when it has no subtag spending.
  final List<TagRow> subtags;
}

/// The report: main tags (subtags rolled up), biggest first, untagged
/// last. Only [statuses] count.
List<TagRow> tagReport(
  Map<String?, Map<ItemStatus, int>> spending,
  TagTree tags,
  Set<ItemStatus> statuses,
) {
  int sum(Map<ItemStatus, int> m) =>
      [for (final s in statuses) m[s] ?? 0].fold(0, (a, b) => a + b);

  final direct = <String, int>{}; // main tag → tagged with it directly
  final bySub = <String, Map<String, int>>{}; // main → subtag → cents
  var untagged = 0;
  for (final MapEntry(key: id, value: parts) in spending.entries) {
    final cents = sum(parts);
    if (cents == 0) continue;
    final root = tags.rootOf(id);
    if (root == null) {
      untagged += cents;
    } else if (root.id == id) {
      direct[root.id] = (direct[root.id] ?? 0) + cents;
    } else {
      final subs = bySub[root.id] ??= {};
      subs[id!] = (subs[id] ?? 0) + cents;
    }
  }

  final rows = <TagRow>[
    for (final root in tags.roots)
      if (direct.containsKey(root.id) || bySub.containsKey(root.id))
        () {
          final subs = bySub[root.id] ?? const {};
          final own = direct[root.id] ?? 0;
          final subRows = [
            for (final MapEntry(key: id, value: cents) in subs.entries)
              TagRow(tag: tags.byId[id], cents: cents),
          ]..sort((a, b) => b.cents.compareTo(a.cents));
          return TagRow(
            tag: root,
            cents: own + subs.values.fold(0, (a, b) => a + b),
            subtags: subRows.isEmpty
                ? const []
                : [...subRows, if (own > 0) TagRow(tag: null, cents: own)],
          );
        }(),
  ]..sort((a, b) => b.cents.compareTo(a.cents));
  if (untagged > 0) rows.add(TagRow(tag: null, cents: untagged));
  return rows;
}
