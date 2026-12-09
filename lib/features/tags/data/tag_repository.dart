import 'package:drift/drift.dart';

import '../../../core/db/database.dart';
import '../../budget/data/budget_repository.dart' show BudgetException;

/// Tags (Food, Transpo…) and their subtags (Food › Groceries). Two levels
/// only: a subtag can't have subtags of its own.
class TagRepository {
  TagRepository(this._db);

  final AppDatabase _db;

  static const maxNameLength = 40;

  SimpleSelectStatement<$TagsTable, Tag> _live() => _db.select(_db.tags)
    ..where((t) => t.deletedAt.isNull())
    ..orderBy([
      (t) => OrderingTerm(expression: t.sortOrder),
      (t) => OrderingTerm(expression: t.name.lower()),
    ]);

  Future<List<Tag>> tags() => _live().get();

  Stream<List<Tag>> watchTags() => _live().watch();

  /// How many expenses (all months) have each tag themselves.
  Stream<Map<String, int>> watchUsage() => _db
      .customSelect(
        'SELECT j.value AS tag_id, COUNT(DISTINCT items.id) AS n '
        'FROM items, json_each(items.tag_ids) AS j '
        "WHERE items.deleted_at IS NULL AND items.tag_ids <> '[]' "
        'GROUP BY j.value',
        readsFrom: {_db.items},
      )
      .watch()
      .map(
        (rows) => {
          for (final r in rows) r.read<String>('tag_id'): r.read<int>('n'),
        },
      );

  Future<String> addTag(String name, {String? parentId}) async {
    final trimmed = _checkName(name);
    final all = await tags();
    _checkParent(all, parentId);
    _checkUnique(all, trimmed, parentId);
    final siblings = all.where((t) => t.parentId == parentId);
    final order = siblings.fold(
      -1,
      (m, t) => t.sortOrder > m ? t.sortOrder : m,
    );
    final id = newId();
    await _db
        .into(_db.tags)
        .insert(
          TagsCompanion.insert(
            id: Value(id),
            name: trimmed,
            parentId: Value(parentId),
            sortOrder: Value(order + 1),
          ),
        );
    return id;
  }

  Future<void> renameTag(String id, String name) async {
    final trimmed = _checkName(name);
    final all = await tags();
    final tag = _find(all, id);
    _checkUnique(all, trimmed, tag.parentId, except: id);
    await _write(id, TagsCompanion(name: Value(trimmed)));
  }

  /// Makes [id] a subtag of [parentId], or a main tag (null).
  Future<void> setParent(String id, String? parentId) async {
    final all = await tags();
    final tag = _find(all, id);
    if (parentId == tag.parentId) return;
    if (parentId == id) throw BudgetException('A tag can’t be its own subtag');
    _checkParent(all, parentId);
    if (parentId != null && all.any((t) => t.parentId == id)) {
      throw BudgetException(
        '“${tag.name}” has subtags, so it can’t be a subtag itself',
      );
    }
    _checkUnique(all, tag.name, parentId, except: id);
    final siblings = all.where((t) => t.parentId == parentId);
    final order = siblings.fold(
      -1,
      (m, t) => t.sortOrder > m ? t.sortOrder : m,
    );
    await _write(
      id,
      TagsCompanion(parentId: Value(parentId), sortOrder: Value(order + 1)),
    );
  }

  /// Deletes [id] and its subtags, taking them off the expenses that had
  /// them (which keep their other tags, or fall back to their collection's).
  Future<void> deleteTag(String id) async {
    final all = await tags();
    _find(all, id);
    final ids = {
      id,
      for (final t in all)
        if (t.parentId == id) t.id,
    };
    final now = DateTime.now();
    await _db.transaction(() async {
      for (final item in await _tagged()) {
        if (!item.tagIds.any(ids.contains)) continue;
        await (_db.update(_db.items)..where((i) => i.id.equals(item.id))).write(
          ItemsCompanion(
            tagIds: Value([
              for (final t in item.tagIds)
                if (!ids.contains(t)) t,
            ]),
            updatedAt: Value(now),
          ),
        );
      }
      await (_db.update(_db.tags)..where((t) => t.id.isIn(ids))).write(
        TagsCompanion(deletedAt: Value(now), updatedAt: Value(now)),
      );
    });
  }

  /// Live expenses with at least one tag.
  Future<List<BudgetItem>> _tagged() =>
      (_db.select(_db.items)..where(
            (i) =>
                i.deletedAt.isNull() &
                const CustomExpression<bool>("items.tag_ids <> '[]'"),
          ))
          .get();

  /// Sets the tags of several expenses at once ([] clears them).
  Future<void> setTags(Iterable<String> itemIds, List<String> tagIds) async {
    final ids = itemIds.toList();
    if (ids.isEmpty) return;
    final all = await tags();
    for (final t in tagIds) {
      _find(all, t);
    }
    await (_db.update(
      _db.items,
    )..where((i) => i.id.isIn(ids) & i.deletedAt.isNull())).write(
      ItemsCompanion(
        tagIds: Value(tagIds.toSet().toList()),
        updatedAt: Value(DateTime.now()),
      ),
    );
  }

  Future<void> _write(String id, TagsCompanion row) async {
    final n =
        await (_db.update(_db.tags)
              ..where((t) => t.id.equals(id) & t.deletedAt.isNull()))
            .write(row.copyWith(updatedAt: Value(DateTime.now())));
    if (n == 0) throw BudgetException('Tag not found');
  }

  String _checkName(String name) {
    final trimmed = name.trim();
    if (trimmed.isEmpty) throw BudgetException('Enter a name');
    if (trimmed.length > maxNameLength) {
      throw BudgetException('Keep it to $maxNameLength characters');
    }
    return trimmed;
  }

  Tag _find(List<Tag> all, String id) {
    for (final t in all) {
      if (t.id == id) return t;
    }
    throw BudgetException('Tag not found');
  }

  void _checkParent(List<Tag> all, String? parentId) {
    if (parentId == null) return;
    final parent = _find(all, parentId);
    if (parent.parentId != null) {
      throw BudgetException('Subtags can’t have subtags');
    }
  }

  void _checkUnique(
    List<Tag> all,
    String name,
    String? parentId, {
    String? except,
  }) {
    final lower = name.toLowerCase();
    if (all.any(
      (t) =>
          t.id != except &&
          t.parentId == parentId &&
          t.name.toLowerCase() == lower,
    )) {
      throw BudgetException(
        parentId == null
            ? 'There’s already a tag named “$name”'
            : 'There’s already a subtag named “$name” there',
      );
    }
  }
}
