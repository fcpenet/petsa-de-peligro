import '../../../core/db/database.dart';

/// Decides which expenses the Budget list shows for a set of statuses.
///
/// - A plain expense shows when its status is selected.
/// - A collection shows when any of its sub-expenses do (only those are
///   listed under it), or — while it has none — when its own status is
///   selected.
/// - With a [query], only expenses whose name contains it show (a
///   sub-expense also shows when its collection's name does).
class StatusFilter {
  StatusFilter(Iterable<BudgetItem> items, this.shown, {String query = ''})
    : _children = _childrenOf(items),
      _byId = {for (final i in items) i.id: i},
      _query = query.trim().toLowerCase();

  final Set<ItemStatus> shown;
  final Map<String, List<BudgetItem>> _children;
  final Map<String, BudgetItem> _byId;
  final String _query;

  /// Whether anything is filtered out.
  bool get isActive =>
      shown.length < ItemStatus.values.length || _query.isNotEmpty;

  bool get isSearching => _query.isNotEmpty;

  /// Whether [item]'s name (or its collection's) contains the query.
  bool matchesQuery(BudgetItem item) {
    if (_query.isEmpty) return true;
    bool has(BudgetItem i) => i.name.toLowerCase().contains(_query);
    if (has(item)) return true;
    final parent = item.parentId == null ? null : _byId[item.parentId];
    return parent != null && has(parent);
  }

  bool _leafMatches(BudgetItem item) =>
      shown.contains(item.status) && matchesQuery(item);

  bool matches(BudgetItem item) {
    final children = _children[item.id];
    if (children == null || children.isEmpty) return _leafMatches(item);
    return children.any(_leafMatches);
  }

  /// Sub-expenses of [collectionId] to list under it.
  List<BudgetItem> childrenOf(String collectionId) => [
    for (final c in _children[collectionId] ?? const <BudgetItem>[])
      if (_leafMatches(c)) c,
  ];

  /// How many expenses (not collections) are in each status.
  static Map<ItemStatus, int> counts(Iterable<BudgetItem> items) {
    final children = _childrenOf(items);
    final counts = {for (final s in ItemStatus.values) s: 0};
    for (final i in items) {
      if (children.containsKey(i.id)) continue;
      counts[i.status] = counts[i.status]! + 1;
    }
    return counts;
  }

  static Map<String, List<BudgetItem>> _childrenOf(Iterable<BudgetItem> items) {
    final map = <String, List<BudgetItem>>{
      for (final i in items)
        if (i.isCollection) i.id: [],
    };
    for (final i in items) {
      if (i.parentId != null) (map[i.parentId!] ??= []).add(i);
    }
    return map;
  }
}
