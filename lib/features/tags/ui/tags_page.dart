import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/database.dart';
import '../../../core/ui/adaptive.dart';
import '../../budget/data/budget_repository.dart' show BudgetException;
import '../domain/tags.dart';

/// Tags to start from on an empty page.
const suggestedTags = ['Food', 'Alcohol', 'Transpo', 'Bills', 'Health'];

class TagsPage extends ConsumerWidget {
  const TagsPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final tags = ref.watch(tagsProvider);
    final usage = ref.watch(tagUsageProvider).value ?? const {};
    return Scaffold(
      appBar: AppBar(title: const Text('Tags')),
      floatingActionButton: FloatingActionButton.extended(
        key: const Key('add-tag'),
        onPressed: () => showTagNameDialog(context, ref),
        icon: const Icon(Icons.add),
        label: const Text('Tag'),
      ),
      body: switch (tags) {
        AsyncData(:final value) => _TagList(tree: TagTree(value), usage: usage),
        AsyncError(:final error) => Center(child: Text('Error: $error')),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _TagList extends ConsumerWidget {
  const _TagList({required this.tree, required this.usage});

  final TagTree tree;
  final Map<String, int> usage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final theme = Theme.of(context);
    String used(String id) {
      final n = usage[id] ?? 0;
      return n == 0 ? 'Not used yet' : '$n expense${n == 1 ? '' : 's'}';
    }

    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 720),
        child: ListView(
          key: const Key('tags-list'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 96),
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(8, 4, 8, 12),
              child: Text(
                'Tag expenses (Food, Alcohol…) to see where money goes in '
                'Charts › By tag. An expense can have several tags; each '
                'combination, like Food + Alcohol, is its own slice. A '
                'subtag, like Food › Groceries, counts under its main tag. '
                'Sub-expenses use their collection’s tags unless they have '
                'their own.',
                style: theme.textTheme.bodySmall,
              ),
            ),
            if (tree.isEmpty)
              Card(
                key: const Key('tags-empty'),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('No tags yet. Start with some of these:'),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: [
                          for (final name in suggestedTags)
                            ActionChip(
                              key: Key('suggest-$name'),
                              avatar: const Icon(Icons.add, size: 18),
                              label: Text(name),
                              onPressed: () =>
                                  ref.read(tagRepositoryProvider).addTag(name),
                            ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            for (final root in tree.roots)
              Card(
                key: ValueKey('tag-card-${root.id}'),
                child: Column(
                  children: [
                    ListTile(
                      key: ValueKey('tag-${root.id}'),
                      leading: const Icon(Icons.label_outline),
                      title: Text(root.name),
                      subtitle: Text(
                        [
                          if (tree.childrenOf(root.id).isNotEmpty)
                            '${tree.childrenOf(root.id).length} subtag'
                                '${tree.childrenOf(root.id).length == 1 ? '' : 's'}',
                          used(root.id),
                        ].join(' · '),
                      ),
                      trailing: _TagMenu(tag: root, tree: tree, usage: usage),
                    ),
                    for (final sub in tree.childrenOf(root.id))
                      ListTile(
                        key: ValueKey('tag-${sub.id}'),
                        contentPadding: const EdgeInsets.only(
                          left: 56,
                          right: 16,
                        ),
                        leading: const Icon(
                          Icons.subdirectory_arrow_right,
                          size: 20,
                        ),
                        title: Text(sub.name),
                        subtitle: Text(used(sub.id)),
                        trailing: _TagMenu(tag: sub, tree: tree, usage: usage),
                      ),
                    Align(
                      alignment: Alignment.centerLeft,
                      child: Padding(
                        padding: const EdgeInsets.fromLTRB(48, 0, 8, 8),
                        child: TextButton.icon(
                          key: ValueKey('add-subtag-${root.id}'),
                          onPressed: () =>
                              showTagNameDialog(context, ref, parent: root),
                          icon: const Icon(Icons.add, size: 18),
                          label: Text('Subtag of ${root.name}'),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
          ],
        ),
      ),
    );
  }
}

enum _TagAction { rename, move, delete }

class _TagMenu extends ConsumerWidget {
  const _TagMenu({required this.tag, required this.tree, required this.usage});

  final Tag tag;
  final TagTree tree;
  final Map<String, int> usage;

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final hasSubtags = tree.childrenOf(tag.id).isNotEmpty;
    final canMove =
        tag.parentId != null ||
        (!hasSubtags && tree.roots.any((r) => r.id != tag.id));
    return PopupMenuButton<_TagAction>(
      key: ValueKey('tag-menu-${tag.id}'),
      tooltip: 'More for ${tag.name}',
      onSelected: (a) => switch (a) {
        _TagAction.rename => showTagNameDialog(context, ref, existing: tag),
        _TagAction.move => _move(context, ref),
        _TagAction.delete => _delete(context, ref),
      },
      itemBuilder: (_) => [
        const PopupMenuItem(
          key: Key('tag-rename'),
          value: _TagAction.rename,
          child: Text('Rename'),
        ),
        if (canMove)
          PopupMenuItem(
            key: const Key('tag-move'),
            value: _TagAction.move,
            child: Text(tag.parentId == null ? 'Make it a subtag…' : 'Move…'),
          ),
        const PopupMenuItem(
          key: Key('tag-delete'),
          value: _TagAction.delete,
          child: Text('Delete'),
        ),
      ],
    );
  }

  Future<void> _move(BuildContext context, WidgetRef ref) async {
    const mainTag = '';
    final choice = await showDialog<String>(
      context: context,
      builder: (c) => SimpleDialog(
        title: Text('Move “${tag.name}”'),
        children: [
          if (tag.parentId != null)
            SimpleDialogOption(
              key: const Key('move-to-main'),
              onPressed: () => Navigator.of(c).pop(mainTag),
              child: const Text('Make it a main tag'),
            ),
          for (final r in tree.roots)
            if (r.id != tag.id && r.id != tag.parentId)
              SimpleDialogOption(
                key: ValueKey('move-to-${r.id}'),
                onPressed: () => Navigator.of(c).pop(r.id),
                child: Text('Under ${r.name}'),
              ),
        ],
      ),
    );
    if (choice == null || !context.mounted) return;
    await _run(
      context,
      () => ref
          .read(tagRepositoryProvider)
          .setParent(tag.id, choice == mainTag ? null : choice),
    );
  }

  Future<void> _delete(BuildContext context, WidgetRef ref) async {
    final subs = tree.childrenOf(tag.id);
    final used = [tag, ...subs].fold(0, (n, t) => n + (usage[t.id] ?? 0));
    final ok = await confirmDelete(
      context,
      '“${tag.name}”',
      detail: [
        if (subs.isNotEmpty)
          'Its ${subs.length} subtag${subs.length == 1 ? '' : 's'} go too.',
        if (used > 0)
          'It comes off $used expense${used == 1 ? '' : 's'} (they keep '
              'any other tags).',
      ].join(' ').ifEmpty(null),
    );
    if (!ok || !context.mounted) return;
    await _run(
      context,
      () => ref.read(tagRepositoryProvider).deleteTag(tag.id),
    );
  }
}

extension on String {
  String? ifEmpty(String? other) => isEmpty ? other : this;
}

Future<void> _run(BuildContext context, Future<void> Function() action) async {
  try {
    await action();
  } on BudgetException catch (e) {
    if (context.mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(e.message)));
    }
  }
}

/// Asks for a tag name and saves it: a new tag (under [parent] when given)
/// or a rename of [existing]. Returns the tag's id, or null if cancelled.
Future<String?> showTagNameDialog(
  BuildContext context,
  WidgetRef ref, {
  Tag? parent,
  Tag? existing,
}) => showDialog<String>(
  context: context,
  builder: (_) => _TagNameDialog(parent: parent, existing: existing),
);

class _TagNameDialog extends ConsumerStatefulWidget {
  const _TagNameDialog({this.parent, this.existing});

  final Tag? parent;
  final Tag? existing;

  @override
  ConsumerState<_TagNameDialog> createState() => _TagNameDialogState();
}

class _TagNameDialogState extends ConsumerState<_TagNameDialog> {
  late final _name = TextEditingController(text: widget.existing?.name);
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
    final repo = ref.read(tagRepositoryProvider);
    try {
      final existing = widget.existing;
      final String id;
      if (existing == null) {
        id = await repo.addTag(_name.text, parentId: widget.parent?.id);
      } else {
        await repo.renameTag(existing.id, _name.text);
        id = existing.id;
      }
      if (mounted) Navigator.of(context).pop(id);
    } on BudgetException catch (e) {
      setState(() {
        _saving = false;
        _error = e.message;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final parent = widget.parent;
    return AlertDialog(
      title: Text(
        widget.existing != null
            ? 'Rename tag'
            : parent == null
            ? 'New tag'
            : 'New subtag of ${parent.name}',
      ),
      content: TextField(
        key: const Key('tag-name'),
        controller: _name,
        autofocus: true,
        maxLength: 40,
        textCapitalization: TextCapitalization.sentences,
        decoration: InputDecoration(
          labelText: 'Name',
          hintText: parent == null ? 'e.g. Food' : 'e.g. Groceries',
          errorText: _error,
        ),
        onSubmitted: (_) => _saving ? null : _save(),
      ),
      actions: [
        TextButton(
          onPressed: _saving ? null : () => Navigator.of(context).pop(),
          child: const Text('Cancel'),
        ),
        FilledButton(
          key: const Key('tag-save'),
          onPressed: _saving ? null : _save,
          child: const Text('Save'),
        ),
      ],
    );
  }
}
