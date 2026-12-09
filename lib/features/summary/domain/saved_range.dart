import '../../../core/prefs/local_store.dart';
import 'account_summary.dart' show DayRange;

/// The date range last picked on Summary or Charts. While one is saved,
/// those pages open on it (from the menu, and after a refresh) instead of
/// the whole month. "Back to month view" forgets it.
abstract final class SavedRange {
  static const _key = 'petsa.dateRange';

  static DayRange? get() {
    final text = readLocal(_key);
    final m = RegExp(r'^(\d{4}-\d{2}-\d{2})\.\.(\d{4}-\d{2}-\d{2})$')
        .firstMatch(text ?? '');
    if (m == null) return null;
    final from = DateTime.tryParse(m[1]!);
    final to = DateTime.tryParse(m[2]!);
    if (from == null || to == null || to.isBefore(from)) return null;
    return (from: from, to: to);
  }

  static void set(DayRange? range) => writeLocal(
    _key,
    range == null ? null : '${dayText(range.from)}..${dayText(range.to)}',
  );

  static String dayText(DateTime d) =>
      '${d.year.toString().padLeft(4, '0')}-'
      '${d.month.toString().padLeft(2, '0')}-'
      '${d.day.toString().padLeft(2, '0')}';
}
