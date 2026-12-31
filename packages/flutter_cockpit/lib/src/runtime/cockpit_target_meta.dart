import 'package:cockpit_protocol/cockpit_protocol.dart';
import 'package:flutter/widgets.dart';

/// Zero-overhead annotation widget attaching explicit Cockpit discovery
/// metadata to a custom control or container scope without altering layout
/// or semantics.
class CockpitTargetMeta extends StatelessWidget {
  const CockpitTargetMeta({
    super.key,
    this.id,
    this.role,
    this.label,
    this.value,
    this.hint,
    this.enabled,
    this.selected,
    this.checked,
    this.supportedCommands = const <CockpitCommandType>{},
    this.onTap,
    this.onLongPress,
    this.onDoubleTap,
    this.onIncrease,
    this.onDecrease,
    this.onDismiss,
    required this.child,
  });

  final String? id;
  final String? role;
  final String? label;
  final Object? value;
  final String? hint;
  final bool? enabled;
  final bool? selected;
  final CockpitCheckState? checked;
  final Set<CockpitCommandType> supportedCommands;
  final CockpitTapHandler? onTap;
  final CockpitLongPressHandler? onLongPress;
  final CockpitDoubleTapHandler? onDoubleTap;
  final CockpitSemanticActionHandler? onIncrease;
  final CockpitSemanticActionHandler? onDecrease;
  final CockpitSemanticActionHandler? onDismiss;
  final Widget child;

  @override
  Widget build(BuildContext context) => child;
}
