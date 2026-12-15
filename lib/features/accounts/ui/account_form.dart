import 'package:drift/drift.dart' show Value;
import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/database.dart';
import '../../../core/ui/adaptive.dart';
import '../../budget/data/budget_repository.dart';
import '../../budget/domain/imported.dart';
import '../data/account_repository.dart';
import '../domain/statement.dart';

const accountTypeLabels = {
  AccountType.bank: 'Bank account',
  AccountType.creditCard: 'Credit card',
  AccountType.ewallet: 'E-wallet',
  AccountType.cash: 'Cash',
};

const accountTypeIcons = {
  AccountType.bank: Icons.account_balance,
  AccountType.creditCard: Icons.credit_card,
  AccountType.ewallet: Icons.account_balance_wallet,
  AccountType.cash: Icons.payments,
};

Future<void> showAccountForm(BuildContext context, {Account? existing}) =>
    showFormSheet(context, builder: (_) => AccountForm(existing: existing));

class AccountForm extends ConsumerStatefulWidget {
  const AccountForm({super.key, this.existing});

  final Account? existing;

  @override
  ConsumerState<AccountForm> createState() => _AccountFormState();
}

class _AccountFormState extends ConsumerState<AccountForm> {
  final _formKey = GlobalKey<FormState>();
  late final _name = TextEditingController(text: widget.existing?.name);
  late final TextEditingController _bank;
  late AccountType _type = widget.existing?.type ?? AccountType.bank;
  late bool _archived = widget.existing?.archived ?? false;
  bool _saving = false;
  String? _error;

  @override
  void initState() {
    super.initState();
    final institutions = ref.read(institutionsProvider).value ?? const [];
    final bank = institutions
        .where((i) => i.id == widget.existing?.institutionId)
        .firstOrNull;
    _bank = TextEditingController(text: bank?.name);
  }

  @override
  void dispose() {
    _name.dispose();
    _bank.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() => _saving = true);
    final repo = ref.read(accountRepositoryProvider);
    try {
      final bank = _bank.text.trim();
      final institutionId = bank.isEmpty
          ? null
          : await repo.findOrCreateInstitution(bank);
      final existing = widget.existing;
      if (existing == null) {
        final count = ref.read(accountsProvider).value?.length ?? 0;
        await repo.createAccount(
          name: _name.text,
          type: _type,
          institutionId: institutionId,
          sortOrder: count,
        );
      } else {
        await repo.updateAccount(
          existing.id,
          name: _name.text,
          type: _type,
          institutionId: Value(institutionId),
        );
        if (_archived != existing.archived) {
          await repo.setArchived(existing.id, archived: _archived);
        }
      }
      if (mounted) Navigator.of(context).pop();
    } catch (e) {
      setState(() {
        _saving = false;
        _error = 'Could not save: $e';
      });
    }
  }

  @override
  Widget build(BuildContext context) => Form(
    key: _formKey,
    child: FormLayout(
      title: widget.existing == null ? 'Add account' : 'Edit account',
      saving: _saving,
      error: _error,
      onSave: _save,
      children: [
        TextFormField(
          key: const Key('field-name'),
          controller: _name,
          autofocus: widget.existing == null,
          decoration: const InputDecoration(
            labelText: 'Name',
            hintText: 'e.g. UB, RCBC Card, GCash',
          ),
          validator: (v) => (v?.trim().isEmpty ?? true) ? 'Enter a name' : null,
        ),
        const SizedBox(height: 12),
        DropdownButtonFormField<AccountType>(
          key: const Key('field-type'),
          initialValue: _type,
          decoration: const InputDecoration(labelText: 'Type'),
          items: [
            for (final MapEntry(:key, :value) in accountTypeLabels.entries)
              DropdownMenuItem(
                value: key,
                child: Row(
                  children: [
                    Icon(accountTypeIcons[key], size: 18),
                    const SizedBox(width: 8),
                    Text(value),
                  ],
                ),
              ),
          ],
          onChanged: (t) => setState(() => _type = t ?? _type),
        ),
        const SizedBox(height: 12),
        TextFormField(
          key: const Key('field-bank'),
          controller: _bank,
          decoration: const InputDecoration(
            labelText: 'Bank (optional)',
            hintText: 'e.g. BPI',
          ),
        ),
        if (widget.existing != null) ...[
          const SizedBox(height: 8),
          SwitchListTile(
            key: const Key('field-archived'),
            contentPadding: EdgeInsets.zero,
            title: const Text('Archived'),
            subtitle: const Text(
              'Hidden from new entries. Past months keep it.',
            ),
            value: _archived,
            onChanged: (v) => setState(() => _archived = v),
          ),
          if (widget.existing!.type == AccountType.creditCard &&
              _type == AccountType.creditCard) ...[
            const Divider(height: 24),
            CardShareSection(accountId: widget.existing!.id),
          ],
        ],
      ],
    ),
  );
}

/// Turns a no-login page for this card on or off, e.g. for a supplementary
/// cardholder: they see the card's charges month by month and can't change
/// anything.
class CardShareSection extends ConsumerStatefulWidget {
  const CardShareSection({super.key, required this.accountId});

  final String accountId;

  @override
  ConsumerState<CardShareSection> createState() => _CardShareSectionState();
}

class _CardShareSectionState extends ConsumerState<CardShareSection> {
  bool _busy = false;

  AccountRepository get _repo => ref.read(accountRepositoryProvider);

  Future<void> _run(Future<void> Function() action, String done) async {
    setState(() => _busy = true);
    try {
      await action();
      _toast(done);
    } catch (e) {
      _toast('Could not save: $e');
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  void _toast(String message) {
    if (!mounted) return;
    ScaffoldMessenger.maybeOf(context)
      ?..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(message)));
  }

  Future<void> _open(String url) async {
    final opened = await ref.read(openUrlProvider)(url);
    if (!opened) _toast('Couldn’t open the link. Copy it instead.');
  }

  Future<void> _copy(String url) async {
    await Clipboard.setData(ClipboardData(text: url));
    _toast('Link copied');
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final shares = ref.watch(cardSharesProvider(widget.accountId)).value ?? [];
    final holders =
        ref.watch(supplementaryHoldersProvider(widget.accountId)).value ??
        const <String>[];
    return Column(
      key: const Key('card-share'),
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text('Card page', style: theme.textTheme.titleSmall),
        const SizedBox(height: 4),
        Text(
          'A read-only page anyone with the link can open without logging '
          'in. Share the whole card, or only a supplementary cardholder’s '
          'charges. Turn a link off or replace it if it was shared by '
          'mistake.',
          style: theme.textTheme.bodySmall,
        ),
        const SizedBox(height: 12),
        _statementDay(context),
        for (final holder in [null, ...holders])
          _shareRow(
            context,
            holder: holder,
            share: shares.where((s) => s.holder == holder).firstOrNull,
          ),
        const SizedBox(height: 12),
        TextButton.icon(
          key: const Key('add-supplementary'),
          onPressed: _busy ? null : _addHolder,
          icon: const Icon(Icons.person_add_alt),
          label: const Text('Add supplementary cardholder'),
        ),
      ],
    );
  }

  /// When the card's statement closes, so its card pages show a statement
  /// period instead of a calendar month.
  Widget _statementDay(BuildContext context) {
    final account = (ref.watch(accountsProvider).value ?? const <Account>[])
        .where((a) => a.id == widget.accountId)
        .firstOrNull;
    final day = account?.statementDay;
    final now = DateTime.now();
    String example(int d) {
      final p = currentStatementPeriod(now, d);
      return '${formatShortDate(p.from)} – ${formatShortDate(p.to)}';
    }

    return DropdownButtonFormField<int?>(
      key: ValueKey('statement-day-$day'),
      initialValue: day,
      isExpanded: true,
      decoration: InputDecoration(
        labelText: 'Statement period',
        helperText: day == null
            ? 'Card pages go by calendar month'
            : 'Card pages open on the current period: ${example(day)}',
        helperMaxLines: 2,
      ),
      items: [
        const DropdownMenuItem<int?>(
          key: Key('statement-day-none'),
          value: null,
          child: Text('Calendar month'),
        ),
        for (var d = 1; d <= 31; d++)
          DropdownMenuItem<int?>(
            key: ValueKey('statement-day-option-$d'),
            value: d,
            child: Text('Closes on the ${ordinalDay(d)}'),
          ),
      ],
      onChanged: _busy
          ? null
          : (d) => _run(
              () => _repo.setStatementDay(widget.accountId, d),
              d == null
                  ? 'Card pages go by calendar month'
                  : 'Statement closes on the ${ordinalDay(d)}',
            ),
    );
  }

  Future<void> _addHolder() async {
    final holder = await showDialog<String>(
      context: context,
      builder: (_) => _HolderDialog(accountId: widget.accountId),
    );
    if (holder == null || !mounted) return;
    ref.invalidate(supplementaryHoldersProvider(widget.accountId));
    _toast(
      '${holderShortName(holder)} added. Their charges from the bank’s '
      'texts go in “Supplementary · ${holderShortName(holder)}”.',
    );
  }

  Widget _shareRow(
    BuildContext context, {
    required String? holder,
    required CardShare? share,
  }) {
    final theme = Theme.of(context);
    final id = holder ?? 'card';
    final url = share == null ? null : cardShareUrl(share.token);
    return Padding(
      key: ValueKey('share-$id'),
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            holder == null
                ? 'Whole card'
                : '${holderShortName(holder)} (supplementary) · only their '
                      'charges',
            style: theme.textTheme.labelLarge,
          ),
          const SizedBox(height: 4),
          if (url == null)
            OutlinedButton.icon(
              key: ValueKey('share-create-$id'),
              onPressed: _busy
                  ? null
                  : () => _run(
                      () => _repo.createCardShare(
                        widget.accountId,
                        holder: holder,
                      ),
                      'Card page link created',
                    ),
              icon: const Icon(Icons.link),
              label: const Text('Create a link'),
            )
          else ...[
            SelectableText(
              url,
              key: ValueKey('share-link-$id'),
              style: theme.textTheme.bodySmall?.copyWith(
                fontFamily: 'monospace',
              ),
            ),
            const SizedBox(height: 4),
            Wrap(
              spacing: 8,
              runSpacing: 4,
              children: [
                FilledButton.tonalIcon(
                  key: ValueKey('share-open-$id'),
                  onPressed: () => _open(url),
                  icon: const Icon(Icons.open_in_new),
                  label: const Text('Open'),
                ),
                FilledButton.tonalIcon(
                  key: ValueKey('share-copy-$id'),
                  onPressed: () => _copy(url),
                  icon: const Icon(Icons.copy),
                  label: const Text('Copy link'),
                ),
                TextButton.icon(
                  key: ValueKey('share-replace-$id'),
                  onPressed: _busy
                      ? null
                      : () => _run(
                          () => _repo.createCardShare(
                            widget.accountId,
                            holder: holder,
                          ),
                          'New link created; the old one no longer works',
                        ),
                  icon: const Icon(Icons.autorenew),
                  label: const Text('New link'),
                ),
                TextButton.icon(
                  key: ValueKey('share-revoke-$id'),
                  onPressed: _busy
                      ? null
                      : () => _run(
                          () => _repo.revokeCardShare(
                            widget.accountId,
                            holder: holder,
                          ),
                          'Card page turned off',
                        ),
                  icon: const Icon(Icons.link_off),
                  label: const Text('Turn off'),
                ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}

/// Asks for a supplementary cardholder's name, as the bank's texts write
/// it, and sets them up. Pops with the saved name.
class _HolderDialog extends ConsumerStatefulWidget {
  const _HolderDialog({required this.accountId});

  final String accountId;

  @override
  ConsumerState<_HolderDialog> createState() => _HolderDialogState();
}

class _HolderDialogState extends ConsumerState<_HolderDialog> {
  final _name = TextEditingController();
  String? _error;
  bool _saving = false;

  @override
  void dispose() {
    _name.dispose();
    super.dispose();
  }

  Future<void> _save() async {
    setState(() {
      _saving = true;
      _error = null;
    });
    try {
      final holder = await ref
          .read(accountRepositoryProvider)
          .addSupplementaryHolder(
            widget.accountId,
            _name.text,
            yearMonth: BudgetRepository.yearMonthOf(DateTime.now()),
          );
      if (mounted) Navigator.of(context).pop(holder);
    } on BudgetException catch (e) {
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final short = holderShortName(_name.text);
    return AlertDialog(
      title: const Text('Add supplementary cardholder'),
      content: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Text(
            'Type their name exactly as the bank’s texts write it, so their '
            'charges land in the right place.',
          ),
          const SizedBox(height: 12),
          TextField(
            key: const Key('holder-name'),
            controller: _name,
            autofocus: true,
            textCapitalization: TextCapitalization.characters,
            decoration: InputDecoration(
              labelText: 'Name on the card',
              hintText: 'e.g. MAY ANN P MINA',
              helperText: short.isEmpty
                  ? null
                  : 'Shows as “Supplementary · $short”',
              errorText: _error,
            ),
            onChanged: (_) => setState(() {}),
            onSubmitted: (_) => _saving ? null : _save(),
          ),
        ],
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('holder-save'),
          onPressed: _saving ? null : _save,
          child: const Text('Add'),
        ),
      ],
    );
  }
}
