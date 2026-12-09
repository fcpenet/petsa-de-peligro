import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/tags/data/tag_repository.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late NovemberIds ids;
  late BudgetRepository budget;
  late TagRepository tags;

  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
    budget = BudgetRepository(db);
    tags = TagRepository(db);
  });

  Finder row(String name) => find.byKey(ValueKey('item-${ids.items[name]}'));
  Future<String> idOf(String name) async =>
      (await tags.tags()).singleWhere((t) => t.name == name).id;

  Future<void> typeName(WidgetTester tester, String name) async {
    await tester.enterText(find.byKey(const Key('tag-name')), name);
    await tester.tap(find.byKey(const Key('tag-save')));
    await tester.pumpAndSettle();
  }

  Future<void> menu(WidgetTester tester, String tagId, String action) async {
    await tester.tap(find.byKey(ValueKey('tag-menu-$tagId')));
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(Key(action)));
    await tester.pumpAndSettle();
  }

  group('Tags page', () {
    testWidgets('make tags and subtags, rename, move and delete', (
      tester,
    ) async {
      final router = await pumpApp(tester, db);
      await tester.tap(find.byKey(const Key('nav-tags')));
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/tags');
      expect(find.byKey(const Key('tags-empty')), findsOneWidget);

      // One tap on a suggestion.
      await tester.tap(find.byKey(const Key('suggest-Food')));
      await tester.pumpAndSettle();
      final food = await idOf('Food');
      expect(find.byKey(const Key('tags-empty')), findsNothing);

      await tester.tap(find.byKey(const Key('add-tag')));
      await tester.pumpAndSettle();
      await typeName(tester, 'Alcohol');
      // A duplicate is refused in the dialog.
      await tester.tap(find.byKey(const Key('add-tag')));
      await tester.pumpAndSettle();
      await typeName(tester, 'food');
      expect(find.text('There’s already a tag named “food”'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();

      await tester.tap(find.byKey(ValueKey('add-subtag-$food')));
      await tester.pumpAndSettle();
      expect(find.text('New subtag of Food'), findsOneWidget);
      await typeName(tester, 'Groceries');
      final groceries = await idOf('Groceries');
      expect(find.text('1 subtag · Not used yet'), findsOneWidget);

      await menu(tester, groceries, 'tag-rename');
      await typeName(tester, 'Grocery');
      expect(find.text('Grocery'), findsOneWidget);

      // Move the subtag under Alcohol.
      final alcohol = await idOf('Alcohol');
      await menu(tester, groceries, 'tag-move');
      await tester.tap(find.byKey(ValueKey('move-to-$alcohol')));
      await tester.pumpAndSettle();
      expect(
        (await tags.tags()).singleWhere((t) => t.id == groceries).parentId,
        alcohol,
      );

      // Deleting Alcohol takes its subtag and untags its expense.
      await tags.tagItems([ids.items['QR']!], groceries);
      await tester.pumpAndSettle();
      expect(find.text('1 expense'), findsOneWidget);
      await menu(tester, alcohol, 'tag-delete');
      expect(find.textContaining('Its 1 subtag go too.'), findsOneWidget);
      expect(find.textContaining('1 expense will be untagged'), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-delete')));
      await tester.pumpAndSettle();
      expect((await tags.tags()).map((t) => t.name), ['Food']);
      expect((await budget.item(ids.items['QR']!)).tagId, isNull);
      await closeApp(tester, db);
    });

    testWidgets('on a phone, Tags opens from Charts', (tester) async {
      final router = await pumpApp(
        tester,
        db,
        size: phone,
        location: '/charts/2026-11',
      );
      expect(find.byKey(const Key('nav-tags')), findsNothing);
      await tester.scrollUntilVisible(
        find.byKey(const Key('manage-tags')),
        300,
        scrollable: find.descendant(
          of: find.byKey(const Key('charts-list')),
          matching: find.byType(Scrollable),
        ),
      );
      await tester.tap(find.byKey(const Key('manage-tags')));
      await tester.pumpAndSettle();
      expect(router.routerDelegate.currentConfiguration.uri.path, '/tags');
      expect(find.byType(NavigationBar), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });
  });

  group('expense form', () {
    testWidgets('pick a tag, or make one on the spot', (tester) async {
      final food = await tags.addTag('Food');
      await tags.addTag('Groceries', parentId: food);
      await pumpApp(tester, db);

      await tester.tap(row('QR'));
      await tester.pumpAndSettle();
      await choose(tester, 'field-tag', '› Groceries');
      expect(find.text('Food › Groceries'), findsOneWidget);
      await save(tester);
      expect(
        (await budget.item(ids.items['QR']!)).tagId,
        await idOf('Groceries'),
      );

      // A new tag from the form is picked right away.
      await tester.tap(row('Pru'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(const Key('field-tag-new')));
      await tester.pumpAndSettle();
      await typeName(tester, 'Insurance');
      expect(find.text('Insurance'), findsOneWidget);
      await save(tester);
      expect(
        (await budget.item(ids.items['Pru']!)).tagId,
        await idOf('Insurance'),
      );
      await closeApp(tester, db);
    });

    testWidgets('a sub-expense shows the tag it gets from its collection', (
      tester,
    ) async {
      final food = await tags.addTag('Food');
      await tags.tagItems([ids.misc], food);
      await pumpApp(tester, db);
      await tester.tap(row('sleeve'));
      await tester.pumpAndSettle();
      expect(find.text('Uses Food from Misc'), findsOneWidget);
      expect(find.text('Same as Misc'), findsOneWidget);
      await save(tester);
      expect((await budget.item(ids.items['sleeve']!)).tagId, isNull);
      await closeApp(tester, db);
    });
  });

  group('Charts › By tag', () {
    testWidgets('totals per tag, filtered by status, subtags on tap', (
      tester,
    ) async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final bills = await tags.addTag('Bills');
      await tags.tagItems([ids.items['Basic']!], groceries); // 8,000 paid
      await tags.tagItems([ids.items['QR']!], food); // 280 planned
      await tags.tagItems([ids.items['Rent']!], bills); // 25,000 paid
      await pumpApp(tester, db, location: '/charts/2026-11');
      final card = find.byKey(const Key('chart-tags'));
      await tester.scrollUntilVisible(
        card,
        300,
        scrollable: find.descendant(
          of: find.byKey(const Key('charts-list')),
          matching: find.byType(Scrollable),
        ),
      );
      String rowText(String key) => tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(Key(key)),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .join(' | ');

      expect(rowText('tag-row-$bills'), contains('₱25,000.00'));
      expect(rowText('tag-row-$food'), contains('₱8,280.00'));
      // Untagged: everything else (₱53,480 in all).
      expect(rowText('tag-row-none'), contains('₱20,200.00'));

      // Only paid.
      for (final s in ['planned', 'allotted', 'charged']) {
        await tester.tap(find.byKey(Key('tag-status-$s')));
        await tester.pumpAndSettle();
      }
      expect(find.text('₱36,549.00 in paid'), findsOneWidget);
      expect(rowText('tag-row-$food'), contains('₱8,000.00'));

      // Food opens to show Groceries and what's tagged Food itself.
      await tester.tap(find.byKey(const Key('tag-status-planned')));
      await tester.pumpAndSettle();
      expect(find.byKey(Key('tag-sub-$food-$groceries')), findsNothing);
      await tester.tap(find.byKey(Key('tag-row-$food')));
      await tester.pumpAndSettle();
      expect(rowText('tag-sub-$food-$groceries'), contains('₱8,000.00'));
      expect(rowText('tag-sub-$food-own'), contains('Just Food'));
      expect(rowText('tag-sub-$food-own'), contains('₱280.00'));
      await closeApp(tester, db);
    });
  });
}
