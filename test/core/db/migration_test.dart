import 'dart:io';

import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/tags/data/tag_repository.dart';
import 'package:sqlite3/sqlite3.dart' as sqlite;

import '../../helpers/legacy_schema.dart';
import '../../helpers/november.dart';
import '../../helpers/units.dart';

void main() {
  test('version 3 groups become collections', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v3');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    // Build the v3 shape: a group (top-level, no account) with a child, an
    // empty group, and a plain item.
    final seed = AppDatabase(NativeDatabase(file));
    final repo = BudgetRepository(seed);
    final month = (await repo.ensureMonth('2026-11')).id;
    final cash = await AccountRepository(seed)
        .createAccount(name: 'Cash', type: AccountType.cash);
    final rent = await repo.addItem(
      monthId: month,
      name: 'Rent',
      amountCents: php(100),
      accountId: cash,
    );
    final misc = await repo.addItem(
      monthId: month,
      name: 'Misc',
      amountCents: php(50),
      isCollection: true,
    );
    final child = await repo.addItem(
      monthId: month,
      name: 'pliers',
      amountCents: php(10),
      accountId: cash,
      parentId: misc,
    );
    final gifts = await repo.addItem(
      monthId: month,
      name: 'Gifts',
      amountCents: php(20),
      isCollection: true,
    );
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path)..execute('DROP TABLE transfers');
    dropColumns(raw, 'items', [
      'is_collection',
      'paid_from_account_id',
      'charged_at',
    ]);
    raw
      ..execute('PRAGMA user_version = 3')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final items = {
      for (final i in await BudgetRepository(upgraded).itemsFor(month)) i.id: i,
    };
    expect(items[misc]!.isCollection, isTrue);
    expect(items[gifts]!.isCollection, isTrue); // empty groups too
    expect(items[rent]!.isCollection, isFalse);
    expect(items[child]!.isCollection, isFalse);
    // Old groups have no account until the user picks one.
    expect(items[misc]!.accountId, isNull);
  });

  test('version 4 gains paid-from and transfers', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v4');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final repo = BudgetRepository(seed);
    final month = (await repo.ensureMonth('2026-11')).id;
    final accounts = AccountRepository(seed);
    final rcbc = await accounts.createAccount(
      name: 'RCBC',
      type: AccountType.creditCard,
    );
    final ub = await accounts.createAccount(name: 'UB', type: AccountType.bank);
    final electric = await repo.addItem(
      monthId: month,
      name: 'Electric',
      amountCents: php(60),
      accountId: rcbc,
    );
    await repo.setStatus(electric, ItemStatus.paid);
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path)..execute('DROP TABLE transfers');
    dropColumns(raw, 'items', ['paid_from_account_id', 'charged_at']);
    raw
      ..execute('PRAGMA user_version = 4')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final r = BudgetRepository(upgraded);
    final item = await r.item(electric);
    expect(item.status, ItemStatus.paid);
    expect(item.paidFromAccountId, isNull);
    expect(item.isCollection, isFalse);
    await r.setStatus(electric, ItemStatus.paid, paidFromAccountId: ub);
    await r.addTransfer(
      monthId: month,
      fromAccountId: rcbc,
      toAccountId: ub,
      amountCents: php(60),
      transferredAt: DateTime(2026, 11, 18),
    );
    expect((await r.totalsFor(month)).balanceByAccount, isEmpty);
  });

  test('version 5 gains the charge date', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v5');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final repo = BudgetRepository(seed);
    final month = (await repo.ensureMonth('2026-11')).id;
    final card = await AccountRepository(seed)
        .createAccount(name: 'JCB', type: AccountType.creditCard);
    final netflix = await repo.addItem(
      monthId: month,
      name: 'Netflix',
      amountCents: 1,
      accountId: card,
    );
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path);
    dropColumns(raw, 'items', ['charged_at']);
    raw
      ..execute('PRAGMA user_version = 5')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final r = BudgetRepository(upgraded);
    await r.setStatus(
      netflix,
      ItemStatus.charged,
      chargedAt: DateTime(2026, 11, 9),
    );
    expect((await r.item(netflix)).chargedAt, DateTime(2026, 11, 9));
  });

  test('version 6 gains card pages', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v6');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final card = await AccountRepository(seed)
        .createAccount(name: 'JCB', type: AccountType.creditCard);
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path);
    raw
      ..execute('DROP TABLE card_shares')
      ..execute('PRAGMA user_version = 6')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final share = await AccountRepository(upgraded).createCardShare(card);
    expect(share.accountId, card);
  });

  test('version 7 gains the text message log', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v7');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    await seed.customSelect('SELECT 1').get(); // creates the schema
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('DROP TABLE sms_log');
    dropColumns(raw, 'card_shares', ['holder']);
    raw
      ..execute('PRAGMA user_version = 7')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    await upgraded
        .into(upgraded.smsLog)
        .insert(
          SmsLogCompanion.insert(
            receivedAt: DateTime(2026, 12, 8),
            message: 'x',
            outcome: 'ignored',
          ),
        );
    expect(await upgraded.select(upgraded.smsLog).get(), hasLength(1));
    // Card links gain a cardholder.
    final card = await AccountRepository(upgraded)
        .createAccount(name: 'RCBC', type: AccountType.creditCard);
    final share = await AccountRepository(upgraded)
        .createCardShare(card, holder: 'MAY ANN P MINA');
    expect(share.holder, 'MAY ANN P MINA');
  });

  test('version 8 gains tags', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v8');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final ids = await seedNovember(seed);
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path);
    raw.execute('DROP TABLE tags');
    dropColumns(raw, 'items', ['tag_ids']);
    raw
      ..execute('PRAGMA user_version = 8')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final food = await TagRepository(upgraded).addTag('Food');
    await TagRepository(upgraded).setTags([ids.items['Basic']!], [food]);
    final basic = await BudgetRepository(upgraded).item(ids.items['Basic']!);
    expect(basic.tagIds, [food]);
    expect(basic.name, 'Basic', reason: 'rows survive the upgrade');
  });

  test('version 9 tags carry over to several tags per expense', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v9');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final ids = await seedNovember(seed);
    final food = await TagRepository(seed).addTag('Food');
    await seed.close();
    // Version 9: one tag_id per expense, no tag_ids.
    final raw = sqlite.sqlite3.open(file.path);
    dropColumns(raw, 'items', ['tag_ids']);
    raw
      ..execute('ALTER TABLE items ADD COLUMN tag_id TEXT')
      ..execute('UPDATE items SET tag_id = ? WHERE id = ?', [
        food,
        ids.items['Basic']!,
      ])
      ..execute('PRAGMA user_version = 9')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final budget = BudgetRepository(upgraded);
    expect((await budget.item(ids.items['Basic']!)).tagIds, [food]);
    expect((await budget.item(ids.items['Rent']!)).tagIds, isEmpty);
    expect(await TagRepository(upgraded).watchUsage().first, {food: 1});
  });

  test('version 10 cards gain a statement day', () async {
    final dir = Directory.systemTemp.createTempSync('petsa-v10');
    addTearDown(() => dir.deleteSync(recursive: true));
    final file = File('${dir.path}/petsa.db');

    final seed = AppDatabase(NativeDatabase(file));
    final ids = await seedNovember(seed);
    await seed.close();
    final raw = sqlite.sqlite3.open(file.path);
    dropColumns(raw, 'accounts', ['statement_day']);
    raw
      ..execute('PRAGMA user_version = 10')
      ..close();

    final upgraded = AppDatabase(NativeDatabase(file));
    addTearDown(upgraded.close);
    final repo = AccountRepository(upgraded);
    final card = ids.accounts['RCBC Card']!;
    await repo.setStatementDay(card, 15);
    final accounts = await repo.watchAccounts(includeArchived: true).first;
    expect(accounts.singleWhere((a) => a.id == card).statementDay, 15);
    expect(accounts.singleWhere((a) => a.name == 'Cash').statementDay, isNull);
  });
}
