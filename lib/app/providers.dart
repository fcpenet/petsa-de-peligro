import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:url_launcher/url_launcher.dart';

import '../core/db/database.dart';
import '../core/prefs/local_store.dart';
import '../features/accounts/data/account_repository.dart';
import '../features/budget/data/budget_repository.dart';
import '../features/summary/domain/account_summary.dart' show DayRange;
import '../features/tags/data/tag_repository.dart';
import '../features/templates/data/template_repository.dart';

/// The app database. Overridden in tests with an in-memory database.
final databaseProvider = Provider<AppDatabase>((ref) {
  final db = AppDatabase.open();
  ref.onDispose(db.close);
  return db;
});

final budgetRepositoryProvider = Provider<BudgetRepository>(
  (ref) => BudgetRepository(ref.watch(databaseProvider)),
);

final accountRepositoryProvider = Provider<AccountRepository>(
  (ref) => AccountRepository(ref.watch(databaseProvider)),
);

/// All accounts, archived included (the sheet decides what to show).
final accountsProvider = StreamProvider<List<Account>>(
  (ref) =>
      ref.watch(accountRepositoryProvider).watchAccounts(includeArchived: true),
);

/// The month row for 'YYYY-MM', created on first visit.
final monthProvider = FutureProvider.family<Month, String>(
  (ref, yearMonth) =>
      ref.watch(budgetRepositoryProvider).ensureMonth(yearMonth),
);

final itemsProvider = StreamProvider.family<List<BudgetItem>, String>(
  (ref, monthId) => ref.watch(budgetRepositoryProvider).watchItems(monthId),
);

final topUpsProvider = StreamProvider.family<List<TopUp>, String>(
  (ref, monthId) => ref.watch(budgetRepositoryProvider).watchTopUps(monthId),
);

final transfersProvider = StreamProvider.family<List<Transfer>, String>(
  (ref, monthId) => ref.watch(budgetRepositoryProvider).watchTransfers(monthId),
);

final incomesProvider = StreamProvider.family<List<Income>, String>(
  (ref, monthId) => ref.watch(budgetRepositoryProvider).watchIncomes(monthId),
);

final templateRepositoryProvider = Provider<TemplateRepository>(
  (ref) => TemplateRepository(ref.watch(databaseProvider)),
);

final templatesProvider = StreamProvider<List<TemplateRow>>(
  (ref) => ref.watch(templateRepositoryProvider).watchTemplates(),
);

/// A credit card's no-login links that are turned on.
final cardSharesProvider = StreamProvider.family<List<CardShare>, String>(
  (ref, accountId) =>
      ref.watch(accountRepositoryProvider).watchCardShares(accountId),
);

/// A card's supplementary cardholders (from the bank-text import).
final supplementaryHoldersProvider =
    FutureProvider.family<List<String>, String>(
      (ref, accountId) =>
          ref.watch(accountRepositoryProvider).supplementaryHolders(accountId),
    );

final institutionsProvider = StreamProvider<List<Institution>>(
  (ref) => ref.watch(accountRepositoryProvider).watchInstitutions(),
);

/// Statuses the Budget list shows. Kept while switching months.
class ShownStatuses extends Notifier<Set<ItemStatus>> {
  @override
  Set<ItemStatus> build() => ItemStatus.values.toSet();

  void toggle(ItemStatus status) => state = state.contains(status)
      ? ({...state}..remove(status))
      : {...state, status};

  void showAll() => state = ItemStatus.values.toSet();

  /// Shows exactly [statuses].
  void only(Set<ItemStatus> statuses) => state = {...statuses};
}

final shownStatusesProvider = NotifierProvider<ShownStatuses, Set<ItemStatus>>(
  ShownStatuses.new,
);

/// Whether the Summary counts supplementary card charges (the collections
/// bank texts fill). On until turned off; not kept across app restarts.
/// Whether Summary counts supplementary card charges (added from bank
/// texts). Remembered in this browser.
class IncludeSupplementary extends Notifier<bool> {
  static const _key = 'petsa.includeSupplementary';

  @override
  bool build() => readLocal(_key) != 'false';

  void set(bool include) {
    writeLocal(_key, include ? null : 'false');
    state = include;
  }
}

final includeSupplementaryProvider =
    NotifierProvider<IncludeSupplementary, bool>(IncludeSupplementary.new);

/// Expenses that can fall in a date range, with each one's 'YYYY-MM'.
final rangeItemsProvider =
    StreamProvider.family<List<(BudgetItem, String)>, DayRange>(
      (ref, range) => ref
          .watch(budgetRepositoryProvider)
          .watchItemsBetween(range.from, range.to),
    );

final rangeTransfersProvider = StreamProvider.family<List<Transfer>, DayRange>(
  (ref, range) => ref
      .watch(budgetRepositoryProvider)
      .watchTransfersBetween(range.from, range.to),
);

/// A span of months, 'YYYY-MM' to 'YYYY-MM' inclusive.
typedef MonthSpan = ({String from, String to});

final spanItemsProvider =
    StreamProvider.family<List<(BudgetItem, String)>, MonthSpan>(
      (ref, span) => ref
          .watch(budgetRepositoryProvider)
          .watchItemsInMonths(span.from, span.to),
    );

final spanIncomesProvider =
    StreamProvider.family<List<(Income, String)>, MonthSpan>(
      (ref, span) => ref
          .watch(budgetRepositoryProvider)
          .watchIncomesInMonths(span.from, span.to),
    );

final spanTopUpsProvider =
    StreamProvider.family<List<(TopUp, String)>, MonthSpan>(
      (ref, span) => ref
          .watch(budgetRepositoryProvider)
          .watchTopUpsInMonths(span.from, span.to),
    );

final tagRepositoryProvider = Provider<TagRepository>(
  (ref) => TagRepository(ref.watch(databaseProvider)),
);

/// Live tags (main tags and subtags).
final tagsProvider = StreamProvider<List<Tag>>(
  (ref) => ref.watch(tagRepositoryProvider).watchTags(),
);

/// How many expenses use each tag directly.
final tagUsageProvider = StreamProvider<Map<String, int>>(
  (ref) => ref.watch(tagRepositoryProvider).watchUsage(),
);

/// Opens [url]: a new tab on the web, the browser on a phone. Returns
/// whether it could. Overridden in tests.
final openUrlProvider = Provider<Future<bool> Function(String url)>(
  (ref) =>
      (url) => launchUrl(Uri.parse(url), webOnlyWindowName: '_blank'),
);
