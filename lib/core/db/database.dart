import 'package:drift/drift.dart';

import 'connection.dart';
import 'tables.dart';

export 'tables.dart';

part 'database.g.dart';

@DriftDatabase(
  tables: [
    Institutions,
    Accounts,
    Months,
    Incomes,
    IncomeTopUps,
    Items,
    Transfers,
    Templates,
    CardShares,
    SmsLog,
    Tags,
  ],
)
class AppDatabase extends _$AppDatabase {
  AppDatabase(super.executor);

  /// Turso when configured at build time, otherwise on-device SQLite.
  factory AppDatabase.open() => AppDatabase(defaultExecutor());

  @override
  int get schemaVersion => 10;

  @override
  MigrationStrategy get migration => MigrationStrategy(
    onCreate: (m) => m.createAll(),
    onUpgrade: (m, from, to) async {
      if (from < 2) await m.createTable(templates);
      if (from < 3) await m.createTable(incomeTopUps);
      if (from < 4) {
        await m.addColumn(items, items.isCollection);
        // Groups (top-level, no account) and anything with sub-expenses
        // become collections.
        await customStatement(
          'UPDATE items SET is_collection = 1 '
          'WHERE (parent_id IS NULL AND account_id IS NULL) '
          'OR id IN (SELECT parent_id FROM items WHERE parent_id IS NOT NULL)',
        );
      }
      if (from < 5) {
        await m.addColumn(items, items.paidFromAccountId);
        await m.createTable(transfers);
      }
      if (from < 6) await m.addColumn(items, items.chargedAt);
      if (from < 7) await m.createTable(cardShares);
      if (from < 8) {
        await m.createTable(smsLog);
        // Created with it above when coming from before version 7.
        if (from == 7) await m.addColumn(cardShares, cardShares.holder);
      }
      if (from < 9) await m.createTable(tags); // IF NOT EXISTS
      if (from < 10) {
        // Several tags per expense, in place of version 9's one.
        if (!await _hasColumn('items', 'tag_ids')) {
          await m.addColumn(items, items.tagIds);
        }
        if (await _hasColumn('items', 'tag_id')) {
          await customStatement(
            "UPDATE items SET tag_ids = json_array(tag_id) "
            "WHERE tag_id IS NOT NULL AND tag_ids = '[]'",
          );
        }
      }
    },
    beforeOpen: (details) async {
      await customStatement('PRAGMA foreign_keys = ON');
    },
  );

  Future<bool> _hasColumn(String table, String column) async {
    final rows = await customSelect('PRAGMA table_info($table)').get();
    return rows.any((r) => r.data['name'] == column);
  }
}
