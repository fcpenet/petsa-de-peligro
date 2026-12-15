import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/accounts/domain/statement.dart';
import 'package:petsa/features/budget/domain/imported.dart';
import 'package:petsa/features/summary/domain/account_summary.dart';

import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late AccountRepository repo;
  late String jcb;

  setUp(() async {
    db = createTestDatabase();
    repo = AccountRepository(db);
    jcb = await repo.createAccount(name: 'JCB', type: AccountType.creditCard);
  });
  tearDown(() => db.close());

  test('a card gets one link at a time', () async {
    expect(await repo.cardShare(jcb), isNull);
    final first = await repo.createCardShare(jcb);
    expect((await repo.cardShare(jcb))!.token, first.token);

    final second = await repo.createCardShare(jcb);
    expect(second.token, isNot(first.token));
    expect((await repo.cardShare(jcb))!.token, second.token);
    // The old link is turned off, not reused.
    final all = await db.select(db.cardShares).get();
    expect(all, hasLength(2));
    expect(all.firstWhere((s) => s.token == first.token).deletedAt, isNotNull);
  });

  test('turning the link off', () async {
    await repo.createCardShare(jcb);
    await repo.revokeCardShare(jcb);
    expect(await repo.cardShare(jcb), isNull);
  });

  test('only credit cards get a link', () async {
    final cash = await repo.createAccount(name: 'Cash', type: AccountType.cash);
    expect(() => repo.createCardShare(cash), throwsArgumentError);
  });

  test('links are long and URL-safe', () {
    final token = newShareToken(Random(1));
    expect(token, hasLength(43));
    expect(token, matches(RegExp(r'^[A-Za-z0-9_-]{43}$')));
    expect(newShareToken(), isNot(newShareToken()));
  });

  test('the link is on the site the app runs on', () {
    expect(
      cardShareUrl('abc', base: Uri.parse('https://petsa.example/#/accounts')),
      'https://petsa.example/card/abc',
    );
    expect(
      cardShareUrl('abc', base: Uri.parse('file:///app')),
      'https://petsa.pages.dev/card/abc',
    );
  });

  test('whole-card and cardholder links are separate', () async {
    final card = await repo.createCardShare(jcb);
    final may = await repo.createCardShare(jcb, holder: 'MAY ANN P MINA');
    expect((await repo.cardShares(jcb)).map((s) => s.token), [
      card.token,
      may.token,
    ]);
    // Replacing May Ann's leaves the whole-card one alone.
    final may2 = await repo.createCardShare(jcb, holder: 'MAY ANN P MINA');
    expect((await repo.cardShare(jcb))!.token, card.token);
    expect(
      (await repo.cardShare(jcb, holder: 'MAY ANN P MINA'))!.token,
      may2.token,
    );
    await repo.revokeCardShare(jcb);
    expect(await repo.cardShare(jcb), isNull);
    expect(await repo.cardShare(jcb, holder: 'MAY ANN P MINA'), isNotNull);
  });

  test('cardholders come from the collections bank texts fill', () async {
    final budget = BudgetRepository(db);
    final month = (await budget.ensureMonth('2026-12')).id;
    for (final holder in ['MAY ANN P MINA', 'MAY ANN P MINA', 'JOSE RIZAL']) {
      await budget.addItem(
        monthId: month,
        name: 'Supplementary',
        amountCents: 0,
        accountId: jcb,
        isCollection: true,
        note: '$importedCollectionNotePrefix$holder',
      );
    }
    expect(await repo.supplementaryHolders(jcb), [
      'JOSE RIZAL',
      'MAY ANN P MINA',
    ]);
    expect(holderShortName('MAY ANN P MINA'), 'May Ann');
  });

  test('a cardholder can be added before any texts come in', () async {
    final holder = await repo.addSupplementaryHolder(
      jcb,
      '  may ann   p mina ',
      yearMonth: '2026-12',
    );
    expect(holder, 'MAY ANN P MINA');
    expect(await repo.supplementaryHolders(jcb), ['MAY ANN P MINA']);
    final budget = BudgetRepository(db);
    final month = (await budget.findMonth('2026-12'))!;
    final collection = (await budget.itemsFor(month.id)).single;
    // Just what the bank-text import would have made, so texts fill it.
    expect(collection.name, 'Supplementary · May Ann');
    expect(collection.isCollection, isTrue);
    expect(collection.accountId, jcb);
    expect(collection.note, '${importedCollectionNotePrefix}MAY ANN P MINA');

    for (final bad in ['', '   ', 'P', 'May Ann P Mina']) {
      expect(
        () => repo.addSupplementaryHolder(jcb, bad, yearMonth: '2026-12'),
        throwsA(isA<BudgetException>()),
        reason: bad,
      );
    }
  });

  test('a card’s statement day, and only a card’s', () async {
    await repo.setStatementDay(jcb, 15);
    Future<int?> dayOf(String id) async =>
        (await repo.watchAccounts(includeArchived: true).first)
            .singleWhere((a) => a.id == id)
            .statementDay;
    expect(await dayOf(jcb), 15);
    await repo.setStatementDay(jcb, null);
    expect(await dayOf(jcb), isNull);
    for (final bad in [0, 32]) {
      expect(
        () => repo.setStatementDay(jcb, bad),
        throwsA(isA<BudgetException>()),
      );
    }
    final cash = await repo.createAccount(name: 'Cash', type: AccountType.cash);
    expect(
      () => repo.setStatementDay(cash, 15),
      throwsA(isA<BudgetException>()),
    );
  });

  test('statement periods', () {
    DayRange r(int y1, int m1, int d1, int y2, int m2, int d2) =>
        (from: DateTime(y1, m1, d1), to: DateTime(y2, m2, d2));
    expect(statementPeriod(2026, 12, 15), r(2026, 11, 16, 2026, 12, 15));
    expect(statementPeriod(2027, 1, 15), r(2026, 12, 16, 2027, 1, 15));
    // Past a short month's end: its last day.
    expect(statementPeriod(2026, 2, 30), r(2026, 1, 31, 2026, 2, 28));
    expect(statementPeriod(2026, 3, 30), r(2026, 3, 1, 2026, 3, 30));
    expect(statementPeriod(2026, 12, 31), r(2026, 12, 1, 2026, 12, 31));
    expect(
      currentStatementPeriod(DateTime(2026, 12, 15, 23), 15),
      r(2026, 11, 16, 2026, 12, 15),
    );
    expect(
      currentStatementPeriod(DateTime(2026, 12, 16), 15),
      r(2026, 12, 16, 2027, 1, 15),
    );
    expect([1, 2, 3, 11, 12, 13, 21, 22, 23, 31].map(ordinalDay), [
      '1st',
      '2nd',
      '3rd',
      '11th',
      '12th',
      '13th',
      '21st',
      '22nd',
      '23rd',
      '31st',
    ]);
  });
}
