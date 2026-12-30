import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../../l10n/todo_strings.dart';
import '../../model/todo_priority.dart';
import '../../model/todo_task.dart';
import '../theme/orbit_todo_theme.dart';

/// Custom-painted bar chart summarizing task distribution by [TodoPriority].
///
/// Hosts can inspect and drive individual bars through [barRects] and
/// [onPrioritySelected].
final class TodoProgressChart extends StatelessWidget {
  const TodoProgressChart({
    required this.tasks,
    this.selectedPriority,
    this.onPrioritySelected,
    this.height = 148,
    super.key,
  });

  static const double _horizontalPadding = 16;
  static const double _topPadding = 14;
  static const double _bottomLabelSpace = 28;
  static const double _barGap = 14;

  final List<TodoTask> tasks;
  final TodoPriority? selectedPriority;
  final ValueChanged<TodoPriority>? onPrioritySelected;
  final double height;

  /// Counts of tasks in each [TodoPriority] bucket.
  Map<TodoPriority, int> get countsByPriority {
    final counts = <TodoPriority, int>{
      for (final priority in TodoPriority.values) priority: 0,
    };
    for (final task in tasks) {
      counts[task.priority] = (counts[task.priority] ?? 0) + 1;
    }
    return Map<TodoPriority, int>.unmodifiable(counts);
  }

  /// Deterministic slot bounds (in local canvas coordinates) for each bar.
  static Map<TodoPriority, Rect> barRects(Size size) {
    const priorities = TodoPriority.values;
    final usableWidth = math.max(0.0, size.width - (_horizontalPadding * 2));
    final totalGap = _barGap * (priorities.length - 1);
    final slotWidth = math.max(
      0.0,
      (usableWidth - totalGap) / priorities.length,
    );
    final slotTop = _topPadding;
    final slotHeight = math.max(
      0.0,
      size.height - _topPadding - _bottomLabelSpace,
    );
    return <TodoPriority, Rect>{
      for (var index = 0; index < priorities.length; index += 1)
        priorities[index]: Rect.fromLTWH(
          _horizontalPadding + index * (slotWidth + _barGap),
          slotTop,
          slotWidth,
          slotHeight,
        ),
    };
  }

  static TodoPriority? hitTestPriority(Size size, Offset localPosition) {
    for (final entry in barRects(size).entries) {
      if (entry.value.contains(localPosition)) {
        return entry.key;
      }
    }
    return null;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colorScheme = theme.colorScheme;
    final strings = TodoStrings.of(context);
    final counts = countsByPriority;

    return DecoratedBox(
      decoration: BoxDecoration(
        color: theme.editorialSurfaceColor,
        border: Border.all(
          color: colorScheme.outlineVariant.withAlphaFraction(0.86),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(18, 16, 18, 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: <Widget>[
            Row(
              children: <Widget>[
                Text(
                  strings.priorityDistributionTitle,
                  style: theme.textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const Spacer(),
                Text(
                  '${tasks.length}',
                  style: theme.textTheme.labelLarge?.copyWith(
                    color: colorScheme.onSurfaceVariant,
                    fontFamily: 'SpaceGrotesk',
                  ),
                ),
              ],
            ),
            const SizedBox(height: 10),
            LayoutBuilder(
              builder: (context, constraints) {
                final size = Size(constraints.maxWidth, height);
                return GestureDetector(
                  behavior: HitTestBehavior.opaque,
                  onTapUp: onPrioritySelected == null
                      ? null
                      : (details) {
                          final hit = hitTestPriority(
                            size,
                            details.localPosition,
                          );
                          if (hit != null) {
                            onPrioritySelected!(hit);
                          }
                        },
                  child: CustomPaint(
                    size: size,
                    painter: _TodoProgressChartPainter(
                      counts: counts,
                      selectedPriority: selectedPriority,
                      colorScheme: colorScheme,
                      labelStyle:
                          theme.textTheme.labelSmall ??
                          const TextStyle(fontSize: 11),
                    ),
                  ),
                );
              },
            ),
          ],
        ),
      ),
    );
  }
}

final class _TodoProgressChartPainter extends CustomPainter {
  const _TodoProgressChartPainter({
    required this.counts,
    required this.selectedPriority,
    required this.colorScheme,
    required this.labelStyle,
  });

  final Map<TodoPriority, int> counts;
  final TodoPriority? selectedPriority;
  final ColorScheme colorScheme;
  final TextStyle labelStyle;

  @override
  void paint(Canvas canvas, Size size) {
    final rects = TodoProgressChart.barRects(size);
    final maxCount = counts.values.fold<int>(1, math.max);

    final trackPaint = Paint()
      ..color = colorScheme.surfaceContainerHighest.withAlphaFraction(0.75);
    final baselinePaint = Paint()
      ..color = colorScheme.outlineVariant.withAlphaFraction(0.9)
      ..strokeWidth = 1;

    final baselineY = size.height - TodoProgressChart._bottomLabelSpace;
    canvas.drawLine(
      Offset(TodoProgressChart._horizontalPadding, baselineY),
      Offset(size.width - TodoProgressChart._horizontalPadding, baselineY),
      baselinePaint,
    );

    for (final priority in TodoPriority.values) {
      final slot = rects[priority]!;
      final count = counts[priority] ?? 0;
      final isSelected = selectedPriority == priority;
      final barColor = switch (priority) {
        TodoPriority.low => colorScheme.secondary,
        TodoPriority.medium => colorScheme.tertiary,
        TodoPriority.high => colorScheme.primary,
        TodoPriority.urgent => colorScheme.error,
      };

      canvas.drawRect(slot, trackPaint);

      final fillHeight = count == 0 ? 0.0 : (count / maxCount) * slot.height;
      final barRect = Rect.fromLTWH(
        slot.left,
        slot.bottom - fillHeight,
        slot.width,
        fillHeight,
      );
      if (fillHeight > 0) {
        canvas.drawRect(
          barRect,
          Paint()..color = barColor.withAlphaFraction(isSelected ? 1.0 : 0.85),
        );
      }

      if (isSelected) {
        canvas.drawRect(
          slot.deflate(1),
          Paint()
            ..color = barColor
            ..style = PaintingStyle.stroke
            ..strokeWidth = 2,
        );
      }

      _paintText(
        canvas,
        '$count',
        Offset(slot.center.dx, math.max(2, slot.bottom - fillHeight - 16)),
        labelStyle.copyWith(
          color: colorScheme.onSurface,
          fontWeight: FontWeight.w800,
        ),
      );
      _paintText(
        canvas,
        priority.name.toUpperCase(),
        Offset(slot.center.dx, baselineY + 8),
        labelStyle.copyWith(
          color: isSelected ? barColor : colorScheme.onSurfaceVariant,
          fontWeight: isSelected ? FontWeight.w800 : FontWeight.w600,
          letterSpacing: 0.4,
        ),
      );
    }
  }

  void _paintText(
    Canvas canvas,
    String text,
    Offset topCenter,
    TextStyle style,
  ) {
    final painter = TextPainter(
      text: TextSpan(text: text, style: style),
      textDirection: TextDirection.ltr,
      maxLines: 1,
    )..layout();
    painter.paint(
      canvas,
      Offset(topCenter.dx - painter.width / 2, topCenter.dy),
    );
  }

  @override
  bool shouldRepaint(_TodoProgressChartPainter oldDelegate) {
    return oldDelegate.selectedPriority != selectedPriority ||
        oldDelegate.colorScheme != colorScheme ||
        oldDelegate.counts != counts;
  }
}
