import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../../core/db/database.dart';
import '../../budget/data/budget_repository.dart';
import '../../budget/domain/imported.dart';

class AccountRepository {
  AccountRepository(this._db);

  final AppDatabase _db;

  Future<String> createInstitution(String name, {int sortOrder = 0}) async {
    final row = await _db
        .into(_db.institutions)
        .insertReturning(
          InstitutionsCompanion.insert(
            name: name.trim(),
            sortOrder: Value(sortOrder),
          ),
        );
    return row.id;
  }

  /// Returns the institution with this name (case-insensitive), creating it
  /// when it doesn't exist yet.
  Future<String> findOrCreateInstitution(String name) async {
    final trimmed = name.trim();
    final existing =
        await (_db.select(_db.institutions)..where(
              (i) =>
                  i.name.lower().equals(trimmed.toLowerCase()) &
                  i.deletedAt.isNull(),
            ))
            .getSingleOrNull();
    return existing?.id ?? createInstitution(trimmed);
  }

  Future<String> createAccount({
    required String name,
    required AccountType type,
    String? institutionId,
    int sortOrder = 0,
  }) async {
    final row = await _db
        .into(_db.accounts)
        .insertReturning(
          AccountsCompanion.insert(
            name: name.trim(),
            type: type,
            institutionId: Value(institutionId),
            sortOrder: Value(sortOrder),
          ),
        );
    return row.id;
  }

  Future<void> updateAccount(
    String id, {
    String? name,
    AccountType? type,
    Value<String?> institutionId = const Value.absent(),
  }) {
    if (name != null && name.trim().isEmpty) {
      throw ArgumentError.value(name, 'name', 'cannot be empty');
    }
    return (_db.update(_db.accounts)..where((a) => a.id.equals(id))).write(
      AccountsCompanion(
        name: name == null ? const Value.absent() : Value(name.trim()),
        type: Value.absentIfNull(type),
        institutionId: institutionId,
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  /// Sets the day a credit card's statement closes (1–31), or clears it
  /// (null: the card page goes by calendar month).
  Future<void> setStatementDay(String accountId, int? day) async {
    if (day != null && (day < 1 || day > 31)) {
      throw BudgetException('Pick a day from 1 to 31');
    }
    final n =
        await (_db.update(_db.accounts)..where(
              (a) =>
                  a.id.equals(accountId) &
                  a.type.equalsValue(AccountType.creditCard),
            ))
            .write(
              AccountsCompanion(
                statementDay: Value(day),
                updatedAt: Value(DateTime.now()),
              ),
            );
    if (n == 0) throw BudgetException('Only credit cards have statements');
  }

  /// Archived accounts stay attached to past items but are hidden from pickers.
  Future<void> setArchived(String accountId, {required bool archived}) {
    return (_db.update(
      _db.accounts,
    )..where((a) => a.id.equals(accountId))).write(
      AccountsCompanion(
        archived: Value(archived),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  SimpleSelectStatement<$InstitutionsTable, Institution> _institutions() =>
      _db.select(_db.institutions)
        ..where((i) => i.deletedAt.isNull())
        ..orderBy([(i) => OrderingTerm(expression: i.sortOrder)]);

  Future<List<Institution>> institutions() => _institutions().get();

  Stream<List<Institution>> watchInstitutions() => _institutions().watch();

  SimpleSelectStatement<$AccountsTable, Account> _activeAccounts({
    bool includeArchived = false,
  }) {
    final query = _db.select(_db.accounts)
      ..where((a) => a.deletedAt.isNull())
      ..orderBy([
        (a) => OrderingTerm(expression: a.sortOrder),
        (a) => OrderingTerm(expression: a.name),
      ]);
    if (!includeArchived) query.where((a) => a.archived.equals(false));
    return query;
  }

  Future<List<Account>> accounts({bool includeArchived = false}) =>
      _activeAccounts(includeArchived: includeArchived).get();

  Stream<List<Account>> watchAccounts({bool includeArchived = false}) =>
      _activeAccounts(includeArchived: includeArchived).watch();

  // ------------------------------------------------------------ card pages

  /// The card's no-login links that are turned on: at most one for the
  /// whole card ([CardShare.holder] null) and one per supplementary
  /// cardholder.
  Stream<List<CardShare>> watchCardShares(String accountId) =>
      _cardShares(accountId).watch();

  Future<List<CardShare>> cardShares(String accountId) =>
      _cardShares(accountId).get();

  /// The link for the whole card, or for [holder]'s charges.
  Future<CardShare?> cardShare(String accountId, {String? holder}) async =>
      (await cardShares(accountId))
          .where((s) => s.holder == holder)
          .firstOrNull;

  SimpleSelectStatement<$CardSharesTable, CardShare> _cardShares(
    String accountId,
  ) => _db.select(_db.cardShares)
    ..where((s) => s.accountId.equals(accountId) & s.deletedAt.isNull())
    ..orderBy([(s) => OrderingTerm(expression: s.createdAt)]);

  /// 'may ann  p mina ' → 'MAY ANN P MINA', as the bank's texts write it.
  static String normalizeHolder(String name) =>
      name.trim().replaceAll(RegExp(r'\s+'), ' ').toUpperCase();

  /// Sets up [name] as a supplementary cardholder of the card [accountId]
  /// before any of their charges arrive: their collection in [yearMonth]
  /// ("Supplementary · May Ann"), which the bank texts then fill and which
  /// gives them their own card page link. Returns the name as saved.
  Future<String> addSupplementaryHolder(
    String accountId,
    String name, {
    required String yearMonth,
  }) async {
    final holder = normalizeHolder(name);
    if (holder.isEmpty) throw BudgetException('Enter their name');
    if (holderShortName(holder).isEmpty) {
      throw BudgetException('Enter their name as it is on the bank’s texts');
    }
    if ((await supplementaryHolders(accountId)).contains(holder)) {
      throw BudgetException('$holder is already a supplementary cardholder');
    }
    final budget = BudgetRepository(_db);
    final month = await budget.ensureMonth(yearMonth);
    await budget.addItem(
      monthId: month.id,
      name: 'Supplementary · ${holderShortName(holder)}',
      amountCents: 0,
      accountId: accountId,
      isCollection: true,
      note: '$importedCollectionNotePrefix$holder',
    );
    return holder;
  }

  /// Supplementary cardholders of the card [accountId], as the bank's texts
  /// name them: those with a collection the texts fill (see
  /// [importedCollectionNotePrefix]), in any month.
  Future<List<String>> supplementaryHolders(String accountId) async {
    final rows =
        await (_db.selectOnly(_db.items, distinct: true)
              ..addColumns([_db.items.note])
              ..where(
                _db.items.accountId.equals(accountId) &
                    _db.items.isCollection.equals(true) &
                    _db.items.parentId.isNull() &
                    _db.items.deletedAt.isNull() &
                    _db.items.note.like('$importedCollectionNotePrefix%'),
              ))
            .get();
    return [
      for (final r in rows)
        r.read(_db.items.note)!.substring(importedCollectionNotePrefix.length),
    ]..sort();
  }

  /// Turns on a no-login link for the credit card [accountId] — for the
  /// whole card, or only [holder]'s charges — replacing (and so turning
  /// off) the link it had for the same.
  Future<CardShare> createCardShare(String accountId, {String? holder}) async {
    final account = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(accountId) & a.deletedAt.isNull())).getSingle();
    if (account.type != AccountType.creditCard) {
      throw ArgumentError.value(accountId, 'accountId', 'not a credit card');
    }
    return _db.transaction(() async {
      await revokeCardShare(accountId, holder: holder);
      return _db
          .into(_db.cardShares)
          .insertReturning(
            CardSharesCompanion.insert(
              accountId: accountId,
              token: newShareToken(),
              holder: Value(holder),
            ),
          );
    });
  }

  /// Turns the link for the whole card, or for [holder], off. It stops
  /// working at once.
  Future<void> revokeCardShare(String accountId, {String? holder}) {
    final now = DateTime.now();
    return (_db.update(_db.cardShares)..where(
          (s) =>
              s.accountId.equals(accountId) &
              s.deletedAt.isNull() &
              (holder == null ? s.holder.isNull() : s.holder.equals(holder)),
        ))
        .write(
          CardSharesCompanion(deletedAt: Value(now), updatedAt: Value(now)),
        );
  }
}

/// 32 random bytes, URL-safe: the secret part of a card page link.
String newShareToken([Random? random]) {
  final r = random ?? Random.secure();
  final bytes = List<int>.generate(32, (_) => r.nextInt(256));
  return base64Url.encode(bytes).replaceAll('=', '');
}

/// The public address of a card page.
///
/// On the web it's the site the app runs on; elsewhere [fallbackOrigin].
String cardShareUrl(
  String token, {
  Uri? base,
  String fallbackOrigin = 'https://petsa.pages.dev',
}) {
  final b = base ?? Uri.base;
  final origin = b.scheme == 'http' || b.scheme == 'https'
      ? b.origin
      : fallbackOrigin;
  return '$origin/card/$token';
}
