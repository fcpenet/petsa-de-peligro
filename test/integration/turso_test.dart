// Runs the repository suite against a real Turso database.
//
//   flutter test test/integration/turso_test.dart --dart-define-from-file=.env.test.local
//   flutter test test/integration/turso_test.dart --platform chrome --dart-define-from-file=.env.test.local
//
// Uses TURSO_TEST_URL / TURSO_TEST_TOKEN (separate from the app's settings)
// and is skipped when they are not defined. Every test wipes and recreates
// the schema, so never point it at the database the app uses.
import 'package:drift/drift.dart' hide isNull, isNotNull;
import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/core/db/turso/turso_database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/tags/data/tag_repository.dart';

import '../features/budget/budget_repository_suite.dart';
import '../helpers/units.dart';

const _url = String.fromEnvironment('TURSO_TEST_URL');
const _token = String.fromEnvironment('TURSO_TEST_TOKEN');
const _configured = _url != '' && _token != '';

const _tables = [
  'tags',
  'templates',
  'transfers',
  'items',
  'income_top_ups',
  'incomes',
  'accounts',
  'institutions',
  'months',
];

Future<AppDatabase> openFreshTursoDatabase() async {
  driftRuntimeOptions.dontWarnAboutMultipleDatabases = true;
  final db = AppDatabase(TursoDatabase(url: _url, authToken: _token));
  await db.customSelect('SELECT 1').get(); // opens and runs migrations
  await db.batch((b) {
    for (final table in _tables) {
      b.customStatement('DROP TABLE IF EXISTS $table');
    }
  });
  await db.createMigrator().createAll();
  return db;
}

void main() {
  group('Turso', () {
    budgetRepositoryTests(openFreshTursoDatabase);

    test('version 9 tags carry over; several tags per expense', () async {
      final fresh = await openFreshTursoDatabase();
      final month = await BudgetRepository(fresh).ensureMonth('2026-11');
      final rent = await BudgetRepository(fresh)
          .addItem(monthId: month.id, name: 'Rent', amountCents: php(25000));
      final food = await TagRepository(fresh).addTag('Food');
      // Back to version 9: one tag_id per expense.
      await fresh.customStatement('ALTER TABLE items DROP COLUMN tag_ids');
      await fresh.customStatement('ALTER TABLE items ADD COLUMN tag_id TEXT');
      await fresh.customStatement('UPDATE items SET tag_id = ? WHERE id = ?', [
        food,
        rent,
      ]);
      await fresh.customStatement(
        'UPDATE __drift_user_version SET user_version = 9',
      );
      await fresh.close();

      final db = AppDatabase(TursoDatabase(url: _url, authToken: _token));
      addTearDown(db.close);
      final budget = BudgetRepository(db);
      final tags = TagRepository(db);
      expect((await budget.item(rent)).tagIds, [food]);

      final bills = await tags.addTag('Bills');
      await tags.setTags([rent], [bills, food]);
      expect((await budget.item(rent)).tagIds, [bills, food]);
      expect(await tags.watchUsage().first, {bills: 1, food: 1});
      await tags.deleteTag(food);
      expect((await budget.item(rent)).tagIds, [bills]);
    });

    test('latency of common operations', () async {
      final db = await openFreshTursoDatabase();
      addTearDown(db.close);
      final repo = BudgetRepository(db);

      Future<T> timed<T>(String label, Future<T> Function() op) async {
        final sw = Stopwatch()..start();
        final result = await op();
        // ignore: avoid_print
        print('  ${label.padRight(36)} ${sw.elapsedMilliseconds} ms');
        return result;
      }

      final month = await timed(
        'ensureMonth (new)',
        () => repo.ensureMonth('2026-11'),
      );
      await timed('ensureMonth (existing)', () => repo.ensureMonth('2026-11'));
      final cash = await AccountRepository(db)
          .createAccount(name: 'Cash', type: AccountType.cash);
      final misc = await timed(
        'addItem (top level)',
        () => repo.addItem(
          monthId: month.id,
          name: 'Misc',
          amountCents: php(5000),
          accountId: cash,
          isCollection: true,
        ),
      );
      final children = <String>[];
      for (var i = 0; i < 5; i++) {
        children.add(
          await timed(
            'addItem (sub-expense)',
            () => repo.addItem(
              monthId: month.id,
              name: 'child $i',
              amountCents: php(100),
              parentId: misc,
            ),
          ),
        );
      }
      await timed(
        'setStatus (sub-expense)',
        () => repo.setStatus(children.first, ItemStatus.paid),
      );
      await timed(
        'setStatus (parent → 5 children)',
        () => repo.setStatus(misc, ItemStatus.paid),
      );
      await timed('updateItem', () => repo.updateItem(misc, name: 'Misc 2'));
      await timed('itemsFor (month)', () => repo.itemsFor(month.id));
      final totals = await timed(
        'totalsFor (month)',
        () => repo.totalsFor(month.id),
      );
      expect(totals.paidCents, php(500));
    });
  }, skip: _configured ? false : 'TURSO_TEST_URL / TURSO_TEST_TOKEN not set');
}
