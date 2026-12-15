import '../../../core/db/database.dart';
import 'budget_calculator.dart';
import 'item_tree.dart';

/// Where the money of a month, an account or the collections stands:
/// [budgetCents] = [paidCents] + [chargedCents] (on a card, bill not paid)
/// + [allottedCents] (set aside, not paid yet) + [remainingCents] (no money
/// set aside yet: still planned).
class Breakdown {
  const Breakdown({
    required this.paidCents,
    required this.unpaidCents,
    required this.plannedCents,
    required this.chargedCents,
    this.receivedCents,
  });

  factory Breakdown.ofMonth(MonthTotals t) => Breakdown(
    paidCents: t.paidCents,
    unpaidCents: t.remainingCents,
    plannedCents: t.plannedCents,
    chargedCents: t.chargedCents,
    receivedCents: t.receivedCents,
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

  /// Unpaid, with the money already set aside (not charged to a card).
  int get allottedCents => unpaidCents - plannedCents - chargedCents;

  /// No money set aside yet (still planned): budget less allotted, charged
  /// and paid.
  int get remainingCents => plannedCents;

  /// Income that arrived; only known for the whole month.
  final int? receivedCents;

  /// Received money not set aside or spent: received less allotted,
  /// charged and paid. Null when [receivedCents] isn't known.
  int? get unallottedCents => receivedCents == null
      ? null
      : receivedCents! - allottedCents - chargedCents - paidCents;

  /// What's left of [unallottedCents] once [remainingCents] gets its money;
  /// negative when the money received so far falls short.
  int? get spareCents =>
      unallottedCents == null ? null : unallottedCents! - remainingCents;
}
