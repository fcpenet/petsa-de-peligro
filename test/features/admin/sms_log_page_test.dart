import 'package:drift/drift.dart' show Value;
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:petsa/core/db/database.dart';

import '../../helpers/app_harness.dart';
import '../../helpers/test_db.dart';

void main() {
  late AppDatabase db;

  setUp(() => db = createTestDatabase());

  Future<void> log(
    String message,
    String outcome,
    DateTime at, {
    String? detail,
  }) => db
      .into(db.smsLog)
      .insert(
        SmsLogCompanion.insert(
          receivedAt: at,
          message: message,
          outcome: outcome,
          detail: Value(detail),
        ),
      );

  testWidgets('lists what the endpoint received, newest first', (tester) async {
    await log(
      'Your OTP is 1234',
      'ignored',
      DateTime(2026, 12, 7, 9),
      detail: 'not a supplementary charge text',
    );
    await log(
      'Your supplementary, MAY ANN P MINA … S&R MEMBERSHIP FORT',
      'added',
      DateTime(2026, 12, 8, 10, 5),
      detail: 'S&R MEMBERSHIP FORT · ₱9359.00 · 2026-12',
    );
    await log('', 'ignored', DateTime(2026, 12, 6), detail: 'empty text');
    await pumpApp(tester, db, location: '/admin/sms');

    expect(find.text('Text message log'), findsOneWidget);
    final texts = tester
        .widgetList<SelectableText>(find.byType(SelectableText))
        .map((t) => t.data)
        .toList();
    expect(texts, [
      'Your supplementary, MAY ANN P MINA … S&R MEMBERSHIP FORT',
      'Your OTP is 1234',
      '(empty)',
    ]);
    expect(find.text('Added'), findsOneWidget);
    expect(find.text('Not a charge'), findsNWidgets(2));
    expect(find.text('2026-12-08 10:05'), findsOneWidget);
    expect(
      find.text('S&R MEMBERSHIP FORT · ₱9359.00 · 2026-12'),
      findsOneWidget,
    );
    await closeApp(tester, db);
  });

  testWidgets('says when nothing came in yet', (tester) async {
    await pumpApp(tester, db, location: '/admin/sms');
    expect(find.textContaining('Nothing received yet'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('refresh shows new entries', (tester) async {
    await pumpApp(tester, db, location: '/admin/sms');
    await log('new text', 'ignored', DateTime(2026, 12, 8));
    await tester.tap(find.byKey(const Key('sms-log-refresh')));
    await tester.pumpAndSettle();
    expect(find.text('new text'), findsOneWidget);
    await closeApp(tester, db);
  });

  testWidgets('is not in the menus', (tester) async {
    await pumpApp(tester, db);
    expect(find.textContaining('log', findRichText: true), findsNothing);
    await closeApp(tester, db);
  });
}
