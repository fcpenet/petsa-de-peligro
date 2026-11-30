import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/budget/ui/status_button.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late NovemberIds ids;
  late BudgetRepository repo;
  late String milk;

  // Misc (Cash) gets a Milk line of ₱1,000 with one ₱250 purchase.
  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
    repo = BudgetRepository(db);
    milk = await repo.addItem(
      monthId: ids.monthId,
      name: 'Milk',
      amountCents: php(1000),
      parentId: ids.misc,
    );
    await repo.addItem(
      monthId: ids.monthId,
      name: 'milk 2L',
      amountCents: php(250),
      parentId: milk,
      status: ItemStatus.paid,
    );
  });

  String? leftToPay(WidgetTester tester) =>
      tester.widget<Text>(find.byKey(const Key('stat-Remaining'))).data;
  Future<List<BudgetItem>> purchases() async => [
    for (final i in await repo.itemsFor(ids.monthId))
      if (i.parentId == milk) i,
  ];

  testWidgets('a line shows what is bought and what is left', (tester) async {
    await pumpApp(tester, db);
    final line = find.byKey(ValueKey('line-$milk'));
    expect(line, findsOneWidget);
    expect(
      find.descendant(
        of: line,
        matching: find.text('₱250.00 of ₱1,000.00 · 1 purchase'),
      ),
      findsOneWidget,
    );
    expect(
      tester.widget<Text>(find.byKey(ValueKey('line-left-$milk'))).data,
      '₱750.00 left',
    );
    expect(
      find.descendant(of: line, matching: find.text('milk 2L')),
      findsOneWidget,
    );
    await closeApp(tester, db);
  });

  testWidgets('what is left counts until the line is marked done', (
    tester,
  ) async {
    await pumpApp(tester, db);
    // ₱15,576.26 unpaid before, the ₱750 still to buy, and the ₱354.74
    // of Misc no line or expense uses.
    expect(leftToPay(tester), '₱16,681.00');
    final button = find.byKey(ValueKey('paid-$milk'));
    expect(
      tester.widget<StatusButton>(button).tooltip,
      '₱750.00 left to spend. Tap to mark done.',
    );

    await tester.tap(button);
    await tester.pumpAndSettle();
    expect((await repo.item(milk)).status, ItemStatus.paid);
    expect(leftToPay(tester), '₱16,681.00');
    expect(
      tester.widget<Text>(find.byKey(ValueKey('line-left-$milk'))).data,
      '₱250.00',
    );
    // The purchase is untouched.
    expect((await purchases()).single.status, ItemStatus.paid);
    await closeApp(tester, db);
  });

  testWidgets('"Add to Milk" records a paid purchase', (tester) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(ValueKey('add-to-$milk')));
    await tester.pumpAndSettle();
    expect(find.text('Add purchase'), findsOneWidget);
    expect(find.textContaining('Paid on'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('field-name')), 'milk 1L');
    await tester.enterText(find.byKey(const Key('field-amount')), '130');
    await save(tester);

    final added = (await purchases()).singleWhere((i) => i.name == 'milk 1L');
    expect(added.status, ItemStatus.paid);
    expect(added.accountId, isNull); // inherits Cash through Misc
    expect(
      tester.widget<Text>(find.byKey(ValueKey('line-left-$milk'))).data,
      '₱620.00 left',
    );
    await closeApp(tester, db);
  });

  testWidgets('the For picker offers lines as Collection › Line', (
    tester,
  ) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(const Key('add-expense')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('type-sub')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('field-parent')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Misc › Milk').last);
    await tester.pumpAndSettle();
    expect(find.textContaining('Paid on'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('field-name')), 'oat milk');
    await tester.enterText(find.byKey(const Key('field-amount')), '180');
    await save(tester);

    final added = (await purchases()).singleWhere((i) => i.name == 'oat milk');
    expect(added.status, ItemStatus.paid);
    await closeApp(tester, db);
  });

  testWidgets('a sub-expense with nothing bought offers "Add a purchase"', (
    tester,
  ) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(ValueKey('item-${ids.items['sleeve']}')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const Key('add-purchase')));
    await tester.pumpAndSettle();
    expect(find.text('Add purchase'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('a line is edited as a line', (tester) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(ValueKey('item-$milk')));
    await tester.pumpAndSettle();
    expect(find.text('Add a purchase · 1 so far'), findsOneWidget);
    expect(find.textContaining('Open: what’s left'), findsOneWidget);
    expect(find.byKey(const Key('status-charged')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('purchases can be picked for changing many at once', (
    tester,
  ) async {
    await pumpApp(tester, db);
    final purchase = (await purchases()).single;
    await tester.longPress(find.byKey(ValueKey('item-${purchase.id}')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('selection-bar')), findsOneWidget);
    await tester.tap(find.byKey(const Key('selected-allotted')));
    await tester.pumpAndSettle();
    expect((await repo.item(purchase.id)).status, ItemStatus.allotted);
    await closeApp(tester, db);
  });

  testWidgets('fits a phone', (tester) async {
    await pumpApp(tester, db, size: const Size(360, 2400));
    await tester.tap(find.byKey(const Key('budget-search-toggle')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('budget-search')), 'milk');
    await tester.pumpAndSettle(); // opens the matching cards
    expect(find.byKey(ValueKey('line-$milk')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeApp(tester, db);
  });
}
