import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/domain/breakdown.dart';
import 'package:petsa/features/budget/domain/budget_calculator.dart';
import 'package:petsa/features/budget/domain/item_tree.dart';

BudgetItem item(String id, int cents, ItemStatus status) => BudgetItem(
  id: id,
  monthId: 'm',
  name: id,
  amountCents: cents,
  kind: ItemKind.expense,
  status: status,
  sortOrder: 0,
  isCollection: false,
  tagIds: const [],
  updatedAt: DateTime(2026),
);

void main() {
  test('splits leaves into budget, allotted, paid and remaining', () {
    final tree = ItemTree([
      item('a', 100, ItemStatus.planned),
      item('b', 200, ItemStatus.allotted),
      item('c', 400, ItemStatus.charged),
      item('d', 800, ItemStatus.paid),
    ]);
    final b = Breakdown.ofLeaves(tree.leaves());
    expect(b.budgetCents, 1500);
    expect(b.paidCents, 800);
    expect(b.unpaidCents, 700);
    expect(b.allottedCents, 200);
    expect(b.remainingCents, 100, reason: 'only what is still planned');
    expect(b.plannedCents, 100);
    expect(b.chargedCents, 400);
  });

  test('unallotted is received less allotted, charged and paid', () {
    const b = Breakdown(
      paidCents: 800,
      unpaidCents: 700,
      plannedCents: 100,
      chargedCents: 400,
      receivedCents: 1200,
    );
    // 1200 − 200 allotted − 400 charged − 800 paid
    expect(b.unallottedCents, -200);
    expect(b.spareCents, -300); // and 100 is still planned
    expect(Breakdown.ofAccount(null).unallottedCents, isNull);
  });

  test('an account with nothing budgeted is all zeros', () {
    final b = Breakdown.ofAccount(null);
    expect(b.budgetCents, 0);
    expect(b.allottedCents, 0);
  });

  test('reads account totals', () {
    final b = Breakdown.ofAccount(
      const AccountTotals(
        allottedCents: 1000,
        paidCents: 300,
        plannedCents: 200,
        chargedCents: 100,
      ),
    );
    expect(b.budgetCents, 1000);
    expect(b.unpaidCents, 700);
    expect(b.allottedCents, 400);
    expect(b.remainingCents, 200);
  });
}
