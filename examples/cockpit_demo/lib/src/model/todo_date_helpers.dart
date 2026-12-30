/// Calendar-day helpers that normalize timestamps to local dates before
/// comparing or formatting, avoiding UTC/local skew and after-17:00
/// `Duration.inDays` truncation bugs.
int todoCalendarDayOffset(DateTime dueAt, {DateTime? now}) {
  final localDue = dueAt.toLocal();
  final localNow = (now ?? DateTime.now()).toLocal();
  final dueDate = DateTime.utc(localDue.year, localDue.month, localDue.day);
  final todayDate = DateTime.utc(localNow.year, localNow.month, localNow.day);
  return dueDate.difference(todayDate).inDays;
}

bool isTodoDueToday(DateTime? dueAt, {DateTime? now}) {
  return dueAt != null && todoCalendarDayOffset(dueAt, now: now) == 0;
}

DateTime todoDuePreset(int dayOffset, {DateTime? now}) {
  final localNow = (now ?? DateTime.now()).toLocal();
  return DateTime(localNow.year, localNow.month, localNow.day + dayOffset, 17);
}

String formatTodoMonthDay(DateTime date, {bool padded = true}) {
  final local = date.toLocal();
  final month = padded
      ? local.month.toString().padLeft(2, '0')
      : '${local.month}';
  final day = padded ? local.day.toString().padLeft(2, '0') : '${local.day}';
  return '$month/$day';
}

({DateTime startUtc, DateTime nextDayUtc}) todoLocalDayBoundsUtc({
  DateTime? now,
}) {
  final localNow = (now ?? DateTime.now()).toLocal();
  final dayStart = DateTime(localNow.year, localNow.month, localNow.day);
  final nextDay = DateTime(localNow.year, localNow.month, localNow.day + 1);
  return (startUtc: dayStart.toUtc(), nextDayUtc: nextDay.toUtc());
}
