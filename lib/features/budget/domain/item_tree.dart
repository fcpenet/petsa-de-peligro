import '../../../core/db/database.dart';

/// Something that counts toward the month's totals: an expense with nothing
/// under it, or the unspent rest of an open budget line or collection.
class Leaf {
  const Leaf({
    required this.item,
    required this.cents,
    required this.status,
    required this.accountId,
    this.isRest = false,
  });

  /// The expense, or for a rest, the line or collection it belongs to.
  final BudgetItem item;
  final int cents;
  final ItemStatus status;

  /// The account it's paid from, inherited from its line or collection.
  final String? accountId;

  /// The unspent part of an open line or collection, not a real expense.
  final bool isRest;

  /// Not paid and no money set aside for it yet: planned, or charged to a
  /// card whose bill isn't covered.
  bool get isUnallotted =>
      status == ItemStatus.planned || status == ItemStatus.charged;
}

/// The month's expenses as a tree, at most three levels deep:
///
/// - a top-level expense or **collection**;
/// - a collection's **sub-expenses** — a sub-expense with purchases under it
///   is a budget **line** (e.g. Milk ₱1,000 inside Groceries);
/// - a line's **purchases** (each time milk was bought).
///
/// A line's status is its own: while it's open (not paid) its unspent rest
/// counts as still to pay; once paid ("done") only its purchases count.
/// A collection's budget works the same way: what its sub-expenses don't
/// use counts in the collection's status until it's paid (marked so, or
/// once all its sub-expenses are).
class ItemTree {
  ItemTree(Iterable<BudgetItem> items)
    : byId = {
        for (final i in items)
          if (i.deletedAt == null) i.id: i,
      } {
    for (final i in byId.values) {
      if (i.parentId != null && byId.containsKey(i.parentId)) {
        (_children[i.parentId!] ??= []).add(i);
      }
    }
  }

  final Map<String, BudgetItem> byId;
  final Map<String, List<BudgetItem>> _children = {};

  Iterable<BudgetItem> get items => byId.values;

  List<BudgetItem> childrenOf(String id) => _children[id] ?? const [];

  bool hasChildren(String id) => _children[id]?.isNotEmpty ?? false;

  BudgetItem? parentOf(BudgetItem item) =>
      item.parentId == null ? null : byId[item.parentId];

  /// 0 for top level, 1 for a sub-expense, 2 for a purchase.
  int depth(BudgetItem item) {
    var d = 0;
    for (var p = parentOf(item); p != null && d < 3; p = parentOf(p)) {
      d++;
    }
    return d;
  }

  /// A sub-expense with purchases under it.
  bool isLine(BudgetItem item) => item.parentId != null && hasChildren(item.id);

  /// An expense bought against a line.
  bool isPurchase(BudgetItem item) => depth(item) == 2;

  /// Whether [item] can hold purchases: a sub-expense of a top-level
  /// collection, not itself a purchase or a collection.
  bool canHoldPurchases(BudgetItem item) =>
      !item.isCollection &&
      depth(item) == 1 &&
      (parentOf(item)?.isCollection ?? false);

  /// The account [item] is paid from: its own, else its line's, else its
  /// collection's.
  String? accountOf(BudgetItem item) {
    var i = item;
    for (var hops = 0; hops < 3; hops++) {
      if (i.accountId != null) return i.accountId;
      final p = parentOf(i);
      if (p == null) return null;
      i = p;
    }
    return i.accountId;
  }

  /// The top-level expense or collection [item] sits under (itself when
  /// top level).
  BudgetItem rootOf(BudgetItem item) {
    var i = item;
    for (var hops = 0; hops < 3; hops++) {
      final p = parentOf(i);
      if (p == null) break;
      i = p;
    }
    return i;
  }

  /// What a line's purchases add up to.
  int usedCents(String lineId) =>
      childrenOf(lineId).fold(0, (s, c) => s + c.amountCents);

  /// The unspent part of an open line or collection (0 once it's done or
  /// fully used). A collection's sub-expenses use what they reserve (see
  /// [reservedCents]).
  int restCents(BudgetItem item) {
    if (item.status == ItemStatus.paid) return 0;
    final int used;
    if (isLine(item)) {
      used = usedCents(item.id);
    } else if (item.isCollection && item.parentId == null) {
      used = childrenOf(item.id).fold(0, (s, c) => s + reservedCents(c));
    } else {
      return 0;
    }
    final rest = item.amountCents - used;
    return rest > 0 ? rest : 0;
  }

  /// What [item] takes from its collection's budget: a line takes its
  /// budget or its purchases, whichever is more, until it's done.
  int reservedCents(BudgetItem item) {
    if (!isLine(item)) return item.amountCents;
    final used = usedCents(item.id);
    if (item.status == ItemStatus.paid) return used;
    return used > item.amountCents ? used : item.amountCents;
  }

  /// Everything that counts toward totals: expenses with nothing under
  /// them, plus the rest of each open line and collection (all of an
  /// empty collection's budget). A collection charged through its
  /// sub-expenses has its rest planned: nothing was charged for it.
  List<Leaf> leaves() => [
    for (final i in items)
      if (!hasChildren(i.id) && !i.isCollection)
        Leaf(
          item: i,
          cents: i.amountCents,
          status: i.status,
          accountId: accountOf(i),
        )
      else if (restCents(i) case final rest when rest > 0)
        Leaf(
          item: i,
          cents: rest,
          status: i.status == ItemStatus.charged
              ? ItemStatus.planned
              : i.status,
          accountId: accountOf(i),
          isRest: true,
        ),
  ];
}
