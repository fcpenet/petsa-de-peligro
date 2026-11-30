import 'package:material_ui/material_ui.dart';

import '../../../core/db/database.dart';

/// How each status reads in the list and in messages.
const statusLabels = {
  ItemStatus.planned: 'Planned',
  ItemStatus.allotted: 'Allotted',
  ItemStatus.charged: 'Charged',
  ItemStatus.paid: 'Paid',
};

/// The icon for each status. Shapes differ, so they read without color.
const statusIcons = {
  ItemStatus.planned: Icons.radio_button_unchecked,
  ItemStatus.allotted: Icons.savings_outlined,
  ItemStatus.charged: Icons.credit_card,
  ItemStatus.paid: Icons.check_circle,
};

/// What [status] means, for tooltips and the legend.
const statusMeanings = {
  ItemStatus.planned: 'Planned: no money set aside yet',
  ItemStatus.allotted: 'Allotted: money set aside, not paid yet',
  ItemStatus.charged: 'Charged to the card: bill not paid yet',
  ItemStatus.paid: 'Paid',
};

Color statusColor(BuildContext context, ItemStatus status) {
  final scheme = Theme.of(context).colorScheme;
  return switch (status) {
    ItemStatus.planned => scheme.outline,
    ItemStatus.allotted => scheme.secondary,
    ItemStatus.charged => scheme.tertiary,
    ItemStatus.paid => scheme.primary,
  };
}

/// An expense's status, shown as an icon. Tapping it moves the expense to
/// [next] (usually paid); long-pressing explains both.
class StatusButton extends StatelessWidget {
  const StatusButton({
    super.key,
    required this.status,
    required this.next,
    required this.onPressed,
    this.customTooltip,
  });

  final ItemStatus status;
  final ItemStatus next;
  final VoidCallback onPressed;

  /// Replaces the usual wording (a budget line explains itself).
  final String? customTooltip;

  /// What it means and what a tap does (a line words this its own way).
  String get tooltip =>
      customTooltip ??
      '${statusMeanings[status]}. '
          'Tap to mark ${statusLabels[next]!.toLowerCase()}.';

  @override
  Widget build(BuildContext context) => IconButton(
    tooltip: tooltip,
    onPressed: onPressed,
    icon: Icon(statusIcons[status], color: statusColor(context, status)),
  );
}
