import 'package:drift/drift.dart';

import '../../../core/db/database.dart';

/// Reads what the bank-text endpoint received (see [SmsLog]).
class SmsLogRepository {
  SmsLogRepository(this._db);

  final AppDatabase _db;

  /// The newest [limit] entries, newest first.
  Future<List<SmsLogEntry>> recent({int limit = 200}) =>
      (_db.select(_db.smsLog)
            ..where((l) => l.deletedAt.isNull())
            ..orderBy([
              (l) => OrderingTerm(
                expression: l.receivedAt,
                mode: OrderingMode.desc,
              ),
            ])
            ..limit(limit))
          .get();
}
