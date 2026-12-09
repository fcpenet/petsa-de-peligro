import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/domain/budget_calculator.dart';
import 'package:petsa/features/budget/domain/item_tree.dart';
import 'package:petsa/features/budget/domain/status_filter.dart';

final _t = DateTime(2026, 11, 1);

BudgetItem item(
  String id,
  int cents, {
  String? parent,
  String? account,
  ItemStatus status = ItemStatus.allotted,
  bool collection = false,
}) => BudgetItem(
  id: id,
  updatedAt: _t,
  monthId: 'm',
  parentId: parent,
  accountId: account,
  name: id,
  amountCents: cents,
  kind: ItemKind.expense,
  status: status,
  paidAt: status == ItemStatus.paid ? _t : null,
  sortOrder: 0,
  isCollection: collection,
  tagIds: const [],
);

/// Groceries (wallet, 5000): Milk 1000 with two purchases, Eggs 500, and
/// bread bought straight into the collection.
List<BudgetItem> groceries({
  ItemStatus milk = ItemStatus.allotted,
  int secondMilk = 250,
}) => [
  item('Groceries', 5000, account: 'wallet', collection: true),
  item('Milk', 1000, parent: 'Groceries', status: milk),
  item('milk 2L', 250, parent: 'Milk', status: ItemStatus.paid),
  item(
    'milk 1L',
    secondMilk,
    parent: 'Milk',
    account: 'card',
    status: ItemStatus.charged,
  ),
  item('Eggs', 500, parent: 'Groceries', status: ItemStatus.planned),
  item('bread', 120, parent: 'Groceries', status: ItemStatus.paid),
];

void main() {
  group('ItemTree', () {
    final tree = ItemTree(groceries());
    BudgetItem at(String id) => tree.byId[id]!;

    test('knows lines and purchases', () {
      expect(tree.depth(at('milk 2L')), 2);
      expect(tree.isLine(at('Milk')), isTrue);
      expect(tree.isLine(at('Eggs')), isFalse); // nothing bought yet
      expect(tree.isPurchase(at('milk 2L')), isTrue);
      expect(tree.isPurchase(at('bread')), isFalse);
      expect(tree.canHoldPurchases(at('Eggs')), isTrue);
      expect(tree.canHoldPurchases(at('milk 2L')), isFalse);
      expect(tree.canHoldPurchases(at('Groceries')), isFalse);
      expect(tree.rootOf(at('milk 2L')).id, 'Groceries');
    });

    test('a purchase inherits its account two levels up', () {
      expect(tree.accountOf(at('milk 2L')), 'wallet');
      expect(tree.accountOf(at('milk 1L')), 'card');
    });

    test('an open line leaves its rest; a done one none', () {
      expect(tree.usedCents('Milk'), 500);
      expect(tree.restCents(at('Milk')), 500);
      expect(tree.reservedCents(at('Milk')), 1000);
      final done = ItemTree(groceries(milk: ItemStatus.paid));
      expect(done.restCents(done.byId['Milk']!), 0);
      expect(done.reservedCents(done.byId['Milk']!), 500);
    });

    test('an overspent line reserves what was bought', () {
      final over = ItemTree(groceries(secondMilk: 900));
      expect(over.restCents(over.byId['Milk']!), 0);
      expect(over.reservedCents(over.byId['Milk']!), 1150);
    });

    test('leaves are expenses plus open rests', () {
      final leaves = {
        for (final l in tree.leaves()) (l.item.id, l.isRest): l.cents,
      };
      expect(leaves, {
        ('milk 2L', false): 250,
        ('milk 1L', false): 250,
        ('Milk', true): 500,
        ('Eggs', false): 500,
        ('bread', false): 120,
        // Groceries' budget its sub-expenses don't use: 5000 − 1620.
        ('Groceries', true): 3380,
      });
    });

    test('an open collection leaves what its sub-expenses do not use', () {
      expect(tree.restCents(at('Groceries')), 5000 - 1000 - 500 - 120);
      final paid = ItemTree([
        item('Gifts', 3000, account: 'wallet', collection: true),
        item('mug', 450, parent: 'Gifts', status: ItemStatus.paid),
      ]);
      expect(paid.restCents(paid.byId['Gifts']!), 2550); // still allotted
      final done = ItemTree([
        item('Gifts', 3000, collection: true, status: ItemStatus.paid),
      ]);
      expect(done.restCents(done.byId['Gifts']!), 0);
      final empty = ItemTree([
        item('Gifts', 3000, collection: true, status: ItemStatus.planned),
      ]);
      expect(empty.leaves().single.cents, 3000);
      expect(empty.leaves().single.isRest, isTrue);
    });
  });

  group('month totals', () {
    test('the open rest is still to pay, in the line status', () {
      final t = computeMonthTotals(items: groceries(), incomes: const []);
      // milk 1L (charged) + Milk rest + Eggs + Groceries' unused budget.
      expect(t.remainingCents, 250 + 500 + 500 + 3380);
      expect(t.chargedCents, 250);
      // Eggs; the Milk and Groceries rests are allotted.
      expect(t.plannedCents, 500);
      expect(t.paidCents, 250 + 120);
      expect(t.byAccount['wallet']!.remainingCents, 1000 + 3380);
      expect(t.slackCents, 0);
      expect(t.byAccount['card']!.chargedCents, 250);
    });

    test('lines get their own totals', () {
      final t = computeMonthTotals(items: groceries(), incomes: const []);
      final milk = t.byParent['Milk']!;
      expect(milk.budgetCents, 1000);
      expect(milk.usedCents, 500);
      expect(milk.childCount, 2);
      expect(milk.paidCount, 1);
    });

    test('the collection counts an open line in full', () {
      final t = computeMonthTotals(items: groceries(), incomes: const []);
      expect(t.byParent['Groceries']!.usedCents, 1000 + 500 + 120);
      expect(t.allottedCents, 5000);
    });

    test('marking the line done releases its rest', () {
      final t = computeMonthTotals(
        items: groceries(milk: ItemStatus.paid),
        incomes: const [],
      );
      // Milk's rest goes back to Groceries: 5000 − 1120.
      expect(t.remainingCents, 250 + 500 + 3880);
      expect(t.byParent['Groceries']!.usedCents, 500 + 500 + 120);
    });

    test('an overspent line counts what was bought', () {
      final t = computeMonthTotals(
        items: groceries(secondMilk: 900),
        incomes: const [],
      );
      expect(t.byParent['Groceries']!.usedCents, 1150 + 500 + 120);
      expect(t.remainingCents, 900 + 500 + (5000 - 1770));
    });
  });

  group('StatusFilter with lines', () {
    final items = groceries();

    test('a line shows by its purchases or its open rest', () {
      final paid = StatusFilter(items, {ItemStatus.paid});
      expect(paid.childrenOf('Milk').map((i) => i.id), ['milk 2L']);
      expect(paid.matches(items[1]), isTrue); // via milk 2L
      final allotted = StatusFilter(items, {ItemStatus.allotted});
      expect(allotted.matches(items[1]), isTrue); // the rest
      expect(allotted.childrenOf('Milk'), isEmpty);
      expect(allotted.matches(items[0]), isTrue); // Groceries, via Milk
    });

    test('a done line shows only by its purchases', () {
      final done = groceries(milk: ItemStatus.paid);
      final f = StatusFilter(done, {ItemStatus.planned});
      expect(f.matches(done[1]), isFalse);
    });

    test('searching a line finds its purchases', () {
      final f = StatusFilter(items, ItemStatus.values.toSet(), query: 'milk');
      expect(f.childrenOf('Groceries').map((i) => i.id), ['Milk']);
      expect(f.childrenOf('Milk'), hasLength(2));
      final groceriesSearch = StatusFilter(
        items,
        ItemStatus.values.toSet(),
        query: 'groc',
      );
      expect(groceriesSearch.matchesQuery(items[2]), isTrue); // milk 2L
    });

    test('counts include the rest', () {
      expect(StatusFilter.counts(items), {
        ItemStatus.planned: 1, // Eggs
        ItemStatus.allotted: 2, // the Milk and Groceries rests
        ItemStatus.charged: 1,
        ItemStatus.paid: 2,
      });
    });
  });
}
