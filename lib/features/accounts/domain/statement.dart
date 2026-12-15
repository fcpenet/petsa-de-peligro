import '../../summary/domain/account_summary.dart' show DayRange;

/// The statement period that closes in [year]/[month] for a card whose
/// statement closes on [day]: from the day after the previous month's
/// closing day to this month's. A day past a month's end closes on its
/// last day (the 31st closes on Feb 28), so day 31 gives calendar months.
DayRange statementPeriod(int year, int month, int day) {
  DateTime close(int y, int m) {
    final last = DateTime(y, m + 1, 0).day;
    return DateTime(y, m, day > last ? last : day);
  }

  final previous = close(year, month - 1);
  return (
    from: DateTime(previous.year, previous.month, previous.day + 1),
    to: close(year, month),
  );
}

/// The statement period [today] falls in.
DayRange currentStatementPeriod(DateTime today, int day) {
  final date = DateTime(today.year, today.month, today.day);
  final thisMonth = statementPeriod(date.year, date.month, day);
  return date.isAfter(thisMonth.to)
      ? statementPeriod(date.year, date.month + 1, day)
      : thisMonth;
}

/// '1st', '2nd', '15th', '31st'.
String ordinalDay(int day) {
  final suffix = (day % 100 >= 11 && day % 100 <= 13)
      ? 'th'
      : switch (day % 10) {
          1 => 'st',
          2 => 'nd',
          3 => 'rd',
          _ => 'th',
        };
  return '$day$suffix';
}
