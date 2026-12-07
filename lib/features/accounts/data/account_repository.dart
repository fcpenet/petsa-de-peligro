import 'dart:convert';
import 'dart:math';

import 'package:drift/drift.dart';

import '../../../core/db/database.dart';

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

  /// The card's no-login link, if it has one turned on.
  Stream<CardShare?> watchCardShare(String accountId) =>
      _cardShare(accountId).watchSingleOrNull();

  Future<CardShare?> cardShare(String accountId) =>
      _cardShare(accountId).getSingleOrNull();

  SimpleSelectStatement<$CardSharesTable, CardShare> _cardShare(
    String accountId,
  ) =>
      _db.select(_db.cardShares)
        ..where((s) => s.accountId.equals(accountId) & s.deletedAt.isNull());

  /// Turns on a no-login link for the credit card [accountId], replacing
  /// (and so turning off) any link it had.
  Future<CardShare> createCardShare(String accountId) async {
    final account = await (_db.select(
      _db.accounts,
    )..where((a) => a.id.equals(accountId) & a.deletedAt.isNull())).getSingle();
    if (account.type != AccountType.creditCard) {
      throw ArgumentError.value(accountId, 'accountId', 'not a credit card');
    }
    return _db.transaction(() async {
      await revokeCardShare(accountId);
      return _db
          .into(_db.cardShares)
          .insertReturning(
            CardSharesCompanion.insert(
              accountId: accountId,
              token: newShareToken(),
            ),
          );
    });
  }

  /// Turns the card's no-login link off. Its link stops working at once.
  Future<void> revokeCardShare(String accountId) {
    final now = DateTime.now();
    return (_db.update(_db.cardShares)
          ..where((s) => s.accountId.equals(accountId) & s.deletedAt.isNull()))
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
