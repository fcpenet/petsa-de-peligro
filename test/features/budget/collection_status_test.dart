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

  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
    repo = BudgetRepository(db);
  });

  Future<void> tapKey(WidgetTester tester, String key) async {
    await tester.tap(find.byKey(Key(key)));
    await tester.pumpAndSettle();
  }

  testWidgets('a collection can be marked allotted from its form', (
    tester,
  ) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(ValueKey('item-${ids.misc}')));
    await tester.pumpAndSettle();
    expect(find.text('Edit collection'), findsOneWidget);
    expect(find.byKey(const Key('status-charged')), findsNothing);
    await tapKey(tester, 'status-allotted');
    expect(find.textContaining('new ones start allotted'), findsOneWidget);
    await save(tester);

    expect((await repo.item(ids.misc)).status, ItemStatus.allotted);
    // The planned sub-expense is set aside too; the paid one stays paid.
    expect((await repo.item(ids.items['sleeve']!)).status, ItemStatus.allotted);
    expect(
      (await repo.item(ids.items['dental pliers']!)).status,
      ItemStatus.paid,
    );
    await closeApp(tester, db);
  });

  testWidgets('a new collection can start allotted', (tester) async {
    await pumpApp(tester, db);
    await tapKey(tester, 'add-expense');
    await tapKey(tester, 'field-collection');
    await tester.enterText(find.byKey(const Key('field-name')), 'Groceries');
    await tester.enterText(find.byKey(const Key('field-amount')), '5000');
    await tapKey(tester, 'status-allotted');
    await save(tester);

    final groceries = (await repo.itemsFor(ids.monthId))
        .singleWhere((i) => i.name == 'Groceries');
    expect(groceries.status, ItemStatus.allotted);
    await closeApp(tester, db);
  });

  testWidgets('what is added to an allotted collection starts allotted', (
    tester,
  ) async {
    await repo.setStatus(ids.misc, ItemStatus.allotted);
    await pumpApp(tester, db);
    await tester.ensureVisible(find.byKey(ValueKey('add-to-${ids.misc}')));
    await tapKey(tester, 'add-to-${ids.misc}');
    expect(find.textContaining('waiting to be paid'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('field-name')), 'batteries');
    await tester.enterText(find.byKey(const Key('field-amount')), '120');
    await save(tester);

    final added = (await repo.itemsFor(ids.monthId))
        .singleWhere((i) => i.name == 'batteries');
    expect(added.status, ItemStatus.allotted);
    // So the collection doesn't fall back to planned.
    expect((await repo.item(ids.misc)).status, ItemStatus.allotted);
    await closeApp(tester, db);
  });

  testWidgets('leaving the status alone keeps it', (tester) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(ValueKey('item-${ids.misc}')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('field-name')), 'Misc stuff');
    await save(tester);
    final misc = await repo.item(ids.misc);
    expect(misc.name, 'Misc stuff');
    expect(misc.status, ItemStatus.planned);
    await closeApp(tester, db);
  });

  testWidgets('a collection says what of its budget is unused', (tester) async {
    await pumpApp(tester, db);
    String tip() => tester
        .widget<StatusButton>(find.byKey(ValueKey('paid-${ids.misc}')))
        .tooltip;
    expect(
      tip(),
      '₱1,354.74 of the budget isn’t used yet and counts as remaining. '
      'Tap to pay everything in it and mark it done.',
    );
    await repo.setStatus(ids.misc, ItemStatus.allotted);
    await tester.pumpAndSettle();
    expect(tip(), contains('counts as allotted'));
    await closeApp(tester, db);
  });
}
