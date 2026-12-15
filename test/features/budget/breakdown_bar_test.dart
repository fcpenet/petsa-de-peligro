import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late NovemberIds ids;

  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
  });

  String? text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data;

  testWidgets('the month shows budget, allotted, paid and remaining', (
    tester,
  ) async {
    await BudgetRepository(db)
        .setStatus(ids.items['Pru']!, ItemStatus.allotted);
    await pumpApp(tester, db);
    // Expenses less Misc's unspent ₱1,354.74 budget.
    expect(text(tester, 'breakdown-budget'), '₱53,480.00');
    expect(text(tester, 'breakdown-allotted'), '₱2,000.00');
    expect(text(tester, 'breakdown-paid'), '₱36,549.00');
    expect(text(tester, 'stat-Remaining'), '₱14,931.00');
    await closeApp(tester, db);
  });

  testWidgets('unallotted is what was received less allotted and paid', (
    tester,
  ) async {
    final repo = BudgetRepository(db);
    await repo.setStatus(ids.items['Pru']!, ItemStatus.allotted);
    await repo.addTopUp(
      incomeId: ids.salary,
      amountCents: php(50000),
      receivedAt: DateTime(2026, 11, 15),
    );
    await pumpApp(tester, db);
    // 50,000 − 2,000 allotted − 36,549 paid.
    expect(text(tester, 'stat-Unallotted'), '₱11,451.00');
    // 14,931 still needs money (with Misc's unused budget).
    expect(
      text(tester, 'stat-Unallotted-note'),
      '₱3,480.00 short for remaining',
    );

    await repo.addTopUp(
      incomeId: ids.salary,
      amountCents: php(5000),
      receivedAt: DateTime(2026, 11, 30),
    );
    await tester.pumpAndSettle();
    expect(text(tester, 'stat-Unallotted'), '₱16,451.00');
    expect(
      text(tester, 'stat-Unallotted-note'),
      '₱1,520.00 spare after remaining',
    );
    await closeApp(tester, db);
  });

  testWidgets('follows the account shown', (tester) async {
    await BudgetRepository(db)
        .setStatus(ids.items['Pru']!, ItemStatus.allotted);
    await pumpApp(tester, db);
    await tester.tap(find.byKey(Key('nav-account-${ids.accounts['UB']}')));
    await tester.pumpAndSettle();
    expect(text(tester, 'breakdown-budget'), '₱9,000.00');
    expect(text(tester, 'breakdown-allotted'), '₱2,000.00');
    expect(text(tester, 'breakdown-paid'), '₱0.00');
    expect(text(tester, 'stat-Remaining'), '₱7,000.00');
    // Income isn't tracked per account.
    expect(find.byKey(const Key('stat-Unallotted')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('a card shows what is charged and unpaid', (tester) async {
    await pumpApp(tester, db);
    // Nothing charged yet: the month view leaves it out.
    expect(find.byKey(const Key('breakdown-charged')), findsNothing);

    await tester.tap(
      find.byKey(Key('nav-account-${ids.accounts['RCBC Card']}')),
    );
    await tester.pumpAndSettle();
    // A card always shows it.
    expect(text(tester, 'breakdown-charged'), '₱0.00');
    expect(text(tester, 'breakdown-paid'), '₱3,000.00'); // Cats

    await BudgetRepository(db)
        .setStatus(ids.items['Electric']!, ItemStatus.charged);
    await tester.pumpAndSettle();
    expect(text(tester, 'breakdown-charged'), '₱6,000.00');
    // Remaining is only what's still planned; the bill shows as Charged.
    expect(text(tester, 'stat-Remaining'), '₱0.00');

    // And the month view shows it once something is charged.
    await tester.tap(find.byKey(const Key('nav-budget')));
    await tester.pumpAndSettle();
    expect(text(tester, 'breakdown-charged'), '₱6,000.00');
    await closeApp(tester, db);
  });

  testWidgets('a card fits a phone with all four figures', (tester) async {
    await BudgetRepository(db)
        .setStatus(ids.items['Electric']!, ItemStatus.charged);
    await pumpApp(
      tester,
      db,
      size: const Size(360, 720),
      location: '/budget/2026-11?account=${ids.accounts['RCBC Card']}',
    );
    expect(find.byKey(const Key('breakdown-charged')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeApp(tester, db);
  });

  testWidgets('fits a phone', (tester) async {
    await pumpApp(tester, db, size: const Size(360, 720));
    expect(find.byKey(const Key('breakdown')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeApp(tester, db);
  });
}
