import '../../../core/db/database.dart';

/// Notes of collections that bank texts fill automatically (see
/// web_proxy/src/sms.js), e.g. "Added from RCBC texts for MAY ANN P MINA".
const importedCollectionNotePrefix = 'Added from RCBC texts for ';

/// Whether [item] is a collection bank texts fill.
bool isImportedCollection(BudgetItem item) =>
    item.isCollection &&
    item.parentId == null &&
    (item.note?.startsWith(importedCollectionNotePrefix) ?? false);

/// The month's items that bank texts added: their collections and what's
/// in them.
Set<String> importedIds(Iterable<BudgetItem> items) {
  final live = items.where((i) => i.deletedAt == null).toList();
  final ids = {
    for (final i in live)
      if (isImportedCollection(i)) i.id,
  };
  // Charges, and (should one be a line) its purchases.
  for (var pass = 0; pass < 2; pass++) {
    ids.addAll([
      for (final i in live)
        if (i.parentId != null && ids.contains(i.parentId)) i.id,
    ]);
  }
  return ids;
}

/// Whether the month holds nothing but what bank texts added, so it can
/// still be started from a template or last month.
bool onlyImported(Iterable<BudgetItem> items) {
  final imported = importedIds(items);
  return items.every((i) => i.deletedAt != null || imported.contains(i.id));
}
