import 'package:flutter_test/flutter_test.dart';
import 'package:petsa/core/db/database.dart';
import 'package:petsa/features/budget/data/budget_repository.dart';
import 'package:petsa/features/budget/domain/imported.dart';
import 'package:petsa/features/templates/data/template_repository.dart';
import 'package:petsa/features/templates/domain/month_template.dart';

import '../../helpers/november.dart';
import '../../helpers/test_db.dart';

/// What the bank-text import (web_proxy/src/sms.js) creates.
const note = '${importedCollectionNotePrefix}MAY ANN P MINA';

void main() {
  late AppDatabase db;
  late NovemberIds ids;
  late TemplateRepository templates;
  late BudgetRepository budget;
  late String december;

  setUp(() async {
    db = createTestDatabase();
    ids = await seedNovember(db);
    templates = TemplateRepository(db);
    budget = BudgetRepository(db);
    december = (await budget.ensureMonth('2026-12')).id;
  });
  tearDown(() => db.close());

  Future<String> importInto(String monthId, {int budgetCents = 0}) async {
    final collection = await budget.addItem(
      monthId: monthId,
      name: 'Supplementary · May Ann',
      amountCents: budgetCents,
      accountId: ids.accounts['RCBC Card'],
      isCollection: true,
      note: note,
    );
    await budget.addItem(
      monthId: monthId,
      name: 'S&R MEMBERSHIP FORT',
      amountCents: php(9359),
      parentId: collection,
      status: ItemStatus.charged,
    );
    return collection;
  }

  test('a month with only imported charges still counts as empty', () async {
    await importInto(december);
    final items = await budget.itemsFor(december);
    expect(items, hasLength(2));
    expect(onlyImported(items), isTrue);
    expect(onlyImported(await budget.itemsFor(ids.monthId)), isFalse);
  });

  test('a template fills it, keeping the imported collection', () async {
    // November has the collection with a ₱20,000 budget.
    await importInto(ids.monthId, budgetCents: php(20000));
    final template = await templates.saveFromMonth(
      monthId: ids.monthId,
      name: 'Monthly',
      includeSubExpenses: true,
    );
    final saved = MonthTemplate.decode(
      (await templates.templates())
          .singleWhere((t) => t.id == template)
          .payload,
    );
    final supplementary = saved.items.singleWhere((t) => t.note == note);
    // The charges are November's, not a plan for every month.
    expect(supplementary.children, isEmpty);
    expect(supplementary.amountCents, php(20000));

    final collection = await importInto(december);
    await templates.applyTemplate(templateId: template, monthId: december);
    final items = await budget.itemsFor(december);
    final collections = items.where((i) => i.note == note).toList();
    expect(collections.single.id, collection); // not added twice
    expect(collections.single.amountCents, php(20000)); // gets the budget
    expect(
      items.where((i) => i.parentId == collection).single.name,
      'S&R MEMBERSHIP FORT',
    );
    expect(items.any((i) => i.name == 'Rent'), isTrue);
  });

  test('copying last month works the same way', () async {
    await importInto(december);
    final n = await templates.copyMonth(
      fromYearMonth: '2026-11',
      toMonthId: december,
    );
    expect(n, greaterThan(0));
  });

  test('anything else still blocks filling', () async {
    await budget.addItem(monthId: december, name: 'Rent', amountCents: 1);
    expect(
      () => templates.copyMonth(fromYearMonth: '2026-11', toMonthId: december),
      throwsA(isA<BudgetException>()),
    );
  });
}
