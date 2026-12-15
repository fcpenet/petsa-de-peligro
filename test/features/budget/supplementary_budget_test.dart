import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/core/prefs/local_store.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/budget/domain/imported.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late NovemberIds ids;
  late BudgetRepository repo;
  late String supp;

  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
    repo = BudgetRepository(db);
    supp = await repo.addItem(
      monthId: ids.monthId,
      name: 'Supplementary · May Ann',
      amountCents: 0,
      accountId: ids.accounts['RCBC Card'],
      isCollection: true,
      note: '${importedCollectionNotePrefix}MAY ANN P MINA',
    );
    await repo.addItem(
      monthId: ids.monthId,
      name: 'S&R MEMBERSHIP FORT',
      amountCents: 935900,
      parentId: supp,
      status: ItemStatus.charged,
    );
  });

  String text(WidgetTester tester, String key) =>
      tester.widget<Text>(find.byKey(Key(key))).data!;

  testWidgets('the Budget page can leave supplementary charges out, and so '
      'can Summary with the same switch', (tester) async {
    final router = await pumpApp(tester, db);
    expect(text(tester, 'stat-Card bills'), '₱9,359.00');
    final expenses = text(tester, 'stat-Expenses');
    expect(find.byKey(ValueKey('not-counted-$supp')), findsNothing);

    await tester.ensureVisible(find.byKey(const Key('summary-supplementary')));
    await tester.tap(find.byKey(const Key('summary-supplementary')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('stat-Card bills')), findsNothing);
    expect(text(tester, 'stat-Expenses'), isNot(expenses));
    expect(readLocal('petsa.includeSupplementary'), 'false');
    // Still listed, marked.
    expect(find.byKey(ValueKey('not-counted-$supp')), findsOneWidget);
    expect(find.text('S&R MEMBERSHIP FORT'), findsOneWidget);

    // Paying the card's bill settles every charge, so it shows them all.
    router.go('/budget/2026-11?account=${ids.accounts['RCBC Card']}');
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('summary-supplementary')), findsOneWidget);
    expect(find.text('₱9,359.00 charged, bill not paid yet'), findsOneWidget);
    expect(text(tester, 'breakdown-charged'), '₱0.00');

    // The same switch on Summary.
    router.go('/summary/2026-11');
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<CheckboxListTile>(
            find.byKey(const Key('summary-supplementary')),
          )
          .value,
      isFalse,
    );
    await tester.tap(find.byKey(const Key('summary-supplementary')));
    await tester.pumpAndSettle();
    router.go('/budget/2026-11');
    await tester.pumpAndSettle();
    expect(text(tester, 'stat-Card bills'), '₱9,359.00');
    expect(find.byKey(ValueKey('not-counted-$supp')), findsNothing);
    await closeApp(tester, db);
  });

  testWidgets('no switch without supplementary charges', (tester) async {
    await repo.deleteItem(supp);
    await pumpApp(tester, db);
    expect(find.byKey(const Key('summary-supplementary')), findsNothing);
    await closeApp(tester, db);
  });
}
