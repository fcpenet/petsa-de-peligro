import '../../../core/db/database.dart';
import 'budget_calculator.dart';
import 'item_tree.dart';

/// Where the money of a month, an account or the collections stands:
/// [budgetCents] = [paidCents] + [allottedCents] (set aside, not paid yet)
/// + [remainingCents] (no money set aside yet: planned, or charged to a
/// card).
class Breakdown {
  const Breakdown({
    required this.paidCents,
    required this.unpaidCents,
    required this.plannedCents,
    required this.chargedCents,
  });

  factory Breakdown.ofMonth(MonthTotals t) => Breakdown(
    paidCents: t.paidCents,
    unpaidCents: t.remainingCents,
    plannedCents: t.plannedCents,
    chargedCents: t.chargedCents,
  );

  factory Breakdown.ofAccount(AccountTotals? t) => Breakdown(
    paidCents: t?.paidCents ?? 0,
    unpaidCents: t?.remainingCents ?? 0,
    plannedCents: t?.plannedCents ?? 0,
    chargedCents: t?.chargedCents ?? 0,
  );

  factory Breakdown.ofLeaves(Iterable<Leaf> leaves) {
    int sum(ItemStatus s) => leaves
        .where((l) => l.status == s)
        .fold(0, (total, l) => total + l.cents);
    final paid = sum(ItemStatus.paid);
    return Breakdown(
      paidCents: paid,
      unpaidCents: leaves.fold(0, (s, l) => s + l.cents) - paid,
      plannedCents: sum(ItemStatus.planned),
      chargedCents: sum(ItemStatus.charged),
    );
  }

  final int paidCents;

  /// Not paid yet, whatever the status.
  final int unpaidCents;

  /// Still planned: the money isn't in the account yet.
  final int plannedCents;

  /// Charged to a card, bill not paid yet.
  final int chargedCents;

  /// Everything budgeted (collection budgets not yet spent aren't counted).
  int get budgetCents => paidCents + unpaidCents;

  /// Unpaid, with the money already set aside.
  int get allottedCents => unpaidCents - remainingCents;

  /// No money set aside yet: budget less allotted and paid.
  int get remainingCents => plannedCents + chargedCents;
}
