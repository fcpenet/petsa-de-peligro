import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:uuid/uuid.dart';

const _uuid = Uuid();
String newId() => _uuid.v4();

enum AccountType { cash, bank, ewallet, creditCard }

/// Savings (Date fund, Travel fund) and debt (loans) are tracked separately
/// from spending so reports don't treat them as expenses.
enum ItemKind { expense, savings, debt }

/// An expense moves forward through these states:
/// - planned: budgeted for the month, money not moved yet;
/// - allotted: the money is in the account it will be paid from;
/// - charged: bought on a credit card, the card bill not settled yet
///   (credit-card expenses only);
/// - paid (for a card: the bill was settled).
/// Declared in that order, so `index` compares progress.
enum ItemStatus {
  planned,
  allotted,
  charged,
  paid;

  bool isBefore(ItemStatus other) => index < other.index;
}

/// Every syncable row gets a UUID, an update timestamp and a soft-delete
/// marker so cloud sync can be added later without a schema rewrite.
mixin SyncColumns on Table {
  TextColumn get id => text().clientDefault(newId)();
  DateTimeColumn get updatedAt => dateTime().clientDefault(DateTime.now)();
  DateTimeColumn get deletedAt => dateTime().nullable()();

  @override
  Set<Column<Object>> get primaryKey => {id};
}

/// A bank or wallet provider: UB, RCBC, BPI, GCash, Maya.
class Institutions extends Table with SyncColumns {
  TextColumn get name => text().withLength(min: 1, max: 60)();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

/// Where money sits or is charged: a savings account, wallet, cash, or card.
class Accounts extends Table with SyncColumns {
  TextColumn get institutionId =>
      text().nullable().references(Institutions, #id)();
  TextColumn get name => text().withLength(min: 1, max: 60)();
  TextColumn get type => textEnum<AccountType>()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get archived => boolean().withDefault(const Constant(false))();

  /// For a credit card: the day of the month its statement closes (1–31;
  /// past a short month's end, its last day). The card page then goes by
  /// statement period, e.g. Nov 16 – Dec 15 for the 15th. Null: calendar
  /// months.
  IntColumn get statementDay => integer().nullable()();
}

/// A budgeting period, keyed by 'YYYY-MM'.
class Months extends Table with SyncColumns {
  TextColumn get yearMonth => text().withLength(min: 7, max: 7).unique()();
}

/// Money coming in for a month: salary, 13th month, SL conversion.
/// [amountCents] is the *expected* amount; what actually arrived is the sum
/// of its [IncomeTopUps].
class Incomes extends Table with SyncColumns {
  TextColumn get monthId => text().references(Months, #id)();
  TextColumn get name => text().withLength(min: 1, max: 80)();
  IntColumn get amountCents => integer()();
  TextColumn get accountId => text().nullable().references(Accounts, #id)();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

/// Part of an income that actually arrived, e.g. the 15th and 30th payouts
/// of a salary.
@DataClassName('TopUp')
class IncomeTopUps extends Table with SyncColumns {
  TextColumn get incomeId => text().references(Incomes, #id)();
  IntColumn get amountCents => integer()();
  DateTimeColumn get receivedAt => dateTime()();
  TextColumn get note => text().nullable()();
}

/// An expense line, listed under its account. A row with [parentId] is a
/// sub-expense of a collection. Only one level of nesting is allowed
/// (enforced by BudgetRepository).
///
/// A collection ([isCollection], e.g. Misc) holds sub-expenses that may each
/// be paid from a different account; a sub-expense without an account uses
/// the collection's. The collection's [amountCents] is a budget cap and its
/// [status] is derived from its sub-expenses, kept in sync by
/// BudgetRepository.
@DataClassName('BudgetItem')
class Items extends Table with SyncColumns {
  TextColumn get monthId => text().references(Months, #id)();
  TextColumn get parentId => text().nullable().references(Items, #id)();
  TextColumn get accountId => text().nullable().references(Accounts, #id)();
  TextColumn get name => text().withLength(min: 1, max: 80)();
  IntColumn get amountCents => integer()();
  TextColumn get kind =>
      textEnum<ItemKind>().withDefault(Constant(ItemKind.expense.name))();
  // Inserts always set this explicitly: databases created before
  // `planned` existed keep 'allotted' as the column default.
  TextColumn get status =>
      textEnum<ItemStatus>().withDefault(Constant(ItemStatus.planned.name))();
  DateTimeColumn get paidAt => dateTime().nullable()();

  /// When a credit-card expense was charged to the card.
  DateTimeColumn get chargedAt => dateTime().nullable()();

  /// Set when the item was paid from another account than planned (e.g.
  /// planned on the RCBC Card, paid from UB). Null means the planned one.
  TextColumn get paidFromAccountId =>
      text().nullable().references(Accounts, #id)();
  IntColumn get dueDay => integer().nullable()();
  TextColumn get note => text().nullable()();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
  BoolColumn get isCollection => boolean().withDefault(const Constant(false))();

  /// What it's for (Food, Alcohol…), for reports: ids of its tags. Empty:
  /// its line's or collection's tags, if any (see `effectiveTagIds`).
  /// Stored as a JSON array. (Version 9's single `tag_id` column is left
  /// in place, unused.)
  TextColumn get tagIds =>
      text().map(const TagIdsConverter()).withDefault(const Constant('[]'))();
}

/// A list of tag ids ⇄ a JSON array. Anything unreadable reads as none.
class TagIdsConverter extends TypeConverter<List<String>, String> {
  const TagIdsConverter();

  @override
  List<String> fromSql(String fromDb) {
    try {
      final value = jsonDecode(fromDb);
      if (value is List) {
        return [
          for (final v in value)
            if (v is String) v,
        ];
      }
    } on FormatException {
      // Fall through.
    }
    return const [];
  }

  @override
  String toSql(List<String> value) => jsonEncode(value);
}

/// A label for reports, like Food or Transpo. A tag with a [parentId] is a
/// subtag (Food › Groceries); there are only those two levels.
class Tags extends Table with SyncColumns {
  TextColumn get name => text().withLength(min: 1, max: 40)();
  TextColumn get parentId => text().nullable().references(Tags, #id)();
  IntColumn get sortOrder => integer().withDefault(const Constant(0))();
}

/// Money moved between two accounts, e.g. to cover an expense that was
/// paid from another account than planned.
class Transfers extends Table with SyncColumns {
  TextColumn get monthId => text().references(Months, #id)();
  TextColumn get fromAccountId => text().references(Accounts, #id)();
  TextColumn get toAccountId => text().references(Accounts, #id)();
  IntColumn get amountCents => integer()();
  DateTimeColumn get transferredAt => dateTime()();
  TextColumn get note => text().nullable()();
}

/// A reusable month layout. The structure is stored as JSON (see
/// `MonthTemplate`) so it can evolve without schema changes.
@DataClassName('TemplateRow')
class Templates extends Table with SyncColumns {
  TextColumn get name => text().withLength(min: 1, max: 80)();
  TextColumn get payload => text()();
}

/// A no-login link to a credit card's page (for a supplementary
/// cardholder): read-only, that card only. [token] is the secret part of
/// the link; deleting the row ([SyncColumns.deletedAt]) turns the link off.
class CardShares extends Table with SyncColumns {
  TextColumn get accountId => text().references(Accounts, #id)();
  TextColumn get token => text().unique()();

  /// A supplementary cardholder as the bank's texts name them (e.g. MAY
  /// ANN P MINA): the page then shows only their charges. Null for the
  /// whole card.
  TextColumn get holder => text().nullable()();
  DateTimeColumn get createdAt => dateTime().clientDefault(DateTime.now)();
}

/// What the bank-text endpoint (web_proxy/src/sms.js) received and did,
/// for the hidden log page. Only requests with the right key are kept,
/// for 90 days.
@DataClassName('SmsLogEntry')
class SmsLog extends Table with SyncColumns {
  DateTimeColumn get receivedAt => dateTime()();

  /// The text as the Shortcut sent it.
  TextColumn get message => text()();

  /// added, duplicate, ignored, unknown_card or error.
  TextColumn get outcome => text()();

  /// The reason or what was added, in words.
  TextColumn get detail => text().nullable()();

  /// The expense it added.
  TextColumn get itemId => text().nullable()();
}
