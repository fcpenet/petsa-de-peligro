import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';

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

  Finder item(String name) => find.byKey(ValueKey('item-${ids.items[name]}'));
  Finder card(String account) =>
      find.byKey(ValueKey('account-section-${ids.accounts[account]}'));
  Finder header(String account) =>
      find.descendant(of: card(account), matching: find.byType(ListTile)).first;

  Future<void> tapJump(WidgetTester tester, String id) async {
    final entry = find.byKey(ValueKey('jump-$id'));
    await tester.scrollUntilVisible(
      entry,
      100,
      scrollable: find.descendant(
        of: find.byKey(const Key('jump-sheet')),
        matching: find.byType(Scrollable),
      ),
    );
    await tester.tap(entry);
  }

  group('collapsible cards (phone)', () {
    testWidgets('start collapsed, showing what is left', (tester) async {
      await pumpApp(tester, db, size: phone);
      expect(card('UB'), findsOneWidget);
      expect(
        find.descendant(
          of: card('UB'),
          matching: find.text('₱9,000.00 remaining'),
        ),
        findsOneWidget,
      );
      expect(item('UB Loan'), findsNothing);
      expect(find.byKey(ValueKey('income-${ids.salary}')), findsNothing);
      await closeApp(tester, db);
    });

    testWidgets('tapping the header opens and closes a card', (tester) async {
      await pumpApp(tester, db, size: phone);
      await tester.tap(header('UB'));
      await tester.pumpAndSettle();
      expect(item('UB Loan'), findsOneWidget);
      expect(item('Rent'), findsNothing); // BPI is still closed

      await tester.tap(header('UB'));
      await tester.pumpAndSettle();
      expect(item('UB Loan'), findsNothing);
      await closeApp(tester, db);
    });

    testWidgets('a status filter opens every card with a match', (
      tester,
    ) async {
      await pumpApp(tester, db, size: phone);
      await tester.tap(find.byKey(const Key('filter-unpaid')));
      await tester.pumpAndSettle();
      expect(item('UB Loan'), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('cards stay open on wide screens', (tester) async {
      await pumpApp(tester, db);
      expect(item('UB Loan'), findsOneWidget);
      expect(find.byKey(const Key('budget-jump')), findsNothing);
      await closeApp(tester, db);
    });
  });

  group('jump to (phone)', () {
    testWidgets('lists the cards and opens the one picked', (tester) async {
      await pumpApp(tester, db, size: phone);
      await tester.tap(find.byKey(const Key('budget-jump')));
      await tester.pumpAndSettle();
      final sheet = find.byKey(const Key('jump-sheet'));
      expect(
        find.descendant(of: sheet, matching: find.text('₱280.00 remaining')),
        findsOneWidget,
      ); // BPI
      expect(find.byKey(const ValueKey('jump-income')), findsOneWidget);

      await tester.tap(find.byKey(ValueKey('jump-${ids.accounts['BPI']}')));
      await tester.pumpAndSettle();
      expect(sheet, findsNothing);
      expect(item('QR').hitTestable(), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('scrolls down to income', (tester) async {
      await pumpApp(tester, db, size: const Size(400, 720));
      await tester.tap(find.byKey(const Key('budget-jump')));
      await tester.pumpAndSettle();
      await tapJump(tester, 'income');
      await tester.pumpAndSettle();
      // Scrolled so the card starts at the top of the list.
      expect(
        tester.getTopLeft(find.byKey(const Key('income-section'))).dy,
        tester.getTopLeft(find.byKey(const Key('budget-list'))).dy,
      );
      expect(
        find.byKey(ValueKey('top-up-${ids.salary}')).hitTestable(),
        findsOneWidget,
      );
      await closeApp(tester, db);
    });
  });

  group('account chips (phone)', () {
    testWidgets('stay pinned while the list scrolls', (tester) async {
      await pumpApp(tester, db, size: const Size(400, 600));
      await tester.tap(find.byKey(const Key('budget-jump')));
      await tester.pumpAndSettle();
      await tapJump(tester, 'income');
      await tester.pumpAndSettle();
      expect(
        find.byKey(const ValueKey('account-chip-all')).hitTestable(),
        findsOneWidget,
      );
      await closeApp(tester, db);
    });

    testWidgets('Income shows just the income', (tester) async {
      final router = await pumpApp(tester, db, size: phone);
      final chip = find.byKey(const ValueKey('account-chip-income'));
      await tester.ensureVisible(chip);
      await tester.pumpAndSettle();
      await tester.tap(chip);
      await tester.pumpAndSettle();
      expect(
        router.routerDelegate.currentConfiguration.uri.toString(),
        '/budget/2026-11?account=income',
      );
      expect(find.byKey(const Key('income-view')), findsOneWidget);
      expect(find.byKey(ValueKey('top-up-${ids.salary}')), findsOneWidget);
      expect(card('UB'), findsNothing);
      expect(find.byKey(const Key('status-filter')), findsNothing);
      await closeApp(tester, db);
    });
  });

  testWidgets('Income is in the side menu on desktop', (tester) async {
    await pumpApp(tester, db);
    await tester.tap(find.byKey(const Key('nav-account-income')));
    await tester.pumpAndSettle();
    expect(find.byKey(const Key('income-view')), findsOneWidget);
    await closeApp(tester, db);
  });

  group('search', () {
    testWidgets('narrows the list to matching names', (tester) async {
      await pumpApp(tester, db, size: phone);
      await tester.tap(find.byKey(const Key('budget-search-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('budget-search')), 'loan');
      await tester.pumpAndSettle();
      expect(item('UB Loan'), findsOneWidget); // opened, though collapsed
      expect(item('Pru'), findsNothing);
      expect(card('BPI'), findsNothing);
      expect(find.text('1 shown · ₱7,000.00'), findsOneWidget);

      await tester.tap(find.byKey(const Key('budget-search-close')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('budget-search')), findsNothing);
      expect(card('BPI'), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('a collection name finds its sub-expenses', (tester) async {
      await pumpApp(tester, db);
      await tester.tap(find.byKey(const Key('budget-search-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('budget-search')), 'misc');
      await tester.pumpAndSettle();
      expect(item('sleeve'), findsOneWidget);
      expect(item('Basic'), findsNothing);
      await closeApp(tester, db);
    });

    testWidgets('nothing found', (tester) async {
      await pumpApp(tester, db);
      await tester.tap(find.byKey(const Key('budget-search-toggle')));
      await tester.pumpAndSettle();
      await tester.enterText(find.byKey(const Key('budget-search')), 'zzz');
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('filter-empty')), findsOneWidget);
      await closeApp(tester, db);
    });
  });
}
