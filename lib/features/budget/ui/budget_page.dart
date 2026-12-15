import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../app/side_nav.dart';
import '../../../core/db/database.dart';
import '../../../core/money.dart';
import '../../../core/ui/adaptive.dart';
import '../../accounts/ui/account_form.dart';
import '../../templates/ui/template_widgets.dart';
import '../data/budget_repository.dart';
import '../domain/breakdown.dart';
import '../domain/imported.dart';
import '../domain/budget_calculator.dart';
import '../domain/item_tree.dart';
import '../domain/status_filter.dart';
import '../domain/status_planner.dart';
import 'item_form.dart';
import 'simple_forms.dart';
import 'status_button.dart';
import 'supplementary_toggle.dart';

/// The month as a list: totals, one section per account (collections inside
/// their account), income. With an account selected, just that account.
/// Route: `/budget/:yearMonth[?account=<id>|collections|income]`.
class BudgetPage extends ConsumerWidget {
  const BudgetPage({super.key, required this.yearMonth, this.accountId});

  final String yearMonth;

  /// Show only this account (or [collectionsFilter] / [incomeFilter]);
  /// null = everything.
  final String? accountId;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    return switch (ref.watch(monthProvider(yearMonth))) {
      AsyncData(:final value) => BudgetView(
        key: ValueKey(value.id),
        month: value,
        accountId: accountId,
      ),
      AsyncError(:final error) => Scaffold(
        body: Center(child: Text('Could not load the month: $error')),
      ),
      _ => const Scaffold(body: Center(child: CircularProgressIndicator())),
    };
  }
}

class BudgetView extends ConsumerStatefulWidget {
  const BudgetView({super.key, required this.month, this.accountId});

  final Month month;
  final String? accountId;

  @override
  ConsumerState<BudgetView> createState() => _BudgetViewState();
}

class _BudgetViewState extends ConsumerState<BudgetView> {
  /// Checkbox changes shown immediately, until the database catches up.
  final Map<String, BudgetItem> _overrides = {};
  final Set<String> _settled = {};

  /// Rebalance suggestions hidden with "Not now", until they change.
  String? _dismissedMoves;

  /// On a phone, cards start collapsed to their header; these are the ones
  /// opened (account id, or 'collections', 'none', 'transfers', 'income').
  final Set<String> _open = {};
  final Map<String, GlobalKey> _sectionKeys = {};
  GlobalKey _sectionKey(String id) =>
      _sectionKeys.putIfAbsent(id, () => GlobalKey());

  bool _searching = false;
  final _search = TextEditingController();

  @override
  void dispose() {
    _search.dispose();
    super.dispose();
  }

  void _toggleOpen(String id) =>
      setState(() => _open.contains(id) ? _open.remove(id) : _open.add(id));

  /// Opens the card [id] and scrolls to it.
  void _jumpTo(String id) {
    setState(() => _open.add(id));
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final target = _sectionKey(id).currentContext;
      if (target == null || !target.mounted) return;
      Scrollable.ensureVisible(
        target,
        duration: const Duration(milliseconds: 300),
        curve: Curves.easeOutCubic,
      );
    });
  }

  Future<void> _showJumpSheet(List<_JumpEntry> entries) async {
    final id = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.8,
      ),
      builder: (context) => SafeArea(
        child: ListView(
          key: const Key('jump-sheet'),
          shrinkWrap: true,
          children: [
            for (final e in entries)
              ListTile(
                key: ValueKey('jump-${e.id}'),
                leading: Icon(e.icon),
                title: Text(e.label),
                trailing: Text(e.trailing),
                onTap: () => Navigator.pop(context, e.id),
              ),
          ],
        ),
      ),
    );
    if (id != null && mounted) _jumpTo(id);
  }

  void _setSearching(bool on) => setState(() {
    _searching = on;
    if (!on) _search.clear();
  });

  String get _monthId => widget.month.id;
  BudgetRepository get _repo => ref.read(budgetRepositoryProvider);

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  /// Whether [item] is a card expense (so it can be charged): not a
  /// collection or line, paid from a card (its own, or inherited).
  static bool _onCard(BudgetItem item, ItemTree tree, Set<String> cards) =>
      !item.isCollection &&
      !tree.hasChildren(item.id) &&
      cards.contains(tree.accountOf(item));

  /// Where a tap on the status button takes [item]. Card expenses go
  /// planned → charged → paid (undoing paid leaves it charged); everything
  /// else toggles paid / allotted.
  static ItemStatus _nextStatus(
    BudgetItem item,
    ItemTree tree,
    Set<String> cards,
  ) {
    final onCard = _onCard(item, tree, cards);
    return switch (item.status) {
      ItemStatus.paid => onCard ? ItemStatus.charged : ItemStatus.allotted,
      ItemStatus.charged => ItemStatus.paid,
      _ => onCard ? ItemStatus.charged : ItemStatus.paid,
    };
  }

  /// Expenses picked with a long press, for changing many at once.
  final Set<String> _selected = {};

  void _toggleSelected(BudgetItem item) => setState(
    () => _selected.contains(item.id)
        ? _selected.remove(item.id)
        : _selected.add(item.id),
  );

  Future<void> _setSelectedStatus(ItemStatus status) async {
    final ids = _selected.toList();
    setState(_selected.clear);
    try {
      final n = await _repo.setStatusMany(ids, status);
      final skipped = ids.length - n;
      _toast(
        'Marked $n as ${statusLabels[status]!.toLowerCase()}'
        '${skipped > 0 ? ' · $skipped not on a card' : ''}',
      );
    } catch (e) {
      _toast('Could not save: $e');
    }
  }

  Future<void> _deleteSelected() async {
    final ids = _selected.toList();
    final ok = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(
          'Delete ${ids.length} expense${ids.length == 1 ? '' : 's'}?',
        ),
        content: const Text('Collections are deleted with their sub-expenses.'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            key: const Key('confirm-delete-selected'),
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;
    setState(_selected.clear);
    try {
      final n = await _repo.deleteItems(ids);
      _toast('Deleted $n expense${n == 1 ? '' : 's'}');
    } catch (e) {
      _toast('Could not delete: $e');
    }
  }

  void _toggle(BudgetItem item, List<BudgetItem> items, Set<String> cards) {
    final status = _nextStatus(item, ItemTree(items), cards);
    final now = DateTime.now();
    final patches = planStatusChange(
      ItemFamily(items),
      targetId: item.id,
      status: status,
      paidAt: now,
      now: now,
    );
    final changes = {
      for (final MapEntry(key: id, value: patch) in patches.entries)
        if (items.where((i) => i.id == id).firstOrNull case final i?)
          id: i.copyWith(
            status: patch.status,
            paidAt: Value(patch.paidAt),
            chargedAt: status == ItemStatus.charged && id == item.id
                ? Value(now)
                : Value(i.chargedAt),
          ),
    };
    setState(() {
      _overrides.addAll(changes);
      _settled.removeAll(changes.keys);
    });
    _repo
        .setStatus(item.id, status, paidAt: now)
        .then(
          (_) => _settled.addAll(changes.keys),
          onError: (Object e) {
            if (!mounted) return;
            setState(() => changes.keys.forEach(_overrides.remove));
            _toast('Could not save: $e');
          },
        );
  }

  @override
  Widget build(BuildContext context) {
    ref.listen(itemsProvider(_monthId), (_, next) {
      if (next.hasValue && _settled.isNotEmpty) {
        setState(() {
          _settled.forEach(_overrides.remove);
          _settled.clear();
        });
      }
    });

    final itemsAsync = ref.watch(itemsProvider(_monthId));
    final incomesAsync = ref.watch(incomesProvider(_monthId));
    final topUpsAsync = ref.watch(topUpsProvider(_monthId));
    final transfersAsync = ref.watch(transfersProvider(_monthId));
    final accountsAsync = ref.watch(accountsProvider);
    final error =
        itemsAsync.error ??
        incomesAsync.error ??
        topUpsAsync.error ??
        transfersAsync.error ??
        accountsAsync.error;
    final loaded =
        itemsAsync.hasValue &&
        incomesAsync.hasValue &&
        topUpsAsync.hasValue &&
        transfersAsync.hasValue &&
        accountsAsync.hasValue;

    Widget body;
    if (error != null) {
      body = Center(child: Text('Something went wrong: $error'));
    } else if (!loaded) {
      body = const Center(child: CircularProgressIndicator());
    } else {
      final items = [
        for (final i in itemsAsync.requireValue) _overrides[i.id] ?? i,
      ];
      body = _content(
        items,
        incomesAsync.requireValue,
        topUpsAsync.requireValue,
        transfersAsync.requireValue,
        accountsAsync.requireValue,
      );
    }

    // Selected expenses that still exist.
    final allItems = itemsAsync.value ?? const <BudgetItem>[];
    final selected = [
      for (final i in allItems)
        if (_selected.contains(i.id)) _overrides[i.id] ?? i,
    ];
    final cards = {
      for (final a in accountsAsync.value ?? const <Account>[])
        if (a.type == AccountType.creditCard) a.id,
    };

    return PopScope(
      canPop: selected.isEmpty,
      onPopInvokedWithResult: (didPop, _) {
        if (!didPop) setState(_selected.clear);
      },
      child: Scaffold(
        bottomNavigationBar: selected.isEmpty
            ? null
            : _SelectionBar(
                count: selected.length,
                totalCents: selected.fold(0, (s, i) => s + i.amountCents),
                canCharge: selected.any(
                  (i) => _onCard(i, ItemTree(allItems), cards),
                ),
                onStatus: _setSelectedStatus,
                onDelete: _deleteSelected,
                onClose: () => setState(_selected.clear),
              ),
        appBar: AppBar(
          title: MonthSwitcher(
            yearMonth: widget.month.yearMonth,
            onChanged: (ym) => context.go(budgetLocation(ym, widget.accountId)),
          ),
          centerTitle: true,
          actions: [
            TemplatesMenu(month: widget.month, onMessage: _toast),
            PopupMenuButton<String>(
              key: const Key('add-menu'),
              tooltip: 'Add',
              icon: const Icon(Icons.add_circle_outline),
              onSelected: (v) => switch (v) {
                'income' => showIncomeForm(context, monthId: _monthId),
                'transfer' => showTransferForm(context, monthId: _monthId),
                'account' => showAccountForm(context),
                _ => null,
              },
              itemBuilder: (_) => const [
                PopupMenuItem(value: 'income', child: Text('Add income')),
                PopupMenuItem(value: 'transfer', child: Text('Move money')),
                PopupMenuItem(value: 'account', child: Text('Add account')),
              ],
            ),
          ],
        ),
        floatingActionButton: selected.isNotEmpty
            ? null
            : FloatingActionButton.extended(
                key: const Key('add-expense'),
                onPressed: () => showItemForm(
                  context,
                  monthId: _monthId,
                  accountId:
                      accountsAsync.value?.any(
                            (a) => a.id == widget.accountId,
                          ) ??
                          false
                      ? widget.accountId
                      : null,
                ),
                icon: const Icon(Icons.add),
                label: const Text('Expense'),
              ),
        body: body,
      ),
    );
  }

  Widget _content(
    List<BudgetItem> items,
    List<Income> incomes,
    List<TopUp> topUps,
    List<Transfer> transfers,
    List<Account> accounts,
  ) {
    // Supplementary card charges can be left out of the totals (they stay
    // listed, marked "Not counted").
    final imported = importedIds(items);
    final notCounted = ref.watch(includeSupplementaryProvider)
        ? const <String>{}
        : imported;
    final counted = notCounted.isEmpty
        ? items
        : [
            for (final i in items)
              if (!notCounted.contains(i.id)) i,
          ];
    final totals = computeMonthTotals(
      items: counted,
      incomes: incomes,
      topUps: topUps,
      transfers: transfers,
    );
    // Each collection's own figures, counted or not.
    // Everything, counted or not: each collection's own figures, and card
    // bills (paying one settles every charge on it).
    final everything = notCounted.isEmpty
        ? totals
        : computeMonthTotals(items: items, incomes: const []);
    final byParent = everything.byParent;
    final moves = totals.suggestedTransfers;
    final movesKey = moves.join();
    final used = {
      for (final i in items) ...[i.accountId, i.paidFromAccountId],
      ...totals.balanceByAccount.keys,
    };
    final shownAccounts = [
      for (final a in accounts)
        if (!a.archived || used.contains(a.id)) a,
    ];
    final accountName = {for (final a in accounts) a.id: a.name};
    final cardIds = {
      for (final a in accounts)
        if (a.type == AccountType.creditCard) a.id,
    };
    final tree = ItemTree(items);
    final leaves = notCounted.isEmpty
        ? tree.leaves()
        : ItemTree(counted).leaves();
    // Collections without an account get their own card; anything else
    // without one (only old data) is listed until an account is chosen.
    final looseCollections = [
      for (final i in items)
        if (i.parentId == null && i.accountId == null && i.isCollection) i,
    ];
    final orphans = [
      for (final i in items)
        if (i.parentId == null && i.accountId == null && !i.isCollection) i,
    ];

    final controls = _RowControls(
      selected: _selected,
      onSelect: _toggleSelected,
      nextStatus: (i) => _nextStatus(i, tree, cardIds),
    );
    final filter = StatusFilter(
      items,
      ref.watch(shownStatusesProvider),
      query: _searching ? _search.text : '',
    );
    // Phones collapse cards to their header, except while filtering (so
    // every match shows).
    final collapsible = isNarrow(context) && !filter.isActive;
    bool? expanded(String id) => collapsible ? _open.contains(id) : null;
    Widget keyed(String id, Widget card) =>
        KeyedSubtree(key: _sectionKey(id), child: card);
    List<BudgetItem> topLevel(Account? account, {bool collections = false}) => [
      for (final i
          in account == null
              ? (collections ? looseCollections : orphans)
              : [
                  for (final i in items)
                    if (i.parentId == null && i.accountId == account.id) i,
                ])
        if (filter.matches(i)) i,
    ];
    // What to list under each collection and line.
    final visibleChildren = {
      for (final i in items)
        if (i.isCollection || tree.hasChildren(i.id))
          i.id: filter.childrenOf(i.id),
    };
    // While filtering, sections with nothing to show are hidden.
    bool showSection(Account? account, {bool collections = false}) =>
        !filter.isActive ||
        topLevel(account, collections: collections).isNotEmpty;
    final nothingMatches =
        filter.isActive &&
        !shownAccounts.any(showSection) &&
        !(looseCollections.isNotEmpty &&
            showSection(null, collections: true)) &&
        !(orphans.isNotEmpty && showSection(null));

    String sectionId(Account? account, {bool collections = false}) =>
        account?.id ?? (collections ? 'collections' : 'none');
    Widget section(
      Account? account, {
      bool collections = false,
      bool collapse = true,
    }) {
      final id = sectionId(account, collections: collections);
      return keyed(
        id,
        _AccountSection(
          expanded: collapse ? expanded(id) : null,
          onHeaderTap: () => _toggleOpen(id),
          account: account,
          collectionsCard: collections,
          controls: controls,
          items: topLevel(account, collections: collections),
          leaves: [
            for (final l in leaves)
              if (tree.rootOf(l.item).id case final root
                  when topLevel(
                    account,
                    collections: collections,
                  ).any((t) => t.id == root))
                l,
          ],
          childrenOf: visibleChildren,
          totals: totals,
          byParent: byParent,
          billCents: everything.byAccount[account?.id]?.chargedCents ?? 0,
          notCounted: notCounted,
          accountName: accountName,
          onToggle: (i) => _toggle(i, items, cardIds),
          onEdit: (i) => showItemForm(context, monthId: _monthId, existing: i),
          onAdd: account == null
              ? null
              : () => showItemForm(
                  context,
                  monthId: _monthId,
                  accountId: account.id,
                ),
          onAddSub: (c) =>
              showItemForm(context, monthId: _monthId, parentId: c.id),
          onAllot: account == null
              ? null
              : () async {
                  final n = await _repo.allotAccount(_monthId, account.id);
                  _toast(
                    'Marked $n expense${n == 1 ? '' : 's'} in '
                    '${account.name} as allotted',
                  );
                },
          onSettle: account == null || !cardIds.contains(account.id)
              ? null
              : () async {
                  final n = await _repo.settleCard(_monthId, account.id);
                  _toast(
                    'Paid the ${account.name} bill: $n '
                    'expense${n == 1 ? '' : 's'}',
                  );
                },
        ),
      );
    }

    final focusAccount = shownAccounts
        .where((a) => a.id == widget.accountId)
        .firstOrNull;
    final focusCollections =
        widget.accountId == collectionsFilter && looseCollections.isNotEmpty;
    final focusIncome = widget.accountId == incomeFilter;
    final chips = isNarrow(context) && (shownAccounts.isNotEmpty)
        ? _AccountChips(
            accounts: shownAccounts,
            hasCollections: looseCollections.isNotEmpty,
            selected:
                focusAccount?.id ??
                (focusCollections
                    ? collectionsFilter
                    : focusIncome
                    ? incomeFilter
                    : null),
            onSelect: (id) =>
                context.go(budgetLocation(widget.month.yearMonth, id)),
          )
        : null;
    const filterEmpty = Card(
      key: Key('filter-empty'),
      child: Padding(
        padding: EdgeInsets.all(16),
        child: Text('No expenses match the selected statuses.'),
      ),
    );

    // The pinned bar: what still needs money in what's shown, and quick
    // filters for what isn't paid yet or is only charged.
    bool inLoose(Leaf l) =>
        looseCollections.any((c) => c.id == tree.rootOf(l.item).id);
    final scopeLeaves = [
      for (final l in leaves)
        if (filter.matchesQuery(l.item) &&
            (focusAccount != null
                ? l.accountId == focusAccount.id
                : !focusCollections || inLoose(l)))
          l,
    ];
    final remainingIn = {
      for (final a in shownAccounts)
        a.id: totals.byAccount[a.id]?.unallottedCents ?? 0,
    };
    String leftText(int cents) =>
        cents == 0 ? 'Nothing remaining' : '${formatPeso(cents)} remaining';
    final unfocused = focusAccount == null && !focusCollections && !focusIncome;
    final jumpEntries = [
      for (final a in shownAccounts)
        if (showSection(a))
          _JumpEntry(
            a.id,
            accountTypeIcons[a.type]!,
            a.name,
            leftText(remainingIn[a.id]!),
          ),
      if (looseCollections.isNotEmpty && showSection(null, collections: true))
        _JumpEntry(
          'collections',
          Icons.folder_outlined,
          'Collections',
          leftText(
            leaves
                .where((l) => inLoose(l) && l.isUnallotted)
                .fold(0, (s, l) => s + l.cents),
          ),
        ),
      if (orphans.isNotEmpty && showSection(null))
        _JumpEntry('none', Icons.help_outline, 'No account', ''),
      if (transfers.isNotEmpty)
        _JumpEntry(
          'transfers',
          Icons.swap_horiz,
          'Transfers',
          formatPeso(transfers.fold(0, (s, t) => s + t.amountCents)),
        ),
      _JumpEntry(
        'income',
        Icons.savings_outlined,
        'Income',
        '${formatPeso(totals.receivedCents)} of '
            '${formatPeso(totals.incomeCents)}',
      ),
    ];
    final pinned = _LeftToPayBar(
      header: chips,
      showFilter: !focusIncome,
      searching: _searching,
      searchController: _search,
      onSearchChanged: (_) => setState(() {}),
      onSearching: _setSearching,
      onJump: isNarrow(context) && unfocused
          ? () => _showJumpSheet(jumpEntries)
          : null,
      breakdown: focusAccount != null
          ? Breakdown.ofAccount(totals.byAccount[focusAccount.id])
          : focusCollections
          ? Breakdown.ofLeaves(scopeLeaves)
          : Breakdown.ofMonth(totals),
      isCard: focusAccount?.type == AccountType.creditCard,
      scope: focusAccount?.name ?? (focusCollections ? 'Collections' : null),
      leaves: scopeLeaves,
      showCharged:
          cardIds.isNotEmpty ||
          scopeLeaves.any((l) => l.status == ItemStatus.charged),
      shown: filter.shown,
      onOnly: ref.read(shownStatusesProvider.notifier).only,
    );

    Widget incomeSection({bool collapse = true}) => keyed(
      'income',
      _IncomeSection(
        expanded: collapse && isNarrow(context)
            ? _open.contains('income')
            : null,
        onHeaderTap: () => _toggleOpen('income'),
        incomes: incomes,
        totals: totals,
        lastTopUp: {for (final t in topUps) t.incomeId: t.receivedAt},
        onTopUp: (i) => showTopUpForm(context, income: i),
        onEdit: (i) => showIncomeForm(context, monthId: _monthId, existing: i),
        onAdd: () => showIncomeForm(context, monthId: _monthId),
      ),
    );

    if (focusIncome) {
      return _withPinned(
        pinned,
        ListView(
          key: const Key('income-view'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
          children: [incomeSection(collapse: false)],
        ),
      );
    }

    if (focusAccount != null || focusCollections) {
      final id = focusAccount?.id;
      final byId = tree.byId;
      // Sub-expenses and purchases charged here from collections in other
      // places.
      final elsewhere = [
        if (id != null)
          for (final i in items)
            if (i.parentId != null &&
                !tree.hasChildren(i.id) &&
                i.accountId == id &&
                byId[i.parentId] != null &&
                tree.accountOf(byId[i.parentId]!) != id &&
                filter.matches(i))
              i,
      ];
      String whereIn(BudgetItem i) => [
        for (BudgetItem? p = tree.parentOf(i); p != null; p = tree.parentOf(p))
          p.name,
      ].reversed.join(' › ');
      final accountTransfers = [
        for (final t in transfers)
          if (t.fromAccountId == id || t.toAccountId == id) t,
      ];
      final showMain = focusCollections
          ? showSection(null, collections: true)
          : showSection(focusAccount);
      return _withPinned(
        pinned,
        ListView(
          key: const Key('account-view'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
          children: [
            if (imported.any(
              (i) => id != null && tree.accountOf(tree.byId[i]!) == id,
            ))
              const SupplementaryToggle(),
            if (showMain)
              section(
                focusAccount,
                collections: focusCollections,
                collapse: false,
              )
            else if (elsewhere.isEmpty)
              filterEmpty,
            if (elsewhere.isNotEmpty)
              Card(
                key: Key('elsewhere-$id'),
                child: Column(
                  children: [
                    _SectionHeader(
                      leading: const Icon(Icons.call_split),
                      title: 'From other collections',
                      subtitle:
                          'Sub-expenses charged to '
                          '${focusAccount!.name}',
                      trailing: formatPeso(
                        elsewhere.fold(0, (s, i) => s + i.amountCents),
                      ),
                    ),
                    for (final i in elsewhere)
                      _ItemRow(
                        item: i,
                        controls: controls,
                        extra: 'In ${whereIn(i)}',
                        paidFrom: accountName[i.paidFromAccountId],
                        onToggle: () => _toggle(i, items, cardIds),
                        onTap: () => showItemForm(
                          context,
                          monthId: _monthId,
                          existing: i,
                        ),
                      ),
                  ],
                ),
              ),
            if (accountTransfers.isNotEmpty)
              _TransfersSection(
                transfers: accountTransfers,
                accountName: accountName,
                onEdit: (t) =>
                    showTransferForm(context, monthId: _monthId, existing: t),
              ),
          ],
        ),
      );
    }

    return _withPinned(
      pinned,
      ListView(
        key: const Key('budget-list'),
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
        // Build every card so "Jump to" can scroll to any of them; a month
        // is a few dozen rows.
        scrollCacheExtent: const ScrollCacheExtent.pixels(20000),
        children: [
          if (onlyImported(items) && incomes.isEmpty)
            EmptyMonthBanner(month: widget.month, onMessage: _toast),
          _SummaryCard(totals: totals),
          if (imported.isNotEmpty) const SupplementaryToggle(),
          if (moves.isNotEmpty && movesKey != _dismissedMoves)
            _RebalanceCard(
              moves: moves,
              accountName: accountName,
              onMoved: (m) async {
                await _repo.addTransfer(
                  monthId: _monthId,
                  fromAccountId: m.fromAccountId,
                  toAccountId: m.toAccountId,
                  amountCents: m.amountCents,
                  transferredAt: DateTime.now(),
                );
                _toast(
                  'Recorded ${formatPeso(m.amountCents)} moved to '
                  '${accountName[m.toAccountId]}',
                );
              },
              onDismiss: () => setState(() => _dismissedMoves = movesKey),
            ),
          if (accounts.isEmpty)
            Card(
              child: ListTile(
                leading: const Icon(Icons.account_balance),
                title: const Text('Add your first account'),
                subtitle: const Text(
                  'Banks, cards and wallets you pay expenses from.',
                ),
                trailing: const Icon(Icons.add),
                onTap: () => showAccountForm(context),
              ),
            ),
          if (nothingMatches) filterEmpty,
          for (final account in shownAccounts)
            if (showSection(account)) section(account),
          if (looseCollections.isNotEmpty &&
              showSection(null, collections: true))
            section(null, collections: true),
          if (orphans.isNotEmpty && showSection(null)) section(null),
          if (transfers.isNotEmpty)
            keyed(
              'transfers',
              _TransfersSection(
                expanded: expanded('transfers'),
                onHeaderTap: () => _toggleOpen('transfers'),
                transfers: transfers,
                accountName: accountName,
                onEdit: (t) =>
                    showTransferForm(context, monthId: _monthId, existing: t),
              ),
            ),
          incomeSection(),
        ],
      ),
    );
  }

  /// [pinned] stays at the top while [list] scrolls under it.
  Widget _withPinned(Widget pinned, Widget list) => Column(
    children: [
      pinned,
      Expanded(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: list,
          ),
        ),
      ),
    ],
  );
}

// ------------------------------------------------------------------ pieces

/// What every expense row needs for the status button and selecting.
class _RowControls {
  const _RowControls({
    required this.selected,
    required this.onSelect,
    required this.nextStatus,
  });

  final Set<String> selected;
  final ValueChanged<BudgetItem> onSelect;
  final ItemStatus Function(BudgetItem) nextStatus;

  bool get selecting => selected.isNotEmpty;

  /// The status button, or a checkbox while picking expenses.
  Widget leading(BudgetItem item, VoidCallback onToggle, {String? tooltip}) =>
      selecting
      ? Checkbox(
          key: ValueKey('select-${item.id}'),
          value: selected.contains(item.id),
          onChanged: (_) => onSelect(item),
        )
      : StatusButton(
          key: ValueKey('paid-${item.id}'),
          status: item.status,
          next: nextStatus(item),
          customTooltip: tooltip,
          onPressed: onToggle,
        );
}

/// A budget line inside a collection (Milk ₱1,000) and the purchases made
/// against it. Its status says whether it's still open; marking it done
/// releases what's left.
class _LineBlock extends StatelessWidget {
  const _LineBlock({
    required this.line,
    required this.purchases,
    required this.totals,
    required this.controls,
    required this.accountName,
    required this.onToggle,
    required this.onEdit,
    required this.onAdd,
    this.extra,
  });

  final BudgetItem line;

  /// The purchases to list (after filters).
  final List<BudgetItem> purchases;
  final ParentTotals? totals;
  final _RowControls controls;
  final Map<String, String> accountName;
  final ValueChanged<BudgetItem> onToggle;
  final ValueChanged<BudgetItem> onEdit;
  final VoidCallback onAdd;

  /// The line's account, when not the collection's.
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final used = totals?.usedCents ?? 0;
    final count = totals?.childCount ?? purchases.length;
    final left = line.amountCents - used;
    final done = line.status == ItemStatus.paid;
    final bought = '$count purchase${count == 1 ? '' : 's'}';
    return Column(
      key: ValueKey('line-${line.id}'),
      children: [
        ListTile(
          key: ValueKey('item-${line.id}'),
          contentPadding: const EdgeInsets.only(left: 28, right: 16),
          selected: controls.selected.contains(line.id),
          leading: controls.leading(
            line,
            () => onToggle(line),
            tooltip: done
                ? 'Done: ${formatPeso(used)} spent. Tap to reopen.'
                : left > 0
                ? '${formatPeso(left)} left to spend. Tap to mark done.'
                : 'Tap to mark done.',
          ),
          title: Row(
            children: [
              Flexible(
                child: Text(
                  line.name,
                  style: TextStyle(
                    fontWeight: FontWeight.w600,
                    color: done ? theme.colorScheme.outline : null,
                  ),
                ),
              ),
              const SizedBox(width: 6),
              Icon(
                Icons.shopping_basket_outlined,
                size: 16,
                color: theme.colorScheme.outline,
              ),
            ],
          ),
          subtitle: Text(
            [
              ?extra,
              done
                  ? 'Done · $bought'
                  : '${formatPeso(used)} of ${formatPeso(line.amountCents)}'
                        ' · $bought',
            ].join(' · '),
          ),
          trailing: Text(
            done
                ? formatPeso(used)
                : left < 0
                ? '${formatPeso(-left)} over'
                : '${formatPeso(left)} left',
            key: ValueKey('line-left-${line.id}'),
            style: theme.textTheme.bodyLarge?.copyWith(
              color: left < 0 && !done ? theme.colorScheme.error : null,
            ),
          ),
          onTap: controls.selecting
              ? () => controls.onSelect(line)
              : () => onEdit(line),
          onLongPress: () => controls.onSelect(line),
        ),
        for (final p in purchases)
          _ItemRow(
            item: p,
            controls: controls,
            paidFrom: accountName[p.paidFromAccountId],
            indent: 48,
            extra: p.accountId == null || p.accountId == line.accountId
                ? null
                : accountName[p.accountId],
            onToggle: () => onToggle(p),
            onTap: () => onEdit(p),
          ),
        Align(
          alignment: Alignment.centerLeft,
          child: Padding(
            padding: const EdgeInsets.only(left: 48),
            child: TextButton.icon(
              key: ValueKey('add-to-${line.id}'),
              onPressed: onAdd,
              icon: const Icon(Icons.add_shopping_cart, size: 18),
              label: Text('Add to ${line.name}'),
            ),
          ),
        ),
      ],
    );
  }
}

/// Shown at the bottom while expenses are selected: what's picked, and
/// what to do with all of them.
class _SelectionBar extends StatelessWidget {
  const _SelectionBar({
    required this.count,
    required this.totalCents,
    required this.canCharge,
    required this.onStatus,
    required this.onDelete,
    required this.onClose,
  });

  final int count;
  final int totalCents;

  /// Whether any selected expense is on a card.
  final bool canCharge;
  final ValueChanged<ItemStatus> onStatus;
  final VoidCallback onDelete;
  final VoidCallback onClose;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    Widget status(ItemStatus s) => IconButton(
      key: Key('selected-${s.name}'),
      tooltip: 'Mark ${statusLabels[s]!.toLowerCase()}',
      onPressed: () => onStatus(s),
      icon: Icon(statusIcons[s], color: statusColor(context, s)),
    );
    return BottomAppBar(
      key: const Key('selection-bar'),
      padding: const EdgeInsets.symmetric(horizontal: 4),
      child: Row(
        children: [
          IconButton(
            key: const Key('selection-close'),
            tooltip: 'Done selecting',
            onPressed: onClose,
            icon: const Icon(Icons.close),
          ),
          Expanded(
            child: Text.rich(
              key: const Key('selection-count'),
              TextSpan(
                children: [
                  TextSpan(
                    text: '$count selected\n',
                    style: theme.textTheme.titleSmall,
                  ),
                  TextSpan(
                    text: formatPeso(totalCents),
                    style: theme.textTheme.bodySmall,
                  ),
                ],
              ),
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          ),
          status(ItemStatus.paid),
          if (canCharge) status(ItemStatus.charged),
          status(ItemStatus.allotted),
          status(ItemStatus.planned),
          IconButton(
            key: const Key('selected-delete'),
            tooltip: 'Delete',
            onPressed: onDelete,
            icon: const Icon(Icons.delete_outline),
          ),
        ],
      ),
    );
  }
}

/// A big number in the pinned bar, with its label and an optional note.
class _Headline extends StatelessWidget {
  const _Headline({
    required this.label,
    required this.cents,
    required this.valueKey,
    required this.tooltip,
    this.note,
    this.noteIsWarning = false,
  });

  final String label;
  final int cents;
  final Key valueKey;
  final String tooltip;
  final String? note;
  final bool noteIsWarning;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Tooltip(
      message: tooltip,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            label,
            style: theme.textTheme.labelMedium,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
          FittedBox(
            fit: BoxFit.scaleDown,
            alignment: Alignment.centerLeft,
            child: Text(
              formatPeso(cents),
              key: valueKey,
              style: theme.textTheme.titleLarge?.copyWith(
                fontWeight: FontWeight.w600,
                color: cents < 0 ? theme.colorScheme.error : null,
                fontFeatures: const [FontFeature.tabularFigures()],
              ),
            ),
          ),
          if (note case final note?)
            Text(
              note,
              key: Key('${(valueKey as ValueKey<String>).value}-note'),
              style: theme.textTheme.bodySmall?.copyWith(
                color: noteIsWarning ? theme.colorScheme.error : null,
              ),
              maxLines: 2,
            ),
        ],
      ),
    );
  }
}

/// '₱1,000.00 − ₱200.00 …' lines for the tooltips: each figure and how
/// it's worked out, with this month's numbers.
String _terms(List<(String, int)> parts) => [
  for (final (i, (label, cents)) in parts.indexed)
    '${i == 0 ? '' : '− '}$label ${formatPeso(cents)}',
].join(' ');

/// Remaining, worked out: budget less what has money set aside or is spent.
String remainingFormula(Breakdown b) => [
  'Remaining ${formatPeso(b.remainingCents)}',
  '= ${_terms([('Budget', b.budgetCents), ('Allotted', b.allottedCents), if (b.chargedCents > 0) ('Charged', b.chargedCents), ('Paid', b.paidCents)])}',
  'Expenses still planned: no money set aside for them yet.',
].join('\n');

/// Unallotted (and what's spare after Remaining), worked out.
String unallottedFormula(Breakdown b) => [
  'Unallotted ${formatPeso(b.unallottedCents!)}',
  '= ${_terms([('Received', b.receivedCents!), ('Allotted', b.allottedCents), if (b.chargedCents > 0) ('Charged', b.chargedCents), ('Paid', b.paidCents)])}',
  'Money that came in and isn’t set aside or spent.',
  '',
  if (b.spareCents! < 0) ...[
    'Short ${formatPeso(-b.spareCents!)} for Remaining',
    '= ${_terms([('Remaining', b.remainingCents), ('Unallotted', b.unallottedCents!)])}',
  ] else ...[
    'Spare ${formatPeso(b.spareCents!)} after Remaining',
    '= ${_terms([('Unallotted', b.unallottedCents!), ('Remaining', b.remainingCents)])}',
  ],
].join('\n');

/// The budget split by status, worked out.
String budgetFormula(Breakdown b) => [
  'Budget ${formatPeso(b.budgetCents)}',
  '= Paid ${formatPeso(b.paidCents)}'
      '${b.chargedCents > 0 ? ' + Charged ${formatPeso(b.chargedCents)}' : ''}'
      ' + Allotted ${formatPeso(b.allottedCents)}'
      ' + Remaining ${formatPeso(b.remainingCents)}',
  'Allotted: money set aside, not paid yet. Charged: bought on a card, bill '
      'not paid yet. Remaining: still planned.',
].join('\n');

/// Budget, allotted and paid under "Remaining", over a thin bar that
/// splits the budget by status.
class _BreakdownRow extends StatelessWidget {
  const _BreakdownRow(this.breakdown, {this.showCharged = false});

  final Breakdown breakdown;

  /// Also shows what's charged to cards and not paid yet (for a card, or
  /// whenever something is charged).
  final bool showCharged;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final b = breakdown;
    final parts = [
      (ItemStatus.paid, b.paidCents),
      (ItemStatus.allotted, b.allottedCents),
      (ItemStatus.charged, b.chargedCents),
      (ItemStatus.planned, b.plannedCents),
    ].where((p) => p.$2 > 0).toList();

    Widget stat(String key, String label, int cents, [ItemStatus? status]) =>
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  if (status != null) ...[
                    Icon(
                      Icons.circle,
                      size: 8,
                      color: statusColor(context, status),
                    ),
                    const SizedBox(width: 4),
                  ],
                  Flexible(
                    child: Text(
                      label,
                      style: theme.textTheme.labelSmall,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              FittedBox(
                fit: BoxFit.scaleDown,
                alignment: Alignment.centerLeft,
                child: Text(
                  formatPeso(cents),
                  key: Key('breakdown-$key'),
                  style: theme.textTheme.bodyMedium?.copyWith(
                    fontWeight: FontWeight.w600,
                    fontFeatures: const [FontFeature.tabularFigures()],
                  ),
                  maxLines: 1,
                ),
              ),
            ],
          ),
        );

    return Padding(
      key: const Key('breakdown'),
      padding: const EdgeInsets.only(top: 6),
      child: Tooltip(
        message: budgetFormula(b),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (b.budgetCents > 0)
              ClipRRect(
                borderRadius: BorderRadius.circular(3),
                child: SizedBox(
                  height: 6,
                  child: Row(
                    children: [
                      for (final (i, (status, cents)) in parts.indexed) ...[
                        if (i > 0) const SizedBox(width: 2),
                        Expanded(
                          flex: cents,
                          child: ColoredBox(
                            color: status == ItemStatus.planned
                                ? theme.colorScheme.outlineVariant
                                : statusColor(context, status),
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            const SizedBox(height: 4),
            Row(
              children: [
                stat('budget', 'Budget', b.budgetCents),
                stat(
                  'allotted',
                  'Allotted',
                  b.allottedCents,
                  ItemStatus.allotted,
                ),
                if (showCharged || b.chargedCents > 0)
                  stat(
                    'charged',
                    'Charged',
                    b.chargedCents,
                    ItemStatus.charged,
                  ),
                stat('paid', 'Paid', b.paidCents, ItemStatus.paid),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// A card in the "Jump to" list.
class _JumpEntry {
  const _JumpEntry(this.id, this.icon, this.label, this.trailing);

  final String id;
  final IconData icon;
  final String label;
  final String trailing;
}

class _SummaryCard extends StatelessWidget {
  const _SummaryCard({required this.totals});

  final MonthTotals totals;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    Widget stat(
      String label,
      int cents, {
      required String tooltip,
      Color? color,
      bool big = false,
    }) => Tooltip(
      message: tooltip,
      child: SizedBox(
        width: 150,
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: Theme.of(context).textTheme.labelMedium),
            Text(
              formatPeso(cents),
              key: Key('stat-$label'),
              style:
                  (big
                          ? Theme.of(context).textTheme.titleLarge
                          : Theme.of(context).textTheme.titleMedium)
                      ?.copyWith(color: color, fontWeight: FontWeight.w600),
            ),
          ],
        ),
      ),
    );
    final t = totals;
    // Unpaid with money set aside (not charged to a card).
    final setAside = t.remainingCents - t.plannedCents - t.chargedCents;

    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Wrap(
          spacing: 16,
          runSpacing: 12,
          children: [
            stat(
              'Unbudgeted',
              t.unbudgetedCents,
              big: true,
              color: t.unbudgetedCents < 0 ? scheme.error : null,
              tooltip: [
                'Unbudgeted ${formatPeso(t.unbudgetedCents)}',
                '= ${_terms([('Expected income', t.incomeCents), ('Expenses', t.allottedCents)])}',
                'Expected income not budgeted for anything yet.',
              ].join('\n'),
            ),
            stat(
              'Expected income',
              t.incomeCents,
              tooltip: 'What this month’s incomes should bring in.',
            ),
            stat(
              'Received',
              t.receivedCents,
              tooltip: [
                'What has come in so far.',
                if (t.toReceiveCents > 0)
                  '${formatPeso(t.toReceiveCents)} still to come.',
              ].join(' '),
            ),
            stat(
              'Expenses',
              t.allottedCents,
              tooltip: [
                'Expenses ${formatPeso(t.allottedCents)}',
                '= Paid ${formatPeso(t.paidCents)}'
                    '${t.chargedCents > 0 ? ' + Charged ${formatPeso(t.chargedCents)}' : ''}'
                    ' + Allotted ${formatPeso(setAside)}'
                    ' + To allot ${formatPeso(t.plannedCents)}'
                    '${t.slackCents > 0 ? ' + Unspent collection budgets ${formatPeso(t.slackCents)}' : ''}',
                'Everything budgeted this month (a collection counts its '
                    'budget or what’s in it, whichever is more).',
              ].join('\n'),
            ),
            stat(
              'To allot',
              t.plannedCents,
              tooltip:
                  'Still planned: money not moved into its account yet. '
                  'This is what Remaining counts.',
            ),
            if (t.chargedCents > 0)
              stat(
                'Card bills',
                t.chargedCents,
                tooltip: 'Charged to cards, the bills not paid yet.',
              ),
            stat('Paid', t.paidCents, tooltip: 'Paid so far.'),
          ],
        ),
      ),
    );
  }
}

class _ItemRow extends StatelessWidget {
  const _ItemRow({
    required this.item,
    required this.controls,
    required this.onToggle,
    required this.onTap,
    this.extra,
    this.paidFrom,
    this.indent = 0,
  });

  /// Name of the account it was actually paid from, when not as planned.
  final String? paidFrom;

  final BudgetItem item;
  final _RowControls controls;

  /// Left padding, for sub-expenses.
  final double indent;
  final VoidCallback onToggle;
  final VoidCallback onTap;

  /// Extra subtitle detail, e.g. the account of a sub-expense.
  final String? extra;

  @override
  Widget build(BuildContext context) {
    final paid = item.status == ItemStatus.paid;
    final details = [
      ?extra,
      if (item.kind != ItemKind.expense) itemKindLabels[item.kind]!,
      if (item.status == ItemStatus.planned) 'Planned',
      if (item.status == ItemStatus.charged)
        item.chargedAt == null
            ? 'Charged'
            : 'Charged ${formatShortDate(item.chargedAt!)}',
      if (paid && paidFrom != null) 'Paid from $paidFrom',
      if (paid && item.paidAt != null)
        'Paid ${formatShortDate(item.paidAt!)}'
      else if (item.dueDay != null)
        'Due on the ${_ordinal(item.dueDay!)}',
      ?item.note,
    ];
    return ListTile(
      key: ValueKey('item-${item.id}'),
      contentPadding: EdgeInsets.only(left: 4 + indent, right: 16),
      selected: controls.selected.contains(item.id),
      leading: controls.leading(item, onToggle),
      title: Text(
        item.name,
        style: paid
            ? TextStyle(color: Theme.of(context).colorScheme.outline)
            : null,
      ),
      subtitle: details.isEmpty ? null : Text(details.join(' · ')),
      trailing: Text(
        formatPeso(item.amountCents),
        style: Theme.of(context).textTheme.bodyLarge
            ?.copyWith(fontFeatures: const [FontFeature.tabularFigures()]),
      ),
      onTap: controls.selecting ? () => controls.onSelect(item) : onTap,
      onLongPress: () => controls.onSelect(item),
    );
  }
}

class _SectionHeader extends StatelessWidget {
  const _SectionHeader({
    required this.title,
    required this.trailing,
    this.subtitle,
    this.leading,
    this.expanded,
    this.onTap,
  });

  final String title;
  final String? subtitle;
  final String trailing;
  final Widget? leading;

  /// Open or collapsed, for a card that can collapse; null = always open.
  final bool? expanded;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = Text(trailing, style: theme.textTheme.titleSmall);
    final expanded = this.expanded;
    return ListTile(
      leading: leading,
      onTap: expanded == null ? null : onTap,
      trailing: expanded == null
          ? text
          // Long amounts wrap instead of crowding out the title.
          : ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 170),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Flexible(
                    child: Text(
                      trailing,
                      textAlign: TextAlign.end,
                      style: theme.textTheme.titleSmall,
                    ),
                  ),
                  const SizedBox(width: 4),
                  Icon(
                    expanded ? Icons.expand_less : Icons.expand_more,
                    semanticLabel: expanded ? 'Collapse' : 'Expand',
                  ),
                ],
              ),
            ),
      title: Text(
        title,
        style: theme.textTheme.titleMedium?.copyWith(
          fontWeight: FontWeight.w600,
        ),
      ),
      subtitle: subtitle == null ? null : Text(subtitle!),
    );
  }
}

/// An account's expenses. Collections show their sub-expenses indented
/// underneath. With a null [account] it lists expenses that have none.
class _AccountSection extends StatelessWidget {
  const _AccountSection({
    this.expanded,
    this.onHeaderTap,
    required this.account,
    this.collectionsCard = false,
    required this.controls,
    required this.items,
    required this.leaves,
    required this.childrenOf,
    required this.totals,
    required this.byParent,
    this.billCents = 0,
    this.notCounted = const {},
    required this.accountName,
    required this.onToggle,
    required this.onEdit,
    required this.onAdd,
    required this.onAddSub,
    this.onAllot,
    this.onSettle,
  });

  /// See [_SectionHeader.expanded].
  final bool? expanded;
  final VoidCallback? onHeaderTap;

  final Account? account;

  /// The card for collections that have no account.
  final bool collectionsCard;
  final _RowControls controls;

  /// Top-level expenses in this account.
  final List<BudgetItem> items;

  /// What counts under [items] (see [ItemTree.leaves]).
  final List<Leaf> leaves;
  final Map<String, List<BudgetItem>> childrenOf;
  final MonthTotals totals;

  /// Each collection's and line's own figures (even when not counted).
  final Map<String, ParentTotals> byParent;

  /// Ids left out of the totals: supplementary card charges, when off.
  final Set<String> notCounted;

  /// For a card: everything charged and not paid, counted or not.
  final int billCents;
  final Map<String, String> accountName;
  final ValueChanged<BudgetItem> onToggle;
  final ValueChanged<BudgetItem> onEdit;
  final VoidCallback? onAdd;
  final ValueChanged<BudgetItem> onAddSub;

  /// Marks everything planned for this account as allotted.
  final VoidCallback? onAllot;

  /// For a credit card: pays the bill (charged → paid).
  final VoidCallback? onSettle;

  @override
  Widget build(BuildContext context) {
    final account = this.account;
    final unpaidLeaves = leaves.where((l) => l.status != ItemStatus.paid);
    final unallottedLeaves = leaves.where((l) => l.isUnallotted);
    final unpaid = collectionsCard
        ? unpaidLeaves.fold(0, (s, l) => s + l.cents)
        : totals.byAccount[account?.id]?.remainingCents ?? 0;
    // With no money set aside yet.
    final remaining = collectionsCard
        ? unallottedLeaves.fold(0, (s, l) => s + l.cents)
        : totals.byAccount[account?.id]?.unallottedCents ?? 0;
    // Remaining here that's charged to this account; the rest of
    // `remaining` comes from sub-expenses in other accounts' collections.
    final own = unallottedLeaves
        .where((l) => l.accountId == null || l.accountId == account?.id)
        .fold(0, (s, l) => s + l.cents);
    final fromOthers = remaining - own;
    return Card(
      key: collectionsCard
          ? const ValueKey('collections-section')
          : ValueKey('account-section-${account?.id ?? 'none'}'),
      child: Column(
        children: [
          _SectionHeader(
            leading: Icon(
              collectionsCard
                  ? Icons.folder_outlined
                  : account == null
                  ? Icons.help_outline
                  : accountTypeIcons[account.type],
            ),
            title: collectionsCard
                ? 'Collections'
                : account?.name ?? 'No account',
            subtitle: collectionsCard
                ? 'Each sub-expense counts toward its own account'
                : account == null
                ? 'Tap an expense to choose its account'
                : [
                    if (fromOthers > 0)
                      'Incl. ${formatPeso(fromOthers)} from other collections',
                    if (totals.balanceByAccount[account.id] case final b?)
                      b > 0
                          ? '${formatPeso(b)} unused'
                          : '${formatPeso(-b)} over',
                  ].join(' · ').emptyAsNull,
            trailing: unpaid == 0
                ? 'All paid'
                : remaining == 0
                ? 'All set aside'
                : '${formatPeso(remaining)} remaining',
            expanded: expanded,
            onTap: onHeaderTap,
          ),
          if (expanded != false) ..._body(context, account),
        ],
      ),
    );
  }

  List<Widget> _body(BuildContext context, Account? account) => [
    if ((totals.byAccount[account?.id]?.plannedCents ?? 0) case final toAllot
        when toAllot > 0 && onAllot != null && !collectionsCard)
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${formatPeso(toAllot)} still to move into '
                '${account!.name}',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            FilledButton.tonalIcon(
              key: ValueKey('allot-${account.id}'),
              onPressed: onAllot,
              icon: const Icon(Icons.move_down, size: 18),
              label: const Text('Allot'),
            ),
          ],
        ),
      ),
    if (billCents case final bill when bill > 0 && onSettle != null)
      Padding(
        padding: const EdgeInsets.only(left: 16, right: 8),
        child: Row(
          children: [
            Expanded(
              child: Text(
                '${formatPeso(bill)} charged, bill not paid yet',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            FilledButton.tonalIcon(
              key: ValueKey('settle-${account!.id}'),
              onPressed: onSettle,
              icon: const Icon(Icons.credit_score, size: 18),
              label: const Text('Pay bill'),
            ),
          ],
        ),
      ),
    for (final item in items)
      if (childrenOf[item.id] case final children?)
        _CollectionBlock(
          collection: item,
          controls: controls,
          children: children,
          childrenOf: childrenOf,
          byParent: byParent,
          notCounted: notCounted.contains(item.id),
          accountName: accountName,
          onToggle: onToggle,
          onEdit: onEdit,
          onAddSub: onAddSub,
        )
      else
        _ItemRow(
          item: item,
          controls: controls,
          paidFrom: accountName[item.paidFromAccountId],
          onToggle: () => onToggle(item),
          onTap: () => onEdit(item),
        ),
    if (onAdd != null)
      Align(
        alignment: Alignment.centerLeft,
        child: TextButton.icon(
          key: ValueKey('add-to-${account!.id}'),
          onPressed: onAdd,
          icon: const Icon(Icons.add),
          label: Text('Add to ${account.name}'),
        ),
      ),
  ];
}

/// A collection row (budget, used, paid count) and its sub-expenses.
class _CollectionBlock extends StatelessWidget {
  const _CollectionBlock({
    required this.collection,
    required this.controls,
    required this.children,
    required this.childrenOf,
    required this.byParent,
    this.notCounted = false,
    required this.accountName,
    required this.onToggle,
    required this.onEdit,
    required this.onAddSub,
  });

  final BudgetItem collection;

  /// Left out of the totals (supplementary card charges, switched off).
  final bool notCounted;
  final _RowControls controls;
  final List<BudgetItem> children;

  /// What to list under each line (a sub-expense with purchases).
  final Map<String, List<BudgetItem>> childrenOf;
  final Map<String, ParentTotals> byParent;
  final Map<String, String> accountName;
  final ValueChanged<BudgetItem> onToggle;
  final ValueChanged<BudgetItem> onEdit;

  /// Adds to the collection, or to one of its lines.
  final ValueChanged<BudgetItem> onAddSub;

  ParentTotals? get totals => byParent[collection.id];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final used = totals?.usedCents ?? 0;
    final budget = collection.amountCents;
    final left = totals?.leftCents ?? budget;
    final paidCount = totals?.paidCount ?? 0;
    final paid = collection.status == ItemStatus.paid;
    final block = Padding(
      key: ValueKey('collection-${collection.id}'),
      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
      child: Material(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.5),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            ListTile(
              key: ValueKey('item-${collection.id}'),
              contentPadding: const EdgeInsets.only(left: 0, right: 12),
              selected: controls.selected.contains(collection.id),
              leading: controls.leading(
                collection,
                () => onToggle(collection),
                tooltip: !paid && left > 0 && budget > 0
                    ? '${formatPeso(left)} of the budget isn’t used yet and '
                          'counts as ${collection.status == ItemStatus.allotted ? 'allotted' : 'remaining'}. '
                          'Tap to pay everything in it and mark it done.'
                    : null,
              ),
              title: Row(
                children: [
                  Flexible(
                    child: Text(
                      collection.name,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: paid ? theme.colorScheme.outline : null,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                  Icon(
                    Icons.folder_outlined,
                    size: 16,
                    color: theme.colorScheme.outline,
                  ),
                  if (notCounted) ...[
                    const SizedBox(width: 6),
                    Tooltip(
                      message:
                          'Supplementary card charges are switched off, so '
                          'these aren’t in the totals.',
                      child: Text(
                        'Not counted',
                        key: ValueKey('not-counted-${collection.id}'),
                        style: theme.textTheme.labelSmall?.copyWith(
                          color: theme.colorScheme.outline,
                          fontStyle: FontStyle.italic,
                        ),
                      ),
                    ),
                  ],
                ],
              ),
              subtitle: Text(
                [
                  budget == 0
                      ? '${formatPeso(used)} spent'
                      : '${formatPeso(used)} of ${formatPeso(budget)}',
                  if (children.isNotEmpty) '$paidCount/${children.length} paid',
                ].join(' · '),
              ),
              trailing: Text(
                budget == 0
                    ? formatPeso(used)
                    : left < 0
                    ? '${formatPeso(-left)} over'
                    : '${formatPeso(left)} left',
                style: theme.textTheme.bodyLarge?.copyWith(
                  color: left < 0 ? theme.colorScheme.error : null,
                ),
              ),
              onTap: controls.selecting
                  ? () => controls.onSelect(collection)
                  : () => onEdit(collection),
              onLongPress: () => controls.onSelect(collection),
            ),
            for (final item in children)
              if (childrenOf[item.id] case final purchases?)
                _LineBlock(
                  line: item,
                  purchases: purchases,
                  totals: byParent[item.id],
                  controls: controls,
                  accountName: accountName,
                  extra:
                      item.accountId == null ||
                          item.accountId == collection.accountId
                      ? null
                      : accountName[item.accountId],
                  onToggle: onToggle,
                  onEdit: onEdit,
                  onAdd: () => onAddSub(item),
                )
              else
                _ItemRow(
                  item: item,
                  controls: controls,
                  paidFrom: accountName[item.paidFromAccountId],
                  indent: 24,
                  extra:
                      item.accountId == null ||
                          item.accountId == collection.accountId
                      ? null
                      : accountName[item.accountId],
                  onToggle: () => onToggle(item),
                  onTap: () => onEdit(item),
                ),
            Align(
              alignment: Alignment.centerLeft,
              child: Padding(
                padding: const EdgeInsets.only(left: 24),
                child: TextButton.icon(
                  key: ValueKey('add-to-${collection.id}'),
                  onPressed: () => onAddSub(collection),
                  icon: const Icon(Icons.add),
                  label: Text('Add to ${collection.name}'),
                ),
              ),
            ),
          ],
        ),
      ),
    );
    return notCounted ? Opacity(opacity: 0.55, child: block) : block;
  }
}

/// Planned / Allotted / Paid chips that narrow the list.
/// Pinned under the app bar: what still needs money, and a filter that shows
/// only the expenses with one status (or Unpaid: planned and charged).
class _LeftToPayBar extends StatelessWidget {
  const _LeftToPayBar({
    this.header,
    this.showFilter = true,
    this.searching = false,
    this.searchController,
    this.onSearchChanged,
    this.onSearching,
    this.onJump,
    required this.breakdown,
    this.isCard = false,
    required this.scope,
    required this.leaves,
    required this.showCharged,
    required this.shown,
    required this.onOnly,
  });

  /// Shown above everything (the account chips on a phone).
  final Widget? header;

  /// Status chips, search and "Jump to"; off for the income view.
  final bool showFilter;

  final bool searching;
  final TextEditingController? searchController;
  final ValueChanged<String>? onSearchChanged;
  final ValueChanged<bool>? onSearching;

  /// Opens the list of cards to jump to; null hides the button.
  final VoidCallback? onJump;

  /// Budget, allotted, paid and remaining for what's shown.
  final Breakdown breakdown;

  /// No money set aside yet (see [Breakdown.remainingCents]).
  int get leftCents => breakdown.remainingCents;

  /// The account shown is a credit card.
  final bool isCard;

  /// The account shown, or null for the whole month.
  final String? scope;

  /// What counts in what's shown: expenses with nothing under them, and
  /// what open lines have left.
  final List<Leaf> leaves;

  /// Charged only applies to credit cards.
  final bool showCharged;
  final Set<ItemStatus> shown;
  final ValueChanged<Set<ItemStatus>> onOnly;

  static final options = <(String, String, Set<ItemStatus>)>[
    ('all', 'All', ItemStatus.values.toSet()),
    // No money set aside yet: still planned.
    ('unpaid', 'Remaining', {ItemStatus.planned}),
    ('allotted', 'Allotted', {ItemStatus.allotted}),
    ('charged', 'Charged', {ItemStatus.charged}),
    ('paid', 'Paid', {ItemStatus.paid}),
  ];

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    bool isShown(Set<ItemStatus> set) =>
        set.length == shown.length && set.containsAll(shown);
    final matching = [
      for (final l in leaves)
        if (shown.contains(l.status)) l,
    ];
    final filtering = searching || !isShown(ItemStatus.values.toSet());
    final chips = [
      for (final (key, label, set) in options)
        if (key != 'charged' || showCharged)
          Padding(
            padding: const EdgeInsets.only(right: 8),
            child: ChoiceChip(
              key: Key('filter-$key'),
              label: Text(
                '$label ${leaves.where((l) => set.contains(l.status)).length}',
              ),
              selected: isShown(set),
              onSelected: (_) => onOnly(set),
            ),
          ),
    ];

    return Material(
      key: const Key('left-to-pay-bar'),
      color: theme.colorScheme.surfaceContainer,
      elevation: 1,
      child: Center(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 760),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 8, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                ?header,
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Expanded(
                      child: _Headline(
                        label: scope == null
                            ? 'Remaining'
                            : 'Remaining · $scope',
                        cents: leftCents,
                        valueKey: const Key('stat-Remaining'),
                        tooltip: remainingFormula(breakdown),
                      ),
                    ),
                    if (breakdown.unallottedCents case final free?)
                      Expanded(
                        child: _Headline(
                          label: 'Unallotted',
                          cents: free,
                          valueKey: const Key('stat-Unallotted'),
                          tooltip: unallottedFormula(breakdown),
                          note: switch (breakdown.spareCents!) {
                            0 => 'Covers what remains',
                            > 0 && final spare =>
                              '${formatPeso(spare)} spare after remaining',
                            final short =>
                              '${formatPeso(-short)} short for remaining',
                          },
                          noteIsWarning: breakdown.spareCents! < 0,
                        ),
                      ),
                    if (showFilter && onSearching != null)
                      IconButton(
                        key: const Key('budget-search-toggle'),
                        tooltip: searching ? 'Close search' : 'Search',
                        isSelected: searching,
                        onPressed: () => onSearching!(!searching),
                        icon: const Icon(Icons.search),
                      ),
                    if (showFilter && onJump != null)
                      IconButton(
                        key: const Key('budget-jump'),
                        tooltip: 'Jump to',
                        onPressed: onJump,
                        icon: const Icon(Icons.format_list_bulleted),
                      ),
                  ],
                ),
                _BreakdownRow(breakdown, showCharged: isCard),
                if (filtering && showFilter)
                  Padding(
                    padding: const EdgeInsets.only(top: 4),
                    child: Text(
                      '${matching.length} shown · '
                      '${formatPeso(matching.fold(0, (s, l) => s + l.cents))}',
                      key: const Key('filter-summary'),
                      style: theme.textTheme.bodySmall,
                    ),
                  ),
                if (showFilter && searching)
                  Padding(
                    padding: const EdgeInsets.only(top: 6),
                    child: TextField(
                      key: const Key('budget-search'),
                      controller: searchController,
                      autofocus: true,
                      onChanged: onSearchChanged,
                      textInputAction: TextInputAction.search,
                      decoration: InputDecoration(
                        isDense: true,
                        hintText: 'Search expenses',
                        prefixIcon: const Icon(Icons.search),
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          key: const Key('budget-search-close'),
                          tooltip: 'Close search',
                          onPressed: () => onSearching!(false),
                          icon: const Icon(Icons.close),
                        ),
                      ),
                    ),
                  ),
                if (showFilter) const SizedBox(height: 6),
                if (!showFilter)
                  const SizedBox.shrink()
                else if (isNarrow(context))
                  SingleChildScrollView(
                    key: const Key('status-filter'),
                    scrollDirection: Axis.horizontal,
                    child: Row(children: chips),
                  )
                else
                  Wrap(
                    key: const Key('status-filter'),
                    runSpacing: 4,
                    children: chips,
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// Suggested moves that even out accounts after expenses were paid from
/// another account than planned.
class _RebalanceCard extends StatelessWidget {
  const _RebalanceCard({
    required this.moves,
    required this.accountName,
    required this.onMoved,
    required this.onDismiss,
  });

  final List<SuggestedTransfer> moves;
  final Map<String, String> accountName;
  final ValueChanged<SuggestedTransfer> onMoved;
  final VoidCallback onDismiss;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: const Key('rebalance-card'),
      color: theme.colorScheme.tertiaryContainer,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 12, 8, 4),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                const Icon(Icons.swap_horiz),
                const SizedBox(width: 8),
                Text('Rebalance', style: theme.textTheme.titleMedium),
                const Spacer(),
                TextButton(
                  key: const Key('rebalance-dismiss'),
                  onPressed: onDismiss,
                  child: const Text('Not now'),
                ),
              ],
            ),
            const Text(
              'Some expenses were paid from a different account than planned.',
            ),
            for (final m in moves)
              Padding(
                padding: const EdgeInsets.only(top: 8),
                child: Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 8,
                  children: [
                    Text(
                      'Move ${formatPeso(m.amountCents)} from '
                      '${accountName[m.fromAccountId] ?? '?'} → '
                      '${accountName[m.toAccountId] ?? '?'}',
                      style: theme.textTheme.bodyLarge,
                    ),
                    FilledButton.tonal(
                      key: ValueKey('move-${m.fromAccountId}-${m.toAccountId}'),
                      onPressed: () => onMoved(m),
                      child: const Text('Mark as moved'),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
          ],
        ),
      ),
    );
  }
}

/// Money moved between accounts this month.
/// Phone: pick one account to show, or all.
class _AccountChips extends StatelessWidget {
  const _AccountChips({
    required this.accounts,
    required this.hasCollections,
    required this.selected,
    required this.onSelect,
  });

  final List<Account> accounts;
  final bool hasCollections;
  final String? selected;
  final ValueChanged<String?> onSelect;

  @override
  Widget build(BuildContext context) {
    Widget chip(String? id, String label, {IconData? icon}) => Padding(
      padding: const EdgeInsets.only(right: 8),
      child: ChoiceChip(
        key: ValueKey('account-chip-${id ?? 'all'}'),
        avatar: icon == null ? null : Icon(icon, size: 18),
        label: Text(label),
        selected: selected == id,
        onSelected: (_) => onSelect(id),
      ),
    );
    return SingleChildScrollView(
      key: const Key('account-chips'),
      scrollDirection: Axis.horizontal,
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        children: [
          chip(null, 'All'),
          for (final a in accounts)
            chip(a.id, a.name, icon: accountTypeIcons[a.type]),
          if (hasCollections)
            chip(collectionsFilter, 'Collections', icon: Icons.folder_outlined),
          chip(incomeFilter, 'Income', icon: Icons.savings_outlined),
        ],
      ),
    );
  }
}

class _TransfersSection extends StatelessWidget {
  const _TransfersSection({
    this.expanded,
    this.onHeaderTap,
    required this.transfers,
    required this.accountName,
    required this.onEdit,
  });

  final bool? expanded;
  final VoidCallback? onHeaderTap;
  final List<Transfer> transfers;
  final Map<String, String> accountName;
  final ValueChanged<Transfer> onEdit;

  @override
  Widget build(BuildContext context) => Card(
    key: const Key('transfers-section'),
    child: Column(
      children: [
        _SectionHeader(
          leading: const Icon(Icons.swap_horiz),
          title: 'Transfers',
          trailing: formatPeso(transfers.fold(0, (s, t) => s + t.amountCents)),
          expanded: expanded,
          onTap: onHeaderTap,
        ),
        if (expanded != false)
          for (final t in transfers)
            ListTile(
              key: ValueKey('transfer-${t.id}'),
              title: Text(
                '${accountName[t.fromAccountId] ?? '?'} → '
                '${accountName[t.toAccountId] ?? '?'}',
              ),
              subtitle: Text(
                [formatShortDate(t.transferredAt), ?t.note].join(' · '),
              ),
              trailing: Text(
                formatPeso(t.amountCents),
                style: Theme.of(context).textTheme.bodyLarge,
              ),
              onTap: () => onEdit(t),
            ),
      ],
    ),
  );
}

extension on String {
  String? get emptyAsNull => isEmpty ? null : this;
}

class _IncomeSection extends StatelessWidget {
  const _IncomeSection({
    this.expanded,
    this.onHeaderTap,
    required this.incomes,
    required this.totals,
    required this.lastTopUp,
    required this.onTopUp,
    required this.onEdit,
    required this.onAdd,
  });

  final bool? expanded;
  final VoidCallback? onHeaderTap;
  final List<Income> incomes;
  final MonthTotals totals;

  /// Latest top-up date per income id.
  final Map<String, DateTime> lastTopUp;
  final ValueChanged<Income> onTopUp;
  final ValueChanged<Income> onEdit;
  final VoidCallback onAdd;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Card(
      key: const Key('income-section'),
      child: Column(
        children: [
          _SectionHeader(
            leading: const Icon(Icons.savings_outlined),
            title: 'Income',
            subtitle: totals.toReceiveCents > 0
                ? '${formatPeso(totals.toReceiveCents)} still to come'
                : null,
            trailing:
                '${formatPeso(totals.receivedCents)} of '
                '${formatPeso(totals.incomeCents)}',
            expanded: expanded,
            onTap: onHeaderTap,
          ),
          if (expanded != false) ...[
            for (final income in incomes) _incomeRow(context, theme, income),
            Align(
              alignment: Alignment.centerLeft,
              child: TextButton.icon(
                key: const Key('add-income'),
                onPressed: onAdd,
                icon: const Icon(Icons.add),
                label: const Text('Add income'),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _incomeRow(BuildContext context, ThemeData theme, Income income) {
    final received = totals.receivedByIncome[income.id] ?? 0;
    final last = lastTopUp[income.id];
    final status = switch (received) {
      0 => 'Nothing received yet',
      _ when received >= income.amountCents =>
        'Received in full · ${formatShortDate(last!)}',
      _ =>
        '${formatPeso(income.amountCents - received)} to come · '
            'last ${formatShortDate(last!)}',
    };
    return ListTile(
      key: ValueKey('income-${income.id}'),
      title: Text(income.name),
      subtitle: Text(status),
      trailing: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Column(
            mainAxisAlignment: MainAxisAlignment.center,
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              Text(
                formatPeso(received),
                key: ValueKey('received-${income.id}'),
                style: theme.textTheme.bodyLarge,
              ),
              Text(
                'of ${formatPeso(income.amountCents)}',
                style: theme.textTheme.bodySmall,
              ),
            ],
          ),
          IconButton(
            key: ValueKey('top-up-${income.id}'),
            tooltip: 'Top up',
            onPressed: () => onTopUp(income),
            icon: const Icon(Icons.add_card),
          ),
        ],
      ),
      onTap: () => onEdit(income),
    );
  }
}

String _ordinal(int n) {
  if (n >= 11 && n <= 13) return '${n}th';
  return switch (n % 10) {
    1 => '${n}st',
    2 => '${n}nd',
    3 => '${n}rd',
    _ => '${n}th',
  };
}
