import 'package:flutter/services.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:go_router/go_router.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';
import '../../../core/db/database.dart';
import '../data/sms_log_repository.dart';

final smsLogProvider = FutureProvider.autoDispose<List<SmsLogEntry>>(
  (ref) => SmsLogRepository(ref.watch(databaseProvider)).recent(),
);

const _outcomes = {
  'added': ('Added', Icons.check_circle),
  'duplicate': ('Already added', Icons.content_copy),
  'ignored': ('Not a charge', Icons.do_not_disturb_on_outlined),
  'unknown_card': ('Unknown card', Icons.credit_card_off_outlined),
  'error': ('Error', Icons.error_outline),
};

/// What the bank-text endpoint (/api/sms) received and did: the hidden
/// admin page at `#/admin/sms`. Not in the menus; like the rest of the
/// app it needs the Cloudflare Access login.
class SmsLogPage extends ConsumerWidget {
  const SmsLogPage({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final log = ref.watch(smsLogProvider);
    return Scaffold(
      appBar: AppBar(
        leading: BackButton(
          onPressed: () => context.canPop() ? context.pop() : context.go('/'),
        ),
        title: const Text('Text message log'),
        actions: [
          IconButton(
            key: const Key('sms-log-refresh'),
            tooltip: 'Refresh',
            onPressed: () => ref.invalidate(smsLogProvider),
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: switch (log) {
        AsyncData(:final value) when value.isEmpty => const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(
              'Nothing received yet. Texts the iPhone Shortcut sends to '
              '/api/sms show up here, newest first, for 90 days.',
              textAlign: TextAlign.center,
            ),
          ),
        ),
        AsyncData(:final value) => ListView.separated(
          key: const Key('sms-log'),
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 24),
          itemCount: value.length,
          separatorBuilder: (_, _) => const SizedBox(height: 8),
          itemBuilder: (context, i) => _Entry(value[i]),
        ),
        AsyncError(:final error) => Center(
          child: Padding(
            padding: const EdgeInsets.all(24),
            child: Text('Could not load the log: $error'),
          ),
        ),
        _ => const Center(child: CircularProgressIndicator()),
      },
    );
  }
}

class _Entry extends StatelessWidget {
  const _Entry(this.entry);

  final SmsLogEntry entry;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final (label, icon) =
        _outcomes[entry.outcome] ?? (entry.outcome, Icons.help_outline);
    final color = switch (entry.outcome) {
      'added' => theme.colorScheme.primary,
      'error' || 'unknown_card' => theme.colorScheme.error,
      _ => theme.colorScheme.outline,
    };
    final t = entry.receivedAt.toLocal();
    String two(int n) => n.toString().padLeft(2, '0');
    final when =
        '${t.year}-${two(t.month)}-${two(t.day)} ${two(t.hour)}:${two(t.minute)}';
    return Card(
      key: ValueKey('sms-log-${entry.id}'),
      margin: EdgeInsets.zero,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(icon, size: 18, color: color),
                const SizedBox(width: 6),
                Text(
                  label,
                  style: theme.textTheme.labelLarge?.copyWith(color: color),
                ),
                const Spacer(),
                Text(when, style: theme.textTheme.bodySmall),
                IconButton(
                  tooltip: 'Copy text',
                  visualDensity: VisualDensity.compact,
                  onPressed: () =>
                      Clipboard.setData(ClipboardData(text: entry.message)),
                  icon: const Icon(Icons.copy, size: 18),
                ),
              ],
            ),
            if (entry.detail case final detail?)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Text(detail, style: theme.textTheme.bodySmall),
              ),
            SelectableText(
              entry.message.isEmpty ? '(empty)' : entry.message,
              style: theme.textTheme.bodyMedium?.copyWith(
                fontFamily: 'monospace',
                fontStyle: entry.message.isEmpty ? FontStyle.italic : null,
              ),
            ),
          ],
        ),
      ),
    );
  }
}
