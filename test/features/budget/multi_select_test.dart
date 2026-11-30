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

  String id(String name) => ids.items[name]!;
  Finder row(String name) => find.byKey(ValueKey('item-${id(name)}'));
  Future<ItemStatus> status(String name) async =>
      (await repo.item(id(name))).status;

  group('repository', () {
    tearDown(() => db.close());

    test('setStatusMany changes each one', () async {
      final n = await repo.setStatusMany([
        id('UB Loan'),
        id('Pru'),
      ], ItemStatus.paid);
      expect(n, 2);
      expect(await status('UB Loan'), ItemStatus.paid);
      expect(await status('Pru'), ItemStatus.paid);
    });

    test('charged skips what is not on a card', () async {
      final n = await repo.setStatusMany([
        id('Electric'),
        id('UB Loan'),
      ], ItemStatus.charged);
      expect(n, 1);
      expect(await status('Electric'), ItemStatus.charged);
      expect(await status('UB Loan'), ItemStatus.planned);
    });

    test(
      'deleteItems skips sub-expenses already gone with their collection',
      () async {
        final n = await repo.deleteItems([ids.misc, id('sleeve'), id('QR')]);
        expect(n, 2);
        final left = await repo.itemsFor(ids.monthId);
        expect(left.any((i) => i.id == id('sleeve')), isFalse);
        expect(left.any((i) => i.id == id('QR')), isFalse);
      },
    );
  });

  group('status button', () {
    testWidgets('shows the status and explains the tap', (tester) async {
      await pumpApp(tester, db);
      StatusButton button(String name) =>
          tester.widget(find.byKey(ValueKey('paid-${id(name)}')));
      expect(button('Rent').status, ItemStatus.paid);
      expect(button('Rent').tooltip, 'Paid. Tap to mark allotted.');
      expect(
        button('Electric').tooltip,
        'Planned: no money set aside yet. Tap to mark charged.',
      );
      expect(button('UB Loan').next, ItemStatus.paid);

      await tester.tap(find.byKey(ValueKey('paid-${id('UB Loan')}')));
      await tester.pumpAndSettle();
      expect(await status('UB Loan'), ItemStatus.paid);
      expect(button('UB Loan').status, ItemStatus.paid);
      await closeApp(tester, db);
    });
  });

  group('selecting', () {
    testWidgets('long press starts, taps add, the bar marks them all', (
      tester,
    ) async {
      await pumpApp(tester, db);
      expect(find.byKey(const Key('selection-bar')), findsNothing);

      await tester.longPress(row('UB Loan'));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('selection-bar')), findsOneWidget);
      expect(find.byKey(const Key('add-expense')), findsNothing);
      // Rows now show checkboxes; a tap picks instead of opening the form.
      expect(find.byKey(ValueKey('select-${id('Pru')}')), findsOneWidget);
      await tester.tap(row('Pru'));
      await tester.pumpAndSettle();
      expect(find.byType(Dialog), findsNothing);
      expect(
        find.text('2 selected\n₱9,000.00', findRichText: true),
        findsOneWidget,
      );
      // Nothing selected is on a card.
      expect(find.byKey(const Key('selected-charged')), findsNothing);

      await tester.tap(find.byKey(const Key('selected-paid')));
      await tester.pumpAndSettle();
      expect(await status('UB Loan'), ItemStatus.paid);
      expect(await status('Pru'), ItemStatus.paid);
      expect(find.byKey(const Key('selection-bar')), findsNothing);
      expect(find.text('Marked 2 as paid'), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('tapping a picked one unpicks it; none left ends it', (
      tester,
    ) async {
      await pumpApp(tester, db);
      await tester.longPress(row('QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('select-${id('QR')}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('selection-bar')), findsNothing);
      expect(find.byKey(ValueKey('paid-${id('QR')}')), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('charged applies to the card ones only', (tester) async {
      await pumpApp(tester, db);
      await tester.longPress(row('Electric'));
      await tester.pumpAndSettle();
      await tester.tap(row('QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('selected-charged')));
      await tester.pumpAndSettle();
      expect(await status('Electric'), ItemStatus.charged);
      expect(await status('QR'), ItemStatus.planned);
      expect(
        find.text('Marked 1 as charged · 1 not on a card'),
        findsOneWidget,
      );
      await closeApp(tester, db);
    });

    testWidgets('delete asks first', (tester) async {
      await pumpApp(tester, db);
      await tester.longPress(row('QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('selected-delete')));
      await tester.pumpAndSettle();
      expect(find.text('Delete 1 expense?'), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-delete-selected')));
      await tester.pumpAndSettle();
      expect(row('QR'), findsNothing);
      expect(find.text('Deleted 1 expense'), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('close clears the selection', (tester) async {
      await pumpApp(tester, db);
      await tester.longPress(row('QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('selection-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('selection-bar')), findsNothing);
      expect(find.byKey(const Key('add-expense')), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('fits a phone', (tester) async {
      await pumpApp(tester, db, size: const Size(360, 2400));
      await tester.ensureVisible(find.byKey(const Key('filter-unpaid')));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('filter-unpaid')));
      await tester.pumpAndSettle(); // opens the collapsed cards
      await tester.scrollUntilVisible(
        row('Electric'),
        300,
        scrollable: find
            .descendant(
              of: find.byKey(const Key('budget-list')),
              matching: find.byType(Scrollable),
            )
            .first,
      );
      await tester.ensureVisible(row('Electric'));
      await tester.pumpAndSettle();
      await tester.longPress(row('Electric'));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);
      expect(find.byKey(const Key('selected-charged')), findsOneWidget);
      await closeApp(tester, db);
    });
  });
}
