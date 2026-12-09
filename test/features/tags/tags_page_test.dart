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
      await tags.setTags([ids.items['QR']!], [groceries]);
      await tester.pumpAndSettle();
      expect(find.text('1 expense'), findsOneWidget);
      await menu(tester, alcohol, 'tag-delete');
      expect(find.textContaining('Its 1 subtag go too.'), findsOneWidget);
      expect(find.textContaining('It comes off 1 expense'), findsOneWidget);
      await tester.tap(find.byKey(const Key('confirm-delete')));
      await tester.pumpAndSettle();
      expect((await tags.tags()).map((t) => t.name), ['Food']);
      expect((await budget.item(ids.items['QR']!)).tagIds, isEmpty);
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
    testWidgets('pick several tags, or make one on the spot', (tester) async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final alcohol = await tags.addTag('Alcohol');
      await pumpApp(tester, db);

      await tester.tap(row('QR'));
      await tester.pumpAndSettle();
      expect(find.text('Food › Groceries'), findsOneWidget);
      await tester.tap(find.byKey(ValueKey('tag-chip-$groceries')));
      await tester.pump();
      await tester.tap(find.byKey(ValueKey('tag-chip-$alcohol')));
      await tester.pump();
      await save(tester);
      expect((await budget.item(ids.items['QR']!)).tagIds, [
        groceries,
        alcohol,
      ]);

      // Untick one, and a new tag from the form is added right away.
      await tester.tap(row('QR'));
      await tester.pumpAndSettle();
      await tester.tap(find.byKey(ValueKey('tag-chip-$groceries')));
      await tester.pump();
      await tester.tap(find.byKey(const Key('field-tag-new')));
      await tester.pumpAndSettle();
      await typeName(tester, 'Snacks');
      final snacks = await idOf('Snacks');
      expect(
        tester
            .widget<FilterChip>(find.byKey(ValueKey('tag-chip-$snacks')))
            .selected,
        isTrue,
      );
      await save(tester);
      expect((await budget.item(ids.items['QR']!)).tagIds, [alcohol, snacks]);
      await closeApp(tester, db);
    });

    testWidgets('a sub-expense shows the tags it gets from its collection', (
      tester,
    ) async {
      final food = await tags.addTag('Food');
      final misc = await tags.addTag('Misc');
      await tags.setTags([ids.misc], [misc, food]);
      await pumpApp(tester, db);
      await tester.tap(row('sleeve'));
      await tester.pumpAndSettle();
      expect(find.text('Uses Food + Misc from Misc'), findsOneWidget);
      await save(tester);
      expect((await budget.item(ids.items['sleeve']!)).tagIds, isEmpty);
      await closeApp(tester, db);
    });

    testWidgets('the tag chips fit on a phone', (tester) async {
      for (final name in ['Food', 'Alcohol', 'Transpo', 'Bills', 'Health']) {
        await tags.addTag(name);
      }
      await tags.addTag('Dining out', parentId: await idOf('Food'));
      await pumpApp(tester, db, size: const Size(360, 2400));
      await tester.tap(find.byKey(const Key('add-expense')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.byKey(const Key('field-tag')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });
  });

  group('Charts › By tag', () {
    Finder scrollable() => find.descendant(
      of: find.byKey(const Key('charts-list')),
      matching: find.byType(Scrollable),
    );

    testWidgets('a slice per combination, filtered by tag and status', (
      tester,
    ) async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final bills = await tags.addTag('Bills');
      final alcohol = await tags.addTag('Alcohol');
      // 8,000 paid.
      await tags.setTags([ids.items['Basic']!], [groceries, alcohol]);
      await tags.setTags([ids.items['QR']!], [food]); // 280 planned
      await tags.setTags([ids.items['Rent']!], [bills]); // 25,000 paid
      await tags.setTags([ids.items['Pru']!], [alcohol, food]); // 2,000
      await pumpApp(tester, db, location: '/charts/2026-11');
      final card = find.byKey(const Key('chart-tags'));
      await tester.scrollUntilVisible(card, 300, scrollable: scrollable());
      expect(find.byKey(const Key('tags-donut')), findsOneWidget);
      String rowText(String key) => tester
          .widgetList<Text>(
            find.descendant(
              of: find.byKey(Key(key)),
              matching: find.byType(Text),
            ),
          )
          .map((t) => t.data)
          .join(' | ');
      final foodAlcohol = '$food+$alcohol';

      expect(rowText('tag-row-$bills'), contains('₱25,000.00'));
      expect(rowText('tag-row-$foodAlcohol'), contains('Food + Alcohol'));
      expect(rowText('tag-row-$foodAlcohol'), contains('₱10,000.00'));
      expect(rowText('tag-row-$food'), contains('₱280.00'));
      // Untagged: the rest (₱53,480 in all), nothing counted twice.
      expect(rowText('tag-row-none'), contains('₱18,200.00'));

      // Food + Alcohol opens to Groceries + Alcohol and itself.
      await tester.tap(find.byKey(Key('tag-row-$foodAlcohol')));
      await tester.pumpAndSettle();
      expect(
        rowText('tag-sub-$foodAlcohol-$groceries+$alcohol'),
        contains('Groceries + Alcohol'),
      );
      expect(
        rowText('tag-sub-$foodAlcohol-$foodAlcohol'),
        contains('Just Food + Alcohol'),
      );

      // Only Food: both slices with Food in them, no Untagged.
      await tester.ensureVisible(find.byKey(Key('tag-filter-$food')));
      await tester.tap(find.byKey(Key('tag-filter-$food')));
      await tester.pumpAndSettle();
      expect(find.text('₱10,280.00 with Food in all statuses'), findsOneWidget);
      expect(find.byKey(Key('tag-row-$bills')), findsNothing);
      expect(find.byKey(const Key('tag-row-none')), findsNothing);
      expect(find.byKey(Key('tag-row-$food')), findsOneWidget);

      // Food or Bills, paid only.
      await tester.tap(find.byKey(Key('tag-filter-$bills')));
      await tester.pumpAndSettle();
      for (final s in ['planned', 'allotted', 'charged']) {
        await tester.tap(find.byKey(Key('tag-status-$s')));
        await tester.pumpAndSettle();
      }
      expect(
        find.text('₱33,000.00 with Food or Bills in paid'),
        findsOneWidget,
      );
      expect(find.byKey(Key('tag-row-$food')), findsNothing, reason: 'planned');
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });

    testWidgets('fits on a phone', (tester) async {
      final food = await tags.addTag('Food');
      final misc = await tags.addTag('Miscellaneous household things');
      await tags.setTags([ids.items['Basic']!], [food, misc]);
      await pumpApp(
        tester,
        db,
        size: const Size(360, 2400),
        location: '/charts/2026-11',
      );
      await tester.scrollUntilVisible(
        find.byKey(const Key('tags-legend')),
        300,
        scrollable: scrollable(),
      );
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });
  });
}
