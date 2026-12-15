import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/core/money.dart';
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
    await BudgetRepository(db)
        .setStatus(ids.items['Electric']!, ItemStatus.charged);
  });

  String tooltipOf(WidgetTester tester, String key) => tester
      .widget<Tooltip>(
        find
            .ancestor(of: find.byKey(Key(key)), matching: find.byType(Tooltip))
            .first,
      )
      .message!;

  /// Pesos in [text], in order.
  List<String> amounts(String text) =>
      RegExp(r'₱[\d,]+\.\d\d').allMatches(text).map((m) => m[0]!).toList();

  int cents(String peso) =>
      (double.parse(peso.substring(1).replaceAll(',', '')) * 100).round();

  testWidgets('Budget page tooltips show the sums with their numbers', (
    tester,
  ) async {
    await pumpApp(tester, db);
    final remaining = tooltipOf(tester, 'stat-Remaining');
    expect(remaining, contains('= Budget'));
    expect(remaining, contains('− Charged ₱6,000.00'));
    // Remaining = Budget − Allotted − Charged − Paid, and it adds up.
    final [result, budget, ...rest] = amounts(remaining).map(cents).toList();
    expect(result, budget - rest.fold(0, (a, b) => a + b));
    expect(
      tester.widget<Text>(find.byKey(const Key('stat-Remaining'))).data,
      formatPeso(result),
    );

    final expenses = tooltipOf(tester, 'stat-Expenses');
    final [total, ...parts] = amounts(expenses).map(cents).toList();
    expect(total, parts.fold(0, (a, b) => a + b));
    await closeApp(tester, db);
  });

  testWidgets('Summary figures say how they’re worked out', (tester) async {
    await pumpApp(tester, db, location: '/summary/2026-11');
    final left = tooltipOf(tester, 'figure-Accounts-Left to pay');
    expect(left, startsWith('Left to pay'));
    final [result, budgeted, paid, ...split] = amounts(left)
        .map(cents)
        .toList();
    expect(result, budgeted - paid);
    expect(result, split.fold(0, (a, b) => a + b));

    final onCard = tooltipOf(tester, 'figure-Credit cards-On card');
    final [total, ...parts] = amounts(onCard).map(cents).toList();
    expect(total, parts.fold(0, (a, b) => a + b));
    await closeApp(tester, db);
  });
}
