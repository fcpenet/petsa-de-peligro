import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../core/db/database.dart';
import '../core/money.dart';
import '../features/accounts/ui/account_form.dart';
import '../features/budget/domain/budget_calculator.dart';
import '../features/budget/domain/imported.dart';
import '../features/budget/domain/item_tree.dart';
import 'providers.dart';

typedef NavDestination = ({IconData icon, String label, String path});

/// The wide-screen navigation: sections, and under Budget the month's
/// accounts, each opening just that account's expenses.
class SideNav extends StatelessWidget {
  const SideNav({
    super.key,
    required this.destinations,
    required this.selectedIndex,
    required this.onSelect,
    required this.budgetMonth,
    required this.selectedAccount,
    required this.onAccount,
  });

  final List<NavDestination> destinations;
  final int selectedIndex;
  final ValueChanged<int> onSelect;

  /// The month shown on the Budget page, or null when elsewhere.
  final String? budgetMonth;

  /// The `account` filter of the Budget page (null = all accounts).
  final String? selectedAccount;
  final ValueChanged<String?> onAccount;

  static const width = 248.0;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final budgetMonth = this.budgetMonth;
    return Material(
      key: const Key('side-nav'),
      color: scheme.surfaceContainerLow,
      child: SizedBox(
        width: width,
        child: ListView(
          padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(12, 4, 12, 16),
              child: Row(
                children: [
                  const Icon(Icons.savings, color: Color(0xFF188038), size: 28),
                  const SizedBox(width: 10),
                  Text('petsa', style: Theme.of(context).textTheme.titleLarge),
                ],
              ),
            ),
            for (final (i, d) in destinations.indexed) ...[
              _NavTile(
                key: Key('nav-${d.path}'),
                icon: d.icon,
                label: d.label,
                selected: i == selectedIndex && selectedAccount == null,
                highlighted: i == selectedIndex,
                trailing: d.path == 'budget' && budgetMonth != null
                    ? _BudgetRemaining(yearMonth: budgetMonth)
                    : null,
                onTap: () => onSelect(i),
              ),
              if (d.path == 'budget' && budgetMonth != null)
                BudgetAccountsNav(
                  yearMonth: budgetMonth,
                  selected: selectedAccount,
                  onSelect: onAccount,
                ),
            ],
          ],
        ),
      ),
    );
  }
}

class _NavTile extends StatelessWidget {
  const _NavTile({
    super.key,
    required this.icon,
    required this.label,
    required this.selected,
    required this.onTap,
    this.highlighted = false,
    this.trailing,
    this.indent = 0,
  });

  final IconData icon;
  final String label;

  /// Filled background: this is exactly what's shown.
  final bool selected;

  /// Bold label: the section that's shown (e.g. Budget while an account
  /// inside it is selected).
  final bool highlighted;
  final Widget? trailing;
  final double indent;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Padding(
      padding: EdgeInsets.only(left: indent, bottom: 2),
      child: ListTile(
        dense: indent > 0,
        visualDensity: VisualDensity.compact,
        shape: const StadiumBorder(),
        selected: selected,
        selectedColor: scheme.onSecondaryContainer,
        selectedTileColor: scheme.secondaryContainer,
        leading: Icon(icon, size: indent > 0 ? 20 : 24),
        minLeadingWidth: 0,
        horizontalTitleGap: 12,
        title: Text(
          label,
          overflow: TextOverflow.ellipsis,
          style: highlighted || selected
              ? const TextStyle(fontWeight: FontWeight.w600)
              : null,
        ),
        trailing: trailing,
        onTap: onTap,
      ),
    );
  }
}

/// What's remaining (no money set aside yet) per account in a month, plus
/// account-less collections, and in all.
class AccountLeft {
  AccountLeft({
    required this.byAccount,
    required this.collectionsLeft,
    required this.totalCents,
  });

  final Map<String, int> byAccount;

  /// The month's Remaining, as on the Budget page.
  final int totalCents;

  /// Null when the month has no account-less collections.
  final int? collectionsLeft;
}

AccountLeft accountLeftFor(List<BudgetItem> items) {
  final totals = computeMonthTotals(items: items, incomes: const []);
  final tree = ItemTree(items);
  final loose = {
    for (final i in tree.items)
      if (i.parentId == null && i.accountId == null && i.isCollection) i.id,
  };
  var unpaid = 0;
  for (final leaf in tree.leaves()) {
    if (leaf.isUnallotted && loose.contains(tree.rootOf(leaf.item).id)) {
      unpaid += leaf.cents;
    }
  }
  return AccountLeft(
    byAccount: {
      for (final MapEntry(:key, :value) in totals.byAccount.entries)
        ?key: value.unallottedCents,
    },
    collectionsLeft: loose.isEmpty ? null : unpaid,
    totalCents: totals.plannedCents,
  );
}

Widget _navAmount(BuildContext context, int? cents) =>
    cents == null || cents == 0
    ? const SizedBox.shrink()
    : Text(
        formatPeso(cents),
        style: Theme.of(context).textTheme.bodySmall
            ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      );

/// [items] as the totals count them: without supplementary card charges
/// when those are switched off.
List<BudgetItem> _counted(WidgetRef ref, List<BudgetItem> items) =>
    ref.watch(includeSupplementaryProvider) ? items : withoutImported(items);

/// The month's Remaining, beside Budget in the side nav.
class _BudgetRemaining extends ConsumerWidget {
  const _BudgetRemaining({required this.yearMonth});

  final String yearMonth;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(monthProvider(yearMonth)).value;
    final items = month == null
        ? null
        : ref.watch(itemsProvider(month.id)).value;
    if (items == null) return const SizedBox.shrink();
    return KeyedSubtree(
      key: const Key('nav-budget-remaining'),
      child: _navAmount(
        context,
        accountLeftFor(_counted(ref, items)).totalCents,
      ),
    );
  }
}

/// The accounts listed under Budget, with what's remaining in each.
class BudgetAccountsNav extends ConsumerWidget {
  const BudgetAccountsNav({
    super.key,
    required this.yearMonth,
    required this.selected,
    required this.onSelect,
  });

  final String yearMonth;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final month = ref.watch(monthProvider(yearMonth)).value;
    final accounts = ref.watch(accountsProvider).value;
    final items = month == null
        ? null
        : ref.watch(itemsProvider(month.id)).value;
    if (accounts == null || items == null) return const SizedBox.shrink();

    final used = {
      for (final i in items) ...[i.accountId, i.paidFromAccountId],
    };
    final shown = [
      for (final a in accounts)
        if (!a.archived || used.contains(a.id)) a,
    ];
    final left = accountLeftFor(_counted(ref, items));
    Widget amount(int? cents) => _navAmount(context, cents);

    return Column(
      key: const Key('nav-accounts-list'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final a in shown)
          _NavTile(
            key: Key('nav-account-${a.id}'),
            indent: 16,
            icon: accountTypeIcons[a.type]!,
            label: a.name,
            selected: selected == a.id,
            trailing: amount(left.byAccount[a.id]),
            onTap: () => onSelect(a.id),
          ),
        if (left.collectionsLeft != null)
          _NavTile(
            key: const Key('nav-account-$collectionsFilter'),
            indent: 16,
            icon: Icons.folder_outlined,
            label: 'Collections',
            selected: selected == collectionsFilter,
            trailing: amount(left.collectionsLeft),
            onTap: () => onSelect(collectionsFilter),
          ),
        _NavTile(
          key: const Key('nav-account-$incomeFilter'),
          indent: 16,
          icon: Icons.savings_outlined,
          label: 'Income',
          selected: selected == incomeFilter,
          trailing: const SizedBox.shrink(),
          onTap: () => onSelect(incomeFilter),
        ),
        const SizedBox(height: 8),
      ],
    );
  }
}

/// The Budget page's `account` value for the account-less collections card.
const collectionsFilter = 'collections';

/// The Budget page's `account` value for showing only the income.
const incomeFilter = 'income';

/// The Budget page for [yearMonth], optionally showing one account.
String budgetLocation(String yearMonth, [String? account]) => account == null
    ? '/budget/$yearMonth'
    : '/budget/$yearMonth?account=${Uri.encodeQueryComponent(account)}';
