import 'package:drift/drift.dart' show Value;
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

    test('deleting a tag removes its subtags and untags expenses', () async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final other = await tags.addTag('Bills');
      await tags.tagItems([ids.items['Basic']!], groceries);
      await tags.tagItems([ids.items['QR']!], food);
      await tags.tagItems([ids.items['Rent']!], other);
      expect(await tags.watchUsage().first, {groceries: 1, food: 1, other: 1});

      await tags.deleteTag(food);
      expect((await tree()).roots.map((r) => r.id), [other]);
      expect((await budget.item(ids.items['Basic']!)).tagId, isNull);
      expect((await budget.item(ids.items['QR']!)).tagId, isNull);
      expect((await budget.item(ids.items['Rent']!)).tagId, other);
      expect(
        () => tags.renameTag(food, 'Again'),
        throwsA(isA<BudgetException>()),
      );
      // Its name is free again.
      await tags.addTag('Food');
    });

    test('expenses are added and edited with a tag', () async {
      final food = await tags.addTag('Food');
      final id = await budget.addItem(
        monthId: ids.monthId,
        name: 'Lunch',
        amountCents: 30000,
        tagId: food,
      );
      expect((await budget.item(id)).tagId, food);
      await budget.updateItem(id, name: 'Lunch out');
      expect((await budget.item(id)).tagId, food, reason: 'kept');
      await budget.updateItem(id, tagId: const Value(null));
      expect((await budget.item(id)).tagId, isNull);
      expect(
        () => tags.tagItems([id], 'missing'),
        throwsA(isA<BudgetException>()),
      );
    });
  });

  group('effective tags and the report', () {
    test('sub-expenses use their collection’s tag unless they have their '
        'own', () async {
      final food = await tags.addTag('Food');
      final health = await tags.addTag('Health');
      await tags.tagItems([ids.misc], food);
      await tags.tagItems([ids.items['dental pliers']!], health);
      final items = await budget.itemsFor(ids.monthId);
      final t = await tree();
      final itemTree = ItemTree(items);
      BudgetItem named(String n) => items.singleWhere((i) => i.name == n);
      expect(effectiveTagId(named('sleeve'), itemTree, t), food);
      expect(effectiveTagId(named('dental pliers'), itemTree, t), health);
      expect(effectiveTagId(named('Rent'), itemTree, t), isNull);

      // A deleted tag is skipped, so the collection's shows through.
      await tags.deleteTag(health);
      final after = await budget.itemsFor(ids.monthId);
      expect(
        effectiveTagId(
          after.singleWhere((i) => i.name == 'dental pliers'),
          ItemTree(after),
          await tree(),
        ),
        food,
      );
    });

    test('purchases use their line’s tag, then the collection’s', () async {
      final food = await tags.addTag('Food');
      final milkTag = await tags.addTag('Dairy', parentId: food);
      final groceries = await budget.addItem(
        monthId: ids.monthId,
        name: 'Groceries',
        amountCents: php(5000),
        accountId: ids.accounts['Cash'],
        isCollection: true,
        tagId: food,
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
      expect(effectiveTagId(byId(carton), ItemTree(items), await tree()), food);
      await budget.updateItem(milk, tagId: Value(milkTag));
      items = await budget.itemsFor(ids.monthId);
      expect(
        effectiveTagId(byId(carton), ItemTree(items), await tree()),
        milkTag,
      );
    });

    test('rolls subtags up, filters by status, untagged last', () async {
      final food = await tags.addTag('Food');
      final groceries = await tags.addTag('Groceries', parentId: food);
      final dining = await tags.addTag('Dining out', parentId: food);
      final bills = await tags.addTag('Bills');
      await tags.addTag('Unused');
      await tags.tagItems([ids.items['Basic']!], groceries); // 8,000 paid
      await tags.tagItems([ids.items['QR']!], dining); // 280 planned
      await tags.tagItems([ids.misc], food); // rest 1,354.74 + sleeve 296.26
      await tags.tagItems([ids.items['Electric']!], bills); // 6,000 planned
      await tags.tagItems([ids.items['Rent']!], bills); // 25,000 paid

      final t = await tree();
      final spending = spendingByTag(await budget.itemsFor(ids.monthId), t);
      final all = tagReport(spending, t, ItemStatus.values.toSet());
      expect(all.map((r) => r.tag?.name), ['Bills', 'Food', null]);
      expect(all[0].cents, php(31000));
      expect(all[0].subtags, isEmpty);
      final foodRow = all[1];
      // Groceries 8,000 + Dining 280 + Misc (1,354.74 + 296.26) +
      // dental pliers (549, in Misc) all count under Food.
      expect(foodRow.cents, php(8000 + 280 + 1354.74 + 296.26 + 549));
      expect(foodRow.subtags.map((r) => r.tag?.name), [
        'Groceries',
        'Dining out',
        null, // tagged Food itself
      ]);
      expect(foodRow.subtags.last.cents, php(1354.74 + 296.26 + 549));
      // Untagged: Cats, UB Loan, Pru.
      expect(all.last.cents, php(3000 + 7000 + 2000));
      expect(all.fold(0, (s, r) => s + r.cents), php(53480));

      final paid = tagReport(spending, t, {ItemStatus.paid});
      expect(paid.map((r) => (r.tag?.name, r.cents)), [
        ('Bills', php(25000)),
        ('Food', php(8000 + 549)),
        (null, php(3000)),
      ]);
      expect(tagReport(spending, t, {}), isEmpty);
    });

    test('only what [include] lets through counts', () async {
      final bills = await tags.addTag('Bills');
      await tags.tagItems([ids.items['Rent']!, ids.items['QR']!], bills);
      final t = await tree();
      final spending = spendingByTag(
        await budget.itemsFor(ids.monthId),
        t,
        include: (i) => i.name == 'QR',
      );
      expect(spending.keys, [bills]);
      expect(spending[bills]![ItemStatus.planned], php(280));
    });
  });
}
