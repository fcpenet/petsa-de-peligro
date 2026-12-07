import 'dart:math';

import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';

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
}
