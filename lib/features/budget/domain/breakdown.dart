import '../../../core/db/database.dart';
import 'budget_calculator.dart';
import 'item_tree.dart';

/// Where the money of a month, an account or the collections stands:
/// [budgetCents] is split into [paidCents] and [remainingCents]; of what
/// remains, [allottedCents] is already set aside and [chargedCents] waits
/// on a card bill.
class Breakdown {
  const Breakdown({
    required this.paidCents,
    required this.remainingCents,
    required this.plannedCents,
    required this.chargedCents,
  });

  factory Breakdown.ofMonth(MonthTotals t) => Breakdown(
    paidCents: t.paidCents,
    remainingCents: t.remainingCents,
    plannedCents: t.plannedCents,
    chargedCents: t.chargedCents,
  );

  factory Breakdown.ofAccount(AccountTotals? t) => Breakdown(
    paidCents: t?.paidCents ?? 0,
    remainingCents: t?.remainingCents ?? 0,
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
      remainingCents: leaves.fold(0, (s, l) => s + l.cents) - paid,
      plannedCents: sum(ItemStatus.planned),
      chargedCents: sum(ItemStatus.charged),
    );
  }

  final int paidCents;

  /// Not paid yet, whatever the status ("Left to pay").
  final int remainingCents;

  /// Still planned: the money isn't in the account yet.
  final int plannedCents;

  /// Charged to a card, bill not paid yet.
  final int chargedCents;

  /// Everything budgeted (collection budgets not yet spent aren't counted).
  int get budgetCents => paidCents + remainingCents;

  /// Unpaid, with the money already set aside.
  int get allottedCents => remainingCents - plannedCents - chargedCents;
}
