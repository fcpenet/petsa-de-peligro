import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';

import '../../../app/providers.dart';

/// Counts supplementary card charges (added from bank texts) in the totals,
/// or leaves them out. One switch for Budget and Summary, remembered in this
/// browser.
class SupplementaryToggle extends ConsumerWidget {
  const SupplementaryToggle({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final include = ref.watch(includeSupplementaryProvider);
    return CheckboxListTile(
      key: const Key('summary-supplementary'),
      value: include,
      onChanged: (v) =>
          ref.read(includeSupplementaryProvider.notifier).set(v ?? true),
      controlAffinity: ListTileControlAffinity.leading,
      dense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 4),
      title: const Text('Include supplementary card charges'),
      subtitle: include
          ? null
          : const Text(
              'Charges added from bank texts are left out of the totals, '
              'here and in Summary.',
            ),
    );
  }
}
