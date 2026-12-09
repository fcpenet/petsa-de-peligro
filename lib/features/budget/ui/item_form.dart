import 'package:drift/drift.dart' show Value;
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/database.dart';
import '../../../core/money.dart';
import '../../../core/ui/adaptive.dart';
import '../../tags/domain/tags.dart';
import '../../tags/ui/tags_page.dart' show showTagNameDialog;
import '../data/budget_repository.dart';
import '../domain/item_tree.dart';

const itemKindLabels = {
  ItemKind.expense: 'Expense',
  ItemKind.savings: 'Savings',
  ItemKind.debt: 'Debt / loan',
};

/// Opens the expense form. With [existing] it edits; otherwise it adds,
/// optionally pre-filled with an account, as a sub-expense of the
/// collection [parentId], or as a purchase when [parentId] is a
/// sub-expense (a budget line).
Future<void> showItemForm(
  BuildContext context, {
  required String monthId,
  BudgetItem? existing,
  String? accountId,
  String? parentId,
}) {
  return showFormSheet(
    context,
    builder: (_) => ItemForm(
      monthId: monthId,
      existing: existing,
      initialAccountId: accountId,
      initialParentId: parentId,
    ),
  );
}

class ItemForm extends ConsumerStatefulWidget {
  const ItemForm({
    super.key,
    required this.monthId,
    this.existing,
    this.initialAccountId,
    this.initialParentId,
  });

  final String monthId;
  final BudgetItem? existing;
  final String? initialAccountId;
  final String? initialParentId;

  @override
  ConsumerState<ItemForm> createState() => _ItemFormState();
}

class _ItemFormState extends ConsumerState<ItemForm> {
  final _formKey = GlobalKey<FormState>();
  late final BudgetItem? _existing = widget.existing;
  late final _name = TextEditingController(text: _existing?.name);
  late final _amount = TextEditingController(
    text:
        _existing == null ||
            (_existing.isCollection && _existing.amountCents == 0)
        ? ''
        : centsToInput(_existing.amountCents),
  );
  late final _dueDay = TextEditingController(
    text: _existing?.dueDay?.toString() ?? '',
  );
  late final _note = TextEditingController(text: _existing?.note);

  late bool _isSub =
      _existing?.parentId != null ||
      (_existing == null && widget.initialParentId != null);
  late String? _parentId = _existing?.parentId ?? widget.initialParentId;
  late bool _isCollection = _existing?.isCollection ?? false;
  late String? _accountId = _existing?.accountId ?? widget.initialAccountId;
  late ItemKind _kind = _existing?.kind ?? ItemKind.expense;
  late ItemStatus _status = _existing?.status ?? _defaultStatus(_parentId);
  bool get _paid => _effectiveStatus == ItemStatus.paid;
  late DateTime _paidAt = _existing?.paidAt ?? DateTime.now();
  late String? _paidFrom = _existing?.paidFromAccountId;
  late DateTime _chargedAt = _existing?.chargedAt ?? DateTime.now();
  late String? _tagId = _existing?.tagId;

  bool _saving = false;
  String? _error;

  BudgetRepository get _repo => ref.read(budgetRepositoryProvider);

  ItemTree get _tree =>
      ItemTree(ref.read(itemsProvider(widget.monthId)).value ?? const []);

  /// A purchase is usually recorded once it's bought: paid, or charged on
  /// a card. A sub-expense of an allotted collection starts allotted (the
  /// money is already set aside). Anything else starts planned.
  ItemStatus _defaultStatus(String? parentId) {
    final parent = parentId == null ? null : _tree.byId[parentId];
    if (parent == null) return ItemStatus.planned;
    if (parent.parentId == null) {
      return parent.status == ItemStatus.allotted
          ? ItemStatus.allotted
          : ItemStatus.planned;
    }
    return _onCardAccount(_accountId ?? _tree.accountOf(parent))
        ? ItemStatus.charged
        : ItemStatus.paid;
  }

  bool _onCardAccount(String? id) {
    final accounts = ref.read(accountsProvider).value ?? const <Account>[];
    return accounts.any((a) => a.id == id && a.type == AccountType.creditCard);
  }

  /// Adds a purchase to the expense being edited, on top of this form.
  void _addPurchase() =>
      showItemForm(context, monthId: widget.monthId, parentId: _existing!.id);

  @override
  void dispose() {
    _name.dispose();
    _amount.dispose();
    _dueDay.dispose();
    _note.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _saving = true;
      _error = null;
    });
    final cents = _amount.text.trim().isEmpty
        ? 0
        : parsePesoToCents(_amount.text)!;
    final dueDay = int.tryParse(_dueDay.text.trim());
    final note = _note.text.trim().isEmpty ? null : _note.text.trim();
    final parentId = _isSub ? _parentId : null;
    final collection = _isCollection && !_isSub;
    final status = _effectiveStatus;
    final existing = _existing;
    try {
      if (existing == null) {
        final id = await _repo.addItem(
          monthId: widget.monthId,
          name: _name.text,
          amountCents: cents,
          accountId: _accountId,
          parentId: parentId,
          kind: _kind,
          dueDay: dueDay,
          note: note,
          isCollection: collection,
          tagId: _tagId,
        );
        if (collection && status != ItemStatus.planned) {
          await _repo.setStatus(id, status, paidAt: _paidAt);
        } else if (status != ItemStatus.planned) {
          await _repo.setStatus(
            id,
            status,
            paidAt: _paidAt,
            paidFromAccountId: _paidFrom,
            chargedAt: _chargedAt,
          );
        }
      } else {
        // Out of its collection first: a sub-expense can't be a collection.
        // Into one only after, once Collection is off.
        final movesOut = parentId == null && existing.parentId != null;
        if (movesOut) await _repo.setParent(existing.id, null);
        await _repo.updateItem(
          existing.id,
          name: _name.text,
          amountCents: cents,
          accountId: Value(_accountId),
          kind: _kind,
          dueDay: Value(dueDay),
          note: Value(note),
          isCollection: collection == existing.isCollection ? null : collection,
          tagId: _tagId == existing.tagId
              ? const Value.absent()
              : Value(_tagId),
        );
        if (!movesOut && parentId != existing.parentId) {
          await _repo.setParent(existing.id, parentId);
        }
        if (collection) {
          if (status != existing.status) {
            await _repo.setStatus(existing.id, status, paidAt: _paidAt);
          }
        } else if (status != existing.status ||
            (status == ItemStatus.paid &&
                (!_sameDay(_paidAt, existing.paidAt) ||
                    _paidFrom != existing.paidFromAccountId)) ||
            (status == ItemStatus.charged &&
                !_sameDay(_chargedAt, existing.chargedAt))) {
          await _repo.setStatus(
            existing.id,
            status,
            paidAt: _paidAt,
            paidFromAccountId: _paidFrom,
            chargedAt: _chargedAt,
          );
        }
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() {
        _saving = false;
        _error = e is BudgetException ? e.message : 'Could not save: $e';
      });
    }
  }

  Future<void> _delete() async {
    final existing = _existing!;
    final items = ref.read(itemsProvider(widget.monthId)).value ?? const [];
    final children = items.where((i) => i.parentId == existing.id).length;
    final what = existing.parentId == null ? 'sub-expense' : 'purchase';
    final ok = await confirmDelete(
      context,
      '“${existing.name}”',
      detail: children == 0
          ? null
          : 'Its $children $what${children == 1 ? '' : 's'} will be '
                'deleted too.',
    );
    if (!ok) return;
    setState(() => _saving = true);
    try {
      await _repo.deleteItem(existing.id);
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() {
        _saving = false;
        _error = 'Could not delete: $e';
      });
    }
  }

  /// Whether this expense is paid from a credit card (its own account, or
  /// its collection's), which allows the Charged status.
  bool _onCard() {
    if (_isLine) return false; // a line with purchases isn't charged itself
    if (_isCollection && !_isSub) return false; // its sub-expenses are
    final tree = _tree;
    final parent = _isSub && _parentId != null ? tree.byId[_parentId] : null;
    return _onCardAccount(
      _accountId ?? (parent == null ? null : tree.accountOf(parent)),
    );
  }

  /// Editing a sub-expense that has purchases under it.
  bool get _isLine =>
      _existing != null &&
      _existing.parentId != null &&
      _tree.hasChildren(_existing.id);

  /// [_status], except Charged falls back to Allotted off a card. A
  /// collection keeps Charged when it got it from its sub-expenses.
  ItemStatus get _effectiveStatus =>
      _status == ItemStatus.charged &&
          !_onCard() &&
          !(_isCollection && !_isSub && _existing?.status == ItemStatus.charged)
      ? ItemStatus.allotted
      : _status;

  Future<void> _pickChargeDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _chargedAt,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: 'Date charged',
    );
    if (date != null) setState(() => _chargedAt = date);
  }

  Future<void> _pickDate() async {
    final date = await showDatePicker(
      context: context,
      initialDate: _paidAt,
      firstDate: DateTime(2000),
      lastDate: DateTime(2100),
      helpText: 'Date paid',
    );
    if (date != null) setState(() => _paidAt = date);
  }

  @override
  Widget build(BuildContext context) {
    final accounts = ref.watch(accountsProvider).value ?? const [];
    final items = ref.watch(itemsProvider(widget.monthId)).value ?? const [];
    final accountName = {for (final a in accounts) a.id: a.name};
    final tree = ItemTree(items);
    final tags = TagTree(ref.watch(tagsProvider).value ?? const []);
    // Where it can go: a collection, or a line in one (as a purchase). A
    // line with purchases can only go in a collection.
    final collections = [
      for (final c in items)
        if (c.isCollection && c.parentId == null && c.id != _existing?.id) ...[
          c,
          if (!_isLine)
            for (final l in tree.childrenOf(c.id))
              if (l.id != _existing?.id && tree.canHoldPurchases(l)) l,
        ],
    ];
    String parentLabel(BudgetItem p) {
      final collection = tree.parentOf(p);
      return collection == null
          ? [p.name, ?accountName[p.accountId]].join(' · ')
          : '${collection.name} › ${p.name}';
    }

    final childCount = _existing == null
        ? 0
        : items.where((i) => i.parentId == _existing.id).length;
    final accountChoices = [
      for (final a in accounts)
        if (!a.archived || a.id == _accountId || a.id == _paidFrom) a,
    ];
    final parent = collections.where((c) => c.id == _parentId).firstOrNull;
    final parentAccount = parent == null ? null : tree.accountOf(parent);
    final isPurchase = _isSub && parent?.parentId != null;
    final collection = _isCollection && !_isSub;
    final canHoldPurchases =
        _existing != null && tree.canHoldPurchases(_existing);

    return Form(
      key: _formKey,
      child: FormLayout(
        title: _existing == null
            ? (collection
                  ? 'Add collection'
                  : isPurchase
                  ? 'Add purchase'
                  : 'Add expense')
            : (collection
                  ? 'Edit collection'
                  : isPurchase
                  ? 'Edit purchase'
                  : 'Edit expense'),
        saving: _saving,
        error: _error,
        onSave: _save,
        onDelete: _existing == null ? null : _delete,
        children: [
          SegmentedButton<bool>(
            segments: [
              const ButtonSegment(
                value: false,
                label: Text('Expense', key: Key('type-item')),
                icon: Icon(Icons.receipt_long),
              ),
              ButtonSegment(
                value: true,
                enabled:
                    collections.isNotEmpty &&
                    (childCount == 0 || _existing?.parentId != null),
                label: const Text('Sub-expense', key: Key('type-sub')),
                icon: const Icon(Icons.subdirectory_arrow_right),
              ),
            ],
            selected: {_isSub},
            onSelectionChanged: (s) => setState(() {
              _isSub = s.first;
              final tops = collections.where((c) => c.parentId == null);
              if (_isSub && _parentId == null && tops.length == 1) {
                _parentId = tops.single.id;
              }
            }),
          ),
          if (collections.isEmpty)
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text(
                'Turn on Collection for an expense (like Misc) to add '
                'sub-expenses to it.',
                style: TextStyle(fontSize: 12),
              ),
            ),
          const SizedBox(height: 12),
          if (_isSub) ...[
            DropdownButtonFormField<String>(
              key: const Key('field-parent'),
              initialValue: parent?.id,
              decoration: const InputDecoration(
                labelText: 'For',
                helperText: 'A collection, or a planned line in one',
              ),
              isExpanded: true,
              items: [
                for (final c in collections)
                  DropdownMenuItem(
                    key: ValueKey('parent-${c.id}'),
                    value: c.id,
                    child: Text(
                      parentLabel(c),
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
              ],
              onChanged: (v) => setState(() {
                _parentId = v;
                // Picking a line usually means recording a purchase.
                if (_existing == null && _status == ItemStatus.planned) {
                  _status = _defaultStatus(v);
                }
              }),
              validator: (v) => v == null ? 'Choose a collection' : null,
            ),
            const SizedBox(height: 12),
          ] else
            SwitchListTile(
              key: const Key('field-collection'),
              contentPadding: EdgeInsets.zero,
              title: const Text('Collection'),
              subtitle: Text(
                childCount > 0
                    ? 'Has $childCount sub-expense${childCount == 1 ? '' : 's'}'
                    : 'Holds sub-expenses that can be paid from any '
                          'account, like Misc',
              ),
              value: _isCollection,
              onChanged: childCount > 0
                  ? null
                  : (v) => setState(() => _isCollection = v),
            ),
          TextFormField(
            key: const Key('field-name'),
            controller: _name,
            autofocus: _existing == null,
            textCapitalization: TextCapitalization.sentences,
            decoration: const InputDecoration(labelText: 'Name'),
            validator: (v) =>
                (v?.trim().isEmpty ?? true) ? 'Enter a name' : null,
          ),
          const SizedBox(height: 12),
          _TagField(
            tags: tags,
            value: _tagId,
            inherited: parent == null
                ? null
                : tags.label(effectiveTagId(parent, tree, tags)),
            inheritedFrom: parent?.name,
            onChanged: (v) => setState(() => _tagId = v),
          ),
          const SizedBox(height: 12),
          AmountField(
            key: const Key('field-amount'),
            controller: _amount,
            label: collection ? 'Budget (optional)' : 'Amount',
            required: !collection,
            helperText: collection
                ? 'Leave empty to just add up the sub-expenses'
                : null,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<String?>(
            key: const Key('field-account'),
            initialValue: _accountId,
            decoration: InputDecoration(
              labelText: collection ? 'Account (optional)' : 'Paid from',
              helperText: collection && _accountId == null
                  ? 'Its sub-expenses each choose their own account'
                  : null,
            ),
            items: [
              if (collection)
                const DropdownMenuItem<String?>(
                  value: null,
                  child: Text('No account'),
                )
              else if (_isSub && parentAccount != null)
                DropdownMenuItem<String?>(
                  value: null,
                  child: Text(
                    'Same as ${parent!.name} (${accountName[parentAccount] ?? '?'})',
                  ),
                ),
              for (final a in accountChoices)
                DropdownMenuItem<String?>(value: a.id, child: Text(a.name)),
            ],
            onChanged: (v) => setState(() => _accountId = v),
            // Only a collection, or a sub-expense of a collection that has
            // an account, may leave this empty.
            validator: (v) =>
                v == null &&
                    !collection &&
                    !(_isSub && (parent == null || parentAccount != null))
                ? 'Choose an account'
                : null,
          ),
          const SizedBox(height: 12),
          DropdownButtonFormField<ItemKind>(
            key: const Key('field-kind'),
            initialValue: _kind,
            decoration: const InputDecoration(labelText: 'Kind'),
            items: [
              for (final MapEntry(:key, :value) in itemKindLabels.entries)
                DropdownMenuItem(value: key, child: Text(value)),
            ],
            onChanged: (v) => setState(() => _kind = v ?? _kind),
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: TextFormField(
                  key: const Key('field-due'),
                  controller: _dueDay,
                  decoration: const InputDecoration(
                    labelText: 'Due day (optional)',
                    hintText: '1–31',
                  ),
                  keyboardType: TextInputType.number,
                  validator: (v) {
                    final text = v?.trim() ?? '';
                    if (text.isEmpty) return null;
                    final day = int.tryParse(text);
                    return day == null || day < 1 || day > 31
                        ? 'Use 1–31'
                        : null;
                  },
                ),
              ),
              const SizedBox(width: 12),
              Expanded(
                flex: 2,
                child: TextFormField(
                  key: const Key('field-note'),
                  controller: _note,
                  decoration: const InputDecoration(
                    labelText: 'Note (optional)',
                  ),
                ),
              ),
            ],
          ),
          ...[
            if (canHoldPurchases && !collection)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('add-purchase'),
                  onPressed: _addPurchase,
                  icon: const Icon(Icons.add_shopping_cart),
                  label: Text(
                    childCount == 0
                        ? 'Add a purchase'
                        : 'Add a purchase · $childCount so far',
                  ),
                ),
              ),
            const SizedBox(height: 8),
            const SizedBox(height: 4),
            SegmentedButton<ItemStatus>(
              key: const Key('field-status'),
              showSelectedIcon: false,
              segments: [
                const ButtonSegment(
                  value: ItemStatus.planned,
                  label: Text('Planned', key: Key('status-planned')),
                ),
                const ButtonSegment(
                  value: ItemStatus.allotted,
                  label: Text('Allotted', key: Key('status-allotted')),
                ),
                if (_onCard() || _effectiveStatus == ItemStatus.charged)
                  const ButtonSegment(
                    value: ItemStatus.charged,
                    label: Text('Charged', key: Key('status-charged')),
                  ),
                const ButtonSegment(
                  value: ItemStatus.paid,
                  label: Text('Paid', key: Key('status-paid')),
                ),
              ],
              selected: {_effectiveStatus},
              onSelectionChanged: (s) => setState(() => _status = s.first),
            ),
            Padding(
              padding: const EdgeInsets.only(top: 6),
              child: Text(
                collection
                    ? '${switch (_effectiveStatus) {
                            ItemStatus.planned => 'Budgeted; the money isn’t in the account yet.',
                            ItemStatus.allotted => 'The money is set aside: planned sub-expenses become allotted, and new ones start allotted.',
                            ItemStatus.charged => 'All its sub-expenses are charged to a card.',
                            ItemStatus.paid => 'Done: pays all its sub-expenses, and what’s left of the budget is released.',
                          }} Until it’s paid, the part of the budget its '
                          'sub-expenses don’t use counts too. It becomes '
                          'paid once all its sub-expenses are.'
                    : _isLine
                    ? (_effectiveStatus == ItemStatus.paid
                          ? 'Done: only its purchases count; what’s left '
                                'is released'
                          : 'Open: what’s left after its purchases still '
                                'counts as to pay. Mark it Paid when done.')
                    : switch (_effectiveStatus) {
                        ItemStatus.planned =>
                          'Budgeted; the money isn’t in the account yet',
                        ItemStatus.allotted =>
                          'The money is in the account, waiting to be paid',
                        ItemStatus.charged =>
                          'Charged on ${formatShortDate(_chargedAt)}; the card '
                              'bill isn’t paid yet',
                        ItemStatus.paid =>
                          _onCard()
                              ? 'Card bill paid on ${formatShortDate(_paidAt)}'
                              : 'Paid on ${formatShortDate(_paidAt)}',
                      },
                key: const Key('status-help'),
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ),
            if (_effectiveStatus == ItemStatus.charged)
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('field-charged-date'),
                  onPressed: _pickChargeDate,
                  icon: const Icon(Icons.event),
                  label: const Text('Change charge date'),
                ),
              ),
            if (_paid && !_isLine && !collection) ...[
              Align(
                alignment: Alignment.centerLeft,
                child: TextButton.icon(
                  key: const Key('field-paid-date'),
                  onPressed: _pickDate,
                  icon: const Icon(Icons.event),
                  label: const Text('Change payment date'),
                ),
              ),
              const SizedBox(height: 8),
              Builder(
                builder: (context) {
                  final plannedId =
                      _accountId ?? (_isSub ? parentAccount : null);
                  final planned = accountName[plannedId];
                  return DropdownButtonFormField<String?>(
                    key: const Key('field-paid-from'),
                    initialValue: _paidFrom == plannedId ? null : _paidFrom,
                    decoration: const InputDecoration(
                      labelText: 'Actually paid from',
                      helperText:
                          'Pick another account if it didn’t come from the '
                          'planned one',
                    ),
                    items: [
                      DropdownMenuItem<String?>(
                        value: null,
                        child: Text(
                          planned == null
                              ? 'As planned'
                              : 'As planned ($planned)',
                        ),
                      ),
                      for (final a in accountChoices)
                        if (a.id != plannedId)
                          DropdownMenuItem<String?>(
                            value: a.id,
                            child: Text(a.name),
                          ),
                    ],
                    onChanged: (v) => setState(() => _paidFrom = v),
                  );
                },
              ),
            ],
          ],
        ],
      ),
    );
  }
}

bool _sameDay(DateTime a, DateTime? b) =>
    b != null && a.year == b.year && a.month == b.month && a.day == b.day;

/// The expense's tag, with a button to make a new one on the spot.
class _TagField extends ConsumerWidget {
  const _TagField({
    required this.tags,
    required this.value,
    required this.inherited,
    required this.inheritedFrom,
    required this.onChanged,
  });

  final TagTree tags;
  final String? value;

  /// The tag it gets from its collection (or line) when it has none.
  final String? inherited;
  final String? inheritedFrom;
  final ValueChanged<String?> onChanged;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    // A tag deleted since it was set shows as none.
    final current = tags.byId.containsKey(value) ? value : null;
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Expanded(
          child: KeyedSubtree(
            key: const Key('field-tag'),
            child: DropdownButtonFormField<String?>(
              // Rebuilt when a new tag is picked from the button beside it.
              key: ValueKey('field-tag-$current-${tags.byId.length}'),
              initialValue: current,
              isExpanded: true,
              decoration: InputDecoration(
                labelText: 'Tag',
                helperText: current == null && inherited != null
                    ? 'Uses $inherited from $inheritedFrom'
                    : tags.isEmpty
                    ? 'Make tags like Food or Transpo for reports'
                    : null,
              ),
              items: [
                DropdownMenuItem<String?>(
                  key: const Key('tag-option-none'),
                  value: null,
                  child: Text(
                    inherited == null ? 'No tag' : 'Same as $inheritedFrom',
                  ),
                ),
                for (final t in tags.ordered)
                  DropdownMenuItem<String?>(
                    key: ValueKey('tag-option-${t.id}'),
                    value: t.id,
                    child: Padding(
                      padding: EdgeInsets.only(
                        left: t.parentId == null ? 0 : 16,
                      ),
                      child: Text(
                        t.parentId == null ? t.name : '› ${t.name}',
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ),
              ],
              selectedItemBuilder: (_) => [
                Text(inherited == null ? 'No tag' : 'Same as $inheritedFrom'),
                for (final t in tags.ordered)
                  Text(tags.label(t.id)!, overflow: TextOverflow.ellipsis),
              ],
              onChanged: onChanged,
            ),
          ),
        ),
        Padding(
          padding: const EdgeInsets.only(top: 4),
          child: IconButton(
            key: const Key('field-tag-new'),
            tooltip: 'New tag',
            icon: const Icon(Icons.new_label_outlined),
            onPressed: () async {
              final id = await showTagNameDialog(context, ref);
              if (id != null) onChanged(id);
            },
          ),
        ),
      ],
    );
  }
}
