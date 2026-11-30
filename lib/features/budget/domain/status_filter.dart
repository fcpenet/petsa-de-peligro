import '../../../core/db/database.dart';
import 'item_tree.dart';

/// Decides which expenses the Budget list shows for a set of statuses.
///
/// - A plain expense shows when its status is selected.
/// - A collection shows when any of its sub-expenses do (only those are
///   listed under it), or — while it has none — when its own status is
///   selected.
/// - A budget line shows when any of its purchases do, or while open, by
///   its own status (for what's left to spend).
/// - With a [query], only expenses whose name contains it show (a
///   sub-expense or purchase also shows when its line's or collection's
///   name does).
class StatusFilter {
  StatusFilter(Iterable<BudgetItem> items, this.shown, {String query = ''})
    : _tree = ItemTree(items),
      _query = query.trim().toLowerCase();

  final Set<ItemStatus> shown;
  final ItemTree _tree;
  final String _query;

  /// Whether anything is filtered out.
  bool get isActive =>
      shown.length < ItemStatus.values.length || _query.isNotEmpty;

  bool get isSearching => _query.isNotEmpty;

  /// Whether [item]'s name, or its line's or collection's, contains the
  /// query.
  bool matchesQuery(BudgetItem item) {
    if (_query.isEmpty) return true;
    for (BudgetItem? i = item; i != null; i = _tree.parentOf(i)) {
      if (i.name.toLowerCase().contains(_query)) return true;
    }
    return false;
  }

  bool _ownMatches(BudgetItem item) =>
      shown.contains(item.status) && matchesQuery(item);

  /// An expense shows by its own status; a collection or line when any
  /// expense under it does. An open line also shows by its own status,
  /// for what's left to spend.
  bool matches(BudgetItem item) {
    final children = _tree.childrenOf(item.id);
    if (children.isEmpty) return _ownMatches(item);
    if (_tree.restCents(item) > 0 && _ownMatches(item)) return true;
    return children.any(matches);
  }

  /// What to list under [parentId] (a collection's sub-expenses, or a
  /// line's purchases).
  List<BudgetItem> childrenOf(String parentId) => [
    for (final c in _tree.childrenOf(parentId))
      if (matches(c)) c,
  ];

  /// How many expenses (not collections) are in each status; an open
  /// line's rest counts as one in the line's status.
  static Map<ItemStatus, int> counts(Iterable<BudgetItem> items) {
    final counts = {for (final s in ItemStatus.values) s: 0};
    for (final leaf in ItemTree(items).leaves()) {
      counts[leaf.status] = counts[leaf.status]! + 1;
    }
    return counts;
  }
}
