import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/budget/domain/item_tree.dart';
import 'package:petsa/features/tags/data/tag_repository.dart';
import 'package:petsa/features/tags/domain/tags.dart';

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

  tearDown(() => db.close());

  Future<TagTree> tree() async => TagTree(await tags.tags());

  group('TagRepository', () {
    test('adds tags and subtags, in order', () async {
      final food = await tags.addTag(' Food ');
      final transpo = await tags.addTag('Transpo');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final dining = await tags.addTag('Dining out', parentId: food);
      final t = await tree();
      expect(t.roots.map((r) => r.id), [food, transpo]);
      expect(t.childrenOf(food).map((c) => c.id), [groceries, dining]);
      expect(t.byId[food]!.name, 'Food');
      expect(t.label(groceries), 'Food › Groceries');
      expect(t.label(food), 'Food');
      expect(t.rootOf(dining)!.id, food);
      expect(t.ordered.map((x) => x.name), [
        'Food',
        'Groceries',
        'Dining out',
        'Transpo',
      ]);
    });

    test('names are needed and unique among siblings', () async {
      final food = await tags.addTag('Food');
      final drinks = await tags.addTag('Drinks');
      expect(() => tags.addTag('  '), throwsA(isA<BudgetException>()));
      expect(() => tags.addTag('x' * 41), throwsA(isA<BudgetException>()));
      expect(() => tags.addTag('food'), throwsA(isA<BudgetException>()));
      await tags.addTag('Coffee', parentId: food);
      // The same subtag name under another main tag is fine.
      await tags.addTag('Coffee', parentId: drinks);
      expect(
        () => tags.addTag('COFFEE', parentId: food),
        throwsA(isA<BudgetException>()),
      );
      expect(
        () => tags.renameTag(drinks, 'FOOD'),
        throwsA(isA<BudgetException>()),
      );
      await tags.renameTag(drinks, 'Alcohol');
      expect((await tree()).byId[drinks]!.name, 'Alcohol');
    });

    test('two levels only', () async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final transpo = await tags.addTag('Transpo');
      expect(
        () => tags.addTag('Milk', parentId: groceries),
        throwsA(isA<BudgetException>()),
      );
      // A main tag with subtags can't become a subtag.
      expect(
        () => tags.setParent(food, transpo),
        throwsA(isA<BudgetException>()),
      );
      expect(() => tags.setParent(food, food), throwsA(isA<BudgetException>()));
      // Moving a subtag elsewhere, or up to a main tag.
      await tags.setParent(groceries, transpo);
      expect((await tree()).label(groceries), 'Transpo › Groceries');
      await tags.setParent(groceries, null);
      expect((await tree()).roots.map((r) => r.name), [
        'Food',
        'Transpo',
        'Groceries',
      ]);
      // And a main tag without subtags can go under another.
      await tags.setParent(food, transpo);
      expect((await tree()).label(food), 'Transpo › Food');
    });

    test('deleting a tag takes it and its subtags off expenses', () async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final other = await tags.addTag('Bills');
      await tags.setTags([ids.items['Basic']!], [groceries, other]);
      await tags.setTags([ids.items['QR']!], [food]);
      await tags.setTags([ids.items['Rent']!], [other]);
      expect(await tags.watchUsage().first, {groceries: 1, food: 1, other: 2});

      await tags.deleteTag(food);
      expect((await tree()).roots.map((r) => r.id), [other]);
      expect((await budget.item(ids.items['Basic']!)).tagIds, [other]);
      expect((await budget.item(ids.items['QR']!)).tagIds, isEmpty);
      expect((await budget.item(ids.items['Rent']!)).tagIds, [other]);
      expect(await tags.watchUsage().first, {other: 2});
      expect(
        () => tags.renameTag(food, 'Again'),
        throwsA(isA<BudgetException>()),
      );
      // Its name is free again.
      await tags.addTag('Food');
    });

    test('expenses are added and edited with several tags', () async {
      final food = await tags.addTag('Food');
      final alcohol = await tags.addTag('Alcohol');
      final id = await budget.addItem(
        monthId: ids.monthId,
        name: 'Dinner',
        amountCents: 30000,
        tagIds: [food, alcohol, food],
      );
      expect((await budget.item(id)).tagIds, [food, alcohol], reason: 'once');
      await budget.updateItem(id, name: 'Dinner out');
      expect((await budget.item(id)).tagIds, [food, alcohol], reason: 'kept');
      await budget.updateItem(id, tagIds: [alcohol]);
      expect((await budget.item(id)).tagIds, [alcohol]);
      await budget.updateItem(id, tagIds: []);
      expect((await budget.item(id)).tagIds, isEmpty);
      expect(
        () => tags.setTags([id], [food, 'missing']),
        throwsA(isA<BudgetException>()),
      );
      expect((await budget.item(id)).tagIds, isEmpty);
    });
  });

  group('effective tags and the report', () {
    test('sub-expenses use their collection’s tags unless they have their '
        'own', () async {
      final food = await tags.addTag('Food');
      final misc = await tags.addTag('Misc');
      final health = await tags.addTag('Health');
      await tags.setTags([ids.misc], [misc, food]);
      await tags.setTags([ids.items['dental pliers']!], [health]);
      final items = await budget.itemsFor(ids.monthId);
      final t = await tree();
      final itemTree = ItemTree(items);
      BudgetItem named(String n) => items.singleWhere((i) => i.name == n);
      // In display order, whatever order they were picked in.
      expect(effectiveTagIds(named('sleeve'), itemTree, t), [food, misc]);
      // Its own replace the collection's.
      expect(effectiveTagIds(named('dental pliers'), itemTree, t), [health]);
      expect(effectiveTagIds(named('Rent'), itemTree, t), isEmpty);

      // A deleted tag is skipped, so the collection's show through.
      await tags.deleteTag(health);
      final after = await budget.itemsFor(ids.monthId);
      expect(
        effectiveTagIds(
          after.singleWhere((i) => i.name == 'dental pliers'),
          ItemTree(after),
          await tree(),
        ),
        [food, misc],
      );
    });

    test('purchases use their line’s tags, then the collection’s', () async {
      final food = await tags.addTag('Food');
      final milkTag = await tags.addTag('Dairy', parentId: food);
      final groceries = await budget.addItem(
        monthId: ids.monthId,
        name: 'Groceries',
        amountCents: php(5000),
        accountId: ids.accounts['Cash'],
        isCollection: true,
        tagIds: [food],
      );
      final milk = await budget.addItem(
        monthId: ids.monthId,
        name: 'Milk',
        amountCents: php(1000),
        parentId: groceries,
      );
      final carton = await budget.addItem(
        monthId: ids.monthId,
        name: 'milk 2L',
        amountCents: php(250),
        parentId: milk,
        status: ItemStatus.paid,
      );
      var items = await budget.itemsFor(ids.monthId);
      BudgetItem byId(String id) => items.singleWhere((i) => i.id == id);
      expect(effectiveTagIds(byId(carton), ItemTree(items), await tree()), [
        food,
      ]);
      await budget.updateItem(milk, tagIds: [milkTag]);
      items = await budget.itemsFor(ids.monthId);
      expect(effectiveTagIds(byId(carton), ItemTree(items), await tree()), [
        milkTag,
      ]);
    });

    late String food, groceries, bills, alcohol;
    Future<(TagTree, Map<String, TagSpend>)> seedReport() async {
      food = await tags.addTag('Food');
      groceries = await tags.addTag('Groceries', parentId: food);
      bills = await tags.addTag('Bills');
      alcohol = await tags.addTag('Alcohol');
      await tags.addTag('Unused');
      // 8,000 paid.
      await tags.setTags([ids.items['Basic']!], [alcohol, groceries]);
      await tags.setTags([ids.items['QR']!], [food]); // 280 planned
      // Misc's rest 1,354.74 + sleeve 296.26 + dental pliers 549 paid.
      await tags.setTags([ids.misc], [food]);
      await tags.setTags([ids.items['Electric']!], [bills]); // 6,000
      await tags.setTags([ids.items['Rent']!], [bills]); // 25,000 paid
      await tags.setTags([ids.items['Pru']!], [food, alcohol]); // 2,000
      final t = await tree();
      return (t, spendingByTags(await budget.itemsFor(ids.monthId), t));
    }

    String keyOf(List<String> ids) => comboKey(ids);
    List<(String, int)> rows(List<TagSlice> slices) => [
      for (final s in slices) (s.label, s.cents),
    ];

    test('one slice per combination; each expense counts once', () async {
      final (t, spending) = await seedReport();
      final all = tagReport(spending, t, ItemStatus.values.toSet());
      expect(rows(all), [
        ('Bills', php(31000)),
        ('Food + Alcohol', php(8000 + 2000)),
        ('Food', php(280 + 1354.74 + 296.26 + 549)),
        ('Untagged', php(3000 + 7000)), // Cats, UB Loan
      ]);
      expect(all.fold(0, (s, r) => s + r.cents), php(53480));
      expect(all[1].key, keyOf([food, alcohol]));
      expect(all.last.isUntagged, isTrue);

      // Food + Alcohol opens to Groceries + Alcohol and Food + Alcohol.
      expect(all[1].parts.map((p) => (p.key, p.cents)), [
        (keyOf([groceries, alcohol]), php(8000)),
        (keyOf([food, alcohol]), php(2000)),
      ]);
      expect(all[0].parts, isEmpty, reason: 'no subtags in it');
      expect(all[2].parts, isEmpty);

      expect(
        reportedMainTags(
          spending,
          t,
          ItemStatus.values.toSet(),
        ).map((x) => x.name),
        ['Food', 'Bills', 'Alcohol'],
      );
    });

    test('filtering keeps every combination with any of the tags', () async {
      final (t, spending) = await seedReport();
      final statuses = ItemStatus.values.toSet();
      expect(rows(tagReport(spending, t, statuses, anyOf: {alcohol})), [
        ('Food + Alcohol', php(10000)),
      ]);
      expect(rows(tagReport(spending, t, statuses, anyOf: {food})), [
        ('Food + Alcohol', php(10000)),
        ('Food', php(2480)),
      ]);
      expect(rows(tagReport(spending, t, statuses, anyOf: {food, bills})), [
        ('Bills', php(31000)),
        ('Food + Alcohol', php(10000)),
        ('Food', php(2480)),
      ]);

      // And by status.
      expect(rows(tagReport(spending, t, {ItemStatus.paid})), [
        ('Bills', php(25000)),
        ('Food + Alcohol', php(8000)),
        ('Food', php(549)),
        ('Untagged', php(3000)),
      ]);
      expect(tagReport(spending, t, {}), isEmpty);
    });

    test('small slices fold into Other', () async {
      final (t, spending) = await seedReport();
      final folded = tagReport(
        spending,
        t,
        ItemStatus.values.toSet(),
        maxSlices: 2,
      );
      expect(rows(folded), [
        ('Bills', php(31000)),
        ('Other', php(12480)),
        ('Untagged', php(10000)),
      ]);
      expect(folded[1].isOther, isTrue);
      expect(folded[1].parts.map((p) => p.label), ['Food + Alcohol', 'Food']);
    });

    test('only what [include] lets through counts', () async {
      final bills = await tags.addTag('Bills');
      await tags.setTags([ids.items['Rent']!, ids.items['QR']!], [bills]);
      final t = await tree();
      final spending = spendingByTags(
        await budget.itemsFor(ids.monthId),
        t,
        include: (i) => i.name == 'QR',
      );
      expect(spending.keys, [bills]);
      expect(spending[bills]!.perStatus[ItemStatus.planned], php(280));
    });
  });
}
