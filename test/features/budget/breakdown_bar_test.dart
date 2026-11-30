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

  testWidgets('the month shows budget, allotted, paid and left to pay', (
    tester,
  ) async {
    await BudgetRepository(db)
        .setStatus(ids.items['Pru']!, ItemStatus.allotted);
    await pumpApp(tester, db);
    // Expenses less Misc's unspent ₱1,354.74 budget.
    expect(text(tester, 'breakdown-budget'), '₱52,125.26');
    expect(text(tester, 'breakdown-allotted'), '₱2,000.00');
    expect(text(tester, 'breakdown-paid'), '₱36,549.00');
    expect(text(tester, 'stat-Left to pay'), '₱15,576.26');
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
    expect(text(tester, 'stat-Left to pay'), '₱9,000.00');
    await closeApp(tester, db);
  });

  testWidgets('fits a phone', (tester) async {
    await pumpApp(tester, db, size: const Size(360, 720));
    expect(find.byKey(const Key('breakdown')), findsOneWidget);
    expect(tester.takeException(), isNull);
    await closeApp(tester, db);
  });
}
