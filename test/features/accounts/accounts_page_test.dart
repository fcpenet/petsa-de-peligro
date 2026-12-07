import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;
  late AccountRepository repo;

  setUp(() {
    db = createTestDatabase();
    repo = AccountRepository(db);
  });

  testWidgets('empty state invites adding accounts', (tester) async {
    await pumpApp(tester, db, location: '/accounts');
    expect(find.textContaining('No accounts yet'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('add an account with a bank', (tester) async {
    await pumpApp(tester, db, location: '/accounts');
    await tester.tap(find.byKey(const Key('add-account')));
    await tester.pumpAndSettle();
    await tester.enterText(find.byKey(const Key('field-name')), 'RCBC Card');
    await choose(tester, 'field-type', 'Credit card');
    await tester.enterText(find.byKey(const Key('field-bank')), 'RCBC');
    await save(tester);

    final account = (await repo.accounts()).single;
    expect(account.name, 'RCBC Card');
    expect(account.type, AccountType.creditCard);
    expect((await repo.institutions()).single.name, 'RCBC');
    expect(find.text('Credit card · RCBC'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('rename and archive an account', (tester) async {
    final ids = await seedNovember(db);
    await pumpApp(tester, db, location: '/accounts');
    await tester.tap(find.byKey(ValueKey('account-${ids.accounts['JCB']}')));
    await tester.pumpAndSettle();
    expect(find.text('Edit account'), findsOneWidget);
    await tester.enterText(find.byKey(const Key('field-name')), 'JCB Card');
    await tester.tap(find.byKey(const Key('field-archived')));
    await tester.pumpAndSettle();
    await save(tester);

    final jcb = (await repo.accounts(includeArchived: true))
        .singleWhere((a) => a.id == ids.accounts['JCB']);
    expect(jcb.name, 'JCB Card');
    expect(jcb.archived, isTrue);
    expect(find.text('Archived'), findsOneWidget);
    await closeApp(tester, db);
  });

  group('card page', () {
    Future<NovemberIds> openCard(WidgetTester tester, String name) async {
      final ids = await seedNovember(db);
      await pumpApp(tester, db, location: '/accounts');
      await tester.tap(find.byKey(ValueKey('account-${ids.accounts[name]}')));
      await tester.pumpAndSettle();
      return ids;
    }

    Future<void> tapKey(WidgetTester tester, String key) async {
      await tester.ensureVisible(find.byKey(Key(key)));
      await tester.tap(find.byKey(Key(key)));
      await tester.pumpAndSettle();
    }

    testWidgets('create, replace and turn off a link', (tester) async {
      final ids = await openCard(tester, 'JCB');
      final jcb = ids.accounts['JCB']!;
      expect(find.byKey(const Key('share-link')), findsNothing);

      await tapKey(tester, 'share-create');
      final first = (await repo.cardShare(jcb))!;
      expect(
        tester.widget<SelectableText>(find.byKey(const Key('share-link'))).data,
        endsWith('/card/${first.token}'),
      );

      await tapKey(tester, 'share-replace');
      final second = (await repo.cardShare(jcb))!;
      expect(second.token, isNot(first.token));
      expect(find.textContaining('old one no longer works'), findsOneWidget);

      await tapKey(tester, 'share-revoke');
      expect(await repo.cardShare(jcb), isNull);
      expect(find.byKey(const Key('share-create')), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('only credit cards offer a card page', (tester) async {
      await openCard(tester, 'Cash');
      expect(find.byKey(const Key('card-share')), findsNothing);
      await closeApp(tester, db);
    });
  });
}
