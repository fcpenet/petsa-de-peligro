import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/app/providers.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/accounts/data/account_repository.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/budget/domain/imported.dart';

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

    testWidgets('a link opens from its button', (tester) async {
      final ids = await seedNovember(db);
      final opened = <String>[];
      var works = true;
      await pumpApp(
        tester,
        db,
        location: '/accounts',
        overrides: [
          openUrlProvider.overrideWithValue((url) async {
            opened.add(url);
            return works;
          }),
        ],
      );
      await tester.tap(find.byKey(ValueKey('account-${ids.accounts['JCB']}')));
      await tester.pumpAndSettle();
      expect(find.byKey(const Key('share-open-card')), findsNothing);
      await tapKey(tester, 'share-create-card');
      final share = (await repo.cardShare(ids.accounts['JCB']!))!;

      await tapKey(tester, 'share-open-card');
      expect(opened, [endsWith('/card/${share.token}')]);

      works = false;
      await tapKey(tester, 'share-open-card');
      expect(
        find.text('Couldn’t open the link. Copy it instead.'),
        findsOneWidget,
      );
      await closeApp(tester, db);
    });

    testWidgets('create, replace and turn off a link', (tester) async {
      final ids = await openCard(tester, 'JCB');
      final jcb = ids.accounts['JCB']!;
      expect(find.byKey(const Key('share-link-card')), findsNothing);

      await tapKey(tester, 'share-create-card');
      final first = (await repo.cardShare(jcb))!;
      expect(
        tester
            .widget<SelectableText>(find.byKey(const Key('share-link-card')))
            .data,
        endsWith('/card/${first.token}'),
      );

      await tapKey(tester, 'share-replace-card');
      final second = (await repo.cardShare(jcb))!;
      expect(second.token, isNot(first.token));
      expect(find.textContaining('old one no longer works'), findsOneWidget);

      await tapKey(tester, 'share-revoke-card');
      expect(await repo.cardShare(jcb), isNull);
      expect(find.byKey(const Key('share-create-card')), findsOneWidget);
      await closeApp(tester, db);
    });

    testWidgets('a phone shows it too, below Archived', (tester) async {
      final ids = await seedNovember(db);
      await pumpApp(
        tester,
        db,
        location: '/accounts',
        size: const Size(390, 844),
      );
      await tester.tap(find.byKey(ValueKey('account-${ids.accounts['JCB']}')));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);
      await tapKey(tester, 'share-create-card');
      expect(find.byKey(const Key('share-link-card')), findsOneWidget);
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });

    testWidgets('a supplementary cardholder gets a link of their own', (
      tester,
    ) async {
      final ids = await seedNovember(db);
      final rcbc = ids.accounts['RCBC Card']!;
      // What the bank-text import creates.
      await BudgetRepository(db).addItem(
        monthId: ids.monthId,
        name: 'Supplementary · May Ann',
        amountCents: 0,
        accountId: rcbc,
        isCollection: true,
        note: '${importedCollectionNotePrefix}MAY ANN P MINA',
      );
      await pumpApp(tester, db, location: '/accounts');
      await tester.tap(find.byKey(ValueKey('account-$rcbc')));
      await tester.pumpAndSettle();
      expect(find.text('Whole card'), findsOneWidget);
      expect(
        find.text('May Ann (supplementary) · only their charges'),
        findsOneWidget,
      );

      await tapKey(tester, 'share-create-MAY ANN P MINA');
      final share = (await repo.cardShare(rcbc, holder: 'MAY ANN P MINA'))!;
      expect(share.holder, 'MAY ANN P MINA');
      // The whole-card link is separate and still off.
      expect(await repo.cardShare(rcbc), isNull);
      expect(find.byKey(const Key('share-create-card')), findsOneWidget);

      await tapKey(tester, 'share-revoke-MAY ANN P MINA');
      expect(await repo.cardShare(rcbc, holder: 'MAY ANN P MINA'), isNull);
      await closeApp(tester, db);
    });

    testWidgets('add a supplementary cardholder by name', (tester) async {
      final ids = await seedNovember(db);
      final rcbc = ids.accounts['RCBC Card']!;
      await pumpApp(tester, db, location: '/accounts');
      await tester.tap(find.byKey(ValueKey('account-$rcbc')));
      await tester.pumpAndSettle();
      await tapKey(tester, 'add-supplementary');
      await tester.enterText(
        find.byKey(const Key('holder-name')),
        'jose p rizal',
      );
      await tester.pump();
      expect(
        find.text('Shows as “Supplementary · Jose Rizal”'),
        findsOneWidget,
      );
      await tapKey(tester, 'holder-save');
      expect(await repo.supplementaryHolders(rcbc), ['JOSE P RIZAL']);
      expect(
        find.text('Jose Rizal (supplementary) · only their charges'),
        findsOneWidget,
      );
      expect(
        find.byKey(const Key('share-create-JOSE P RIZAL')),
        findsOneWidget,
      );

      // The same person twice is refused in the dialog.
      await tapKey(tester, 'add-supplementary');
      await tester.enterText(
        find.byKey(const Key('holder-name')),
        'JOSE P RIZAL',
      );
      await tapKey(tester, 'holder-save');
      expect(
        find.text('JOSE P RIZAL is already a supplementary cardholder'),
        findsOneWidget,
      );
      await closeApp(tester, db);
    });

    testWidgets('set when the card’s statement closes', (tester) async {
      final ids = await openCard(tester, 'RCBC Card');
      final rcbc = ids.accounts['RCBC Card']!;
      expect(find.text('Card pages go by calendar month'), findsOneWidget);
      await tester.ensureVisible(
        find.byKey(const ValueKey('statement-day-null')),
      );
      await tester.tap(find.byKey(const ValueKey('statement-day-null')));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Closes on the 15th').last);
      await tester.pumpAndSettle();
      final card = await (db.select(
        db.accounts,
      )..where((a) => a.id.equals(rcbc))).getSingle();
      expect(card.statementDay, 15);
      expect(
        find.textContaining('Card pages open on the current period'),
        findsOneWidget,
      );
      expect(tester.takeException(), isNull);
      await closeApp(tester, db);
    });

    testWidgets('only credit cards offer a card page', (tester) async {
      await openCard(tester, 'Cash');
      expect(find.byKey(const Key('card-share')), findsNothing);
      await closeApp(tester, db);
    });
  });
}
