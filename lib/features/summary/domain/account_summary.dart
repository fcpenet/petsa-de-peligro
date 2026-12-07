import '../../../core/db/database.dart';
import '../../budget/domain/budget_calculator.dart';
import '../../budget/domain/item_tree.dart';

/// One account's month: what was budgeted from it and how far along it is.
class AccountSummary {
  const AccountSummary({
    required this.account,
    required this.budgetedCents,
    required this.plannedCents,
    required this.allottedCents,
    this.chargedCents = 0,
    required this.paidCents,
    required this.balanceCents,
    required this.items,
  });

  final Account account;

  /// Everything budgeted from this account (sub-expenses included).
  final int budgetedCents;

  /// Still planned: not moved into the account yet.
  final int plannedCents;

  /// In the account, waiting to be paid.
  final int allottedCents;

  /// Charged to a card, bill not paid yet ("to settle").
  final int chargedCents;

  /// Paid (for a credit card: settled).
  final int paidCents;

  /// Spare (positive) or short (negative) after expenses paid from another
  /// account than planned, and transfers.
  final int balanceCents;

  /// The expenses budgeted from this account, sub-expenses included.
  final List<BudgetItem> items;

  bool get isCard => account.type == AccountType.creditCard;

  /// Not paid yet (planned, allotted or charged).
  int get leftCents => plannedCents + allottedCents + chargedCents;

  /// For a card: not charged to it yet.
  int get notChargedCents => plannedCents + allottedCents;

  /// Share paid, 0–1.
  double get progress => budgetedCents == 0 ? 0 : paidCents / budgetedCents;

  bool get isEmpty => budgetedCents == 0 && balanceCents == 0 && items.isEmpty;
}

/// Totals for a group of accounts (all accounts, or all cards).
class SummaryGroup {
  SummaryGroup(this.accounts);

  final List<AccountSummary> accounts;

  int _sum(int Function(AccountSummary) f) =>
      accounts.fold(0, (s, a) => s + f(a));

  int get budgetedCents => _sum((a) => a.budgetedCents);
  int get plannedCents => _sum((a) => a.plannedCents);
  int get allottedCents => _sum((a) => a.allottedCents);
  int get chargedCents => _sum((a) => a.chargedCents);
  int get notChargedCents => _sum((a) => a.notChargedCents);
  int get paidCents => _sum((a) => a.paidCents);
  int get leftCents => _sum((a) => a.leftCents);
}

class MonthSummary {
  const MonthSummary({
    required this.accounts,
    required this.cards,
    required this.hiddenCount,
  });

  /// Cash, bank and e-wallet accounts with something this month.
  final SummaryGroup accounts;

  /// Credit cards with something this month.
  final SummaryGroup cards;

  /// Accounts left out because nothing touches them this month.
  final int hiddenCount;
}

/// The day an expense counts on for a date range: the day it was charged
/// to a card (also once the bill is paid, so a range can match a card
/// statement), else its payment date once paid, otherwise its due day in
/// its month ([yearMonth], e.g. '2026-11'), or the 1st when it has no due
/// day. Due days past the month's end (31 in February) fall on its last
/// day.
DateTime itemDate(BudgetItem item, String yearMonth) {
  final chargedAt = item.chargedAt;
  if ((item.status == ItemStatus.charged || item.status == ItemStatus.paid) &&
      chargedAt != null) {
    return DateTime(chargedAt.year, chargedAt.month, chargedAt.day);
  }
  final paidAt = item.paidAt;
  if (item.status == ItemStatus.paid && paidAt != null) {
    return DateTime(paidAt.year, paidAt.month, paidAt.day);
  }
  final [year, month] = [for (final p in yearMonth.split('-')) int.parse(p)];
  final lastDay = DateTime(year, month + 1, 0).day;
  final day = (item.dueDay ?? 1).clamp(1, lastDay);
  return DateTime(year, month, day);
}

/// Inclusive range of days.
typedef DayRange = ({DateTime from, DateTime to});

/// Whether [day] (a date without time) is inside [range].
bool isInRange(DateTime day, DayRange range) => _inRange(day, range);

bool _inRange(DateTime day, DayRange range) =>
    !day.isBefore(range.from) && !day.isAfter(range.to);

/// Splits a month by account, with credit cards on their own. Accounts
/// with nothing this month are left out (archived ones always are, unless
/// used).
MonthSummary summarizeMonth({
  required List<Account> accounts,
  required List<BudgetItem> items,
  List<Transfer> transfers = const [],
}) => _summarize(accounts: accounts, items: items, transfers: transfers);

/// Like [summarizeMonth], but over [range]: items from any month count when
/// their [itemDate] falls in it (collections are kept so sub-expenses find
/// their account), and transfers by the day they were made.
/// [yearMonthOf] maps month ids to 'YYYY-MM'.
MonthSummary summarizeRange({
  required List<Account> accounts,
  required List<BudgetItem> items,
  required Map<String, String> yearMonthOf,
  required DayRange range,
  List<Transfer> transfers = const [],
}) {
  final parents = {for (final i in items) ?i.parentId};
  bool inRange(BudgetItem i) {
    final ym = yearMonthOf[i.monthId];
    return ym != null && _inRange(itemDate(i, ym), range);
  }

  return _summarize(
    accounts: accounts,
    items: [
      for (final i in items)
        // A collection is kept so its sub-expenses find their account;
        // out of range, its unused budget doesn't count (as if done).
        if (i.isCollection)
          inRange(i) ? i : i.copyWith(status: ItemStatus.paid)
        else if (i.parentId == null && parents.contains(i.id))
          i
        // A budget line is kept so its purchases find their account; out
        // of range, what it has left doesn't count (as if done).
        else if (parents.contains(i.id))
          inRange(i) ? i : i.copyWith(status: ItemStatus.paid)
        else if (inRange(i))
          i,
    ],
    transfers: [
      for (final t in transfers)
        if (_inRange(
          DateTime(
            t.transferredAt.year,
            t.transferredAt.month,
            t.transferredAt.day,
          ),
          range,
        ))
          t,
    ],
  );
}

MonthSummary _summarize({
  required List<Account> accounts,
  required List<BudgetItem> items,
  List<Transfer> transfers = const [],
}) {
  final live = items.where((i) => i.deletedAt == null).toList();
  final totals = computeMonthTotals(
    items: live,
    incomes: const [],
    transfers: transfers,
  );
  final tree = ItemTree(live);

  final summaries = <AccountSummary>[];
  var hidden = 0;
  for (final account in accounts) {
    final t = totals.byAccount[account.id];
    final summary = AccountSummary(
      account: account,
      budgetedCents: t?.allottedCents ?? 0,
      plannedCents: t?.plannedCents ?? 0,
      allottedCents:
          (t?.remainingCents ?? 0) -
          (t?.plannedCents ?? 0) -
          (t?.chargedCents ?? 0),
      chargedCents: t?.chargedCents ?? 0,
      paidCents: t?.paidCents ?? 0,
      balanceCents: totals.balanceByAccount[account.id] ?? 0,
      items: [
        for (final i in live)
          if (!i.isCollection &&
              !tree.hasChildren(i.id) &&
              tree.accountOf(i) == account.id)
            i,
      ],
    );
    if (summary.isEmpty) {
      if (!account.archived) hidden++;
    } else {
      summaries.add(summary);
    }
  }
  return MonthSummary(
    accounts: SummaryGroup([
      for (final s in summaries)
        if (!s.isCard) s,
    ]),
    cards: SummaryGroup([
      for (final s in summaries)
        if (s.isCard) s,
    ]),
    hiddenCount: hidden,
  );
}
