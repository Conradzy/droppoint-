import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:flutter/material.dart';

/// Operating window for scheduling deliveries (local time).
const int kStationOpenMinutesFromMidnight = 6 * 60 + 30;
const int kStationCloseMinutesFromMidnight = 21 * 60;

/// Minimum lead time from “now” for a scheduled slot.
const int kStationScheduleMinLeadMinutes = 30;

const String kStationHoursDisplayLabel = '6:30 AM – 9:00 PM';

/// Closed-state primary CTA (Foodpanda-style pre-order accent).
const Color kDpPreOrderAccentColor = Color(0xFFE23744);

bool _isDateOnlyMidnight(DateTime d) =>
    d.hour == 0 && d.minute == 0 && d.second == 0 && d.millisecond == 0;

DateTime _startOfDay(DateTime d) => DateTime(d.year, d.month, d.day);

TimeOfDay? dpParseTwelveHourTimeSlot(String raw) {
  final s = raw.trim();
  if (s.isEmpty) return null;
  final m = RegExp(
    r'^(\d{1,2}):(\d{2})\s*(AM|PM)$',
    caseSensitive: false,
  ).firstMatch(s);
  if (m == null) return null;
  var hour = int.tryParse(m.group(1)!);
  final minute = int.tryParse(m.group(2)!);
  final ap = m.group(3)!.toUpperCase();
  if (hour == null || minute == null || minute > 59 || hour < 1 || hour > 12) {
    return null;
  }
  if (ap == 'PM' && hour != 12) hour += 12;
  if (ap == 'AM' && hour == 12) hour = 0;
  return TimeOfDay(hour: hour, minute: minute);
}

/// Clock-only portion of station hours as [TimeOfDay].
TimeOfDay get dpStationOpeningTime =>
    const TimeOfDay(hour: 6, minute: 30);

TimeOfDay get dpStationClosingTime =>
    const TimeOfDay(hour: 21, minute: 0);

bool dpStationMinutesWithinHours(int minutesFromMidnight) {
  return minutesFromMidnight >= kStationOpenMinutesFromMidnight &&
      minutesFromMidnight <= kStationCloseMinutesFromMidnight;
}

bool dpStationIsOpenAt(DateTime when) {
  final sod = _startOfDay(when);
  final mins = when.difference(sod).inMinutes;
  return dpStationMinutesWithinHours(mins);
}

bool dpStationIsOpenNow([DateTime? now]) =>
    dpStationIsOpenAt(now ?? DateTime.now());

/// Next eligible slot: ≥ [now] + 30 min, within 6:30–21:00, or next opening day.
DateTime dpSuggestedFirstDeliverySlot([DateTime? now]) {
  final clock = now ?? DateTime.now();
  final minLead = clock.add(const Duration(minutes: kStationScheduleMinLeadMinutes));
  var dayCursor = _startOfDay(minLead);

  for (var i = 0; i < 370; i++) {
    final open = dayCursor.add(
      const Duration(minutes: kStationOpenMinutesFromMidnight),
    );
    final close = dayCursor.add(
      const Duration(minutes: kStationCloseMinutesFromMidnight),
    );
    final candidate =
        minLead.isAfter(open) || minLead.isAtSameMomentAs(open) ? minLead : open;
    // Last allowed minute is exactly closing time (e.g. 9:00 PM).
    if (!candidate.isAfter(close)) {
      return candidate;
    }
    dayCursor = dayCursor.add(const Duration(days: 1));
  }
  return minLead;
}

bool dpIsAllowedDeliverySlot(DateTime slot, [DateTime? now]) {
  final clock = now ?? DateTime.now();
  final minStart =
      clock.add(const Duration(minutes: kStationScheduleMinLeadMinutes));
  if (slot.isBefore(minStart)) return false;

  final sod = _startOfDay(slot);
  final mins = slot.difference(sod).inMinutes;
  return dpStationMinutesWithinHours(mins);
}

/// Prefer combined preferred date + time slot; otherwise full `scheduled_at`.
DateTime? dpParseOrderScheduledDateTime(Map<String, dynamic> order) {
  final slotStr = (order['preferred_time_slot'] ??
          order['delivery_time'] ??
          order['deliveryTime'] ??
          '')
      .toString()
      .trim();
  final tod = dpParseTwelveHourTimeSlot(slotStr);

  DateTime? fromTs(dynamic raw) {
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  final pref = fromTs(order['preferred_delivery_date']);
  final sched = fromTs(order['scheduled_at'] ?? order['scheduledAt']);
  final delDate = fromTs(order['delivery_date'] ?? order['deliveryDate']);

  if (tod != null) {
    final base = pref ?? delDate ?? sched;
    if (base != null) {
      final d = DateTime(base.year, base.month, base.day);
      return DateTime(d.year, d.month, d.day, tod.hour, tod.minute);
    }
  }

  if (sched != null) {
    if (!_isDateOnlyMidnight(sched) || tod == null) return sched;
  }

  return sched ?? pref ?? delDate;
}

String dpFormatOrderScheduleDate(Map<String, dynamic> order) {
  final dt = dpParseOrderScheduledDateTime(order);
  if (dt == null) {
    final fallback = order['scheduled_at'] ??
        order['scheduledAt'] ??
        order['delivery_date'] ??
        order['deliveryDate'];
    if (fallback is Timestamp) {
      final d = fallback.toDate();
      return '${_months[d.month - 1]} ${d.day}, ${d.year}';
    }
    return 'Not set';
  }
  return '${_months[dt.month - 1]} ${dt.day}, ${dt.year}';
}

String dpFormatOrderScheduleTime(Map<String, dynamic> order) {
  final dt = dpParseOrderScheduledDateTime(order);
  if (dt != null) {
    final h = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final m = dt.minute.toString().padLeft(2, '0');
    final ap = dt.hour >= 12 ? 'PM' : 'AM';
    return '$h:$m $ap';
  }

  final raw = order['preferred_time_slot'] ??
      order['delivery_time'] ??
      order['deliveryTime'];
  if (raw is String && raw.trim().isNotEmpty) return raw.trim();

  final fallback = order['scheduled_at'] ?? order['scheduledAt'];
  if (fallback is Timestamp) {
    final d = fallback.toDate();
    final h = d.hour % 12 == 0 ? 12 : d.hour % 12;
    final m = d.minute.toString().padLeft(2, '0');
    final ap = d.hour >= 12 ? 'PM' : 'AM';
    return '$h:$m $ap';
  }
  return 'Not set';
}

/// Whether the scheduled delivery falls on [dayLocal]'s calendar date (local TZ).
bool dpOrderScheduledDateIsCalendarDay(
  Map<String, dynamic> order,
  DateTime dayLocal,
) {
  final scheduled = dpParseOrderScheduledDateTime(order);
  if (scheduled != null) {
    return scheduled.year == dayLocal.year &&
        scheduled.month == dayLocal.month &&
        scheduled.day == dayLocal.day;
  }
  DateTime? d;
  final raw = order['preferred_delivery_date'] ??
      order['scheduled_at'] ??
      order['scheduledAt'] ??
      order['delivery_date'] ??
      order['deliveryDate'];
  if (raw is Timestamp) {
    d = raw.toDate();
  } else if (raw is DateTime) {
    d = raw;
  } else if (raw is String) {
    d = DateTime.tryParse(raw);
  }
  if (d == null) return false;
  return d.year == dayLocal.year &&
      d.month == dayLocal.month &&
      d.day == dayLocal.day;
}

bool dpOrderDeliveryStatusIsTerminal(String statusRaw) {
  final s = statusRaw.trim().toLowerCase();
  return s == 'delivered' ||
      s == 'completed' ||
      s == 'returned' ||
      s == 'failed';
}

/// Scheduled window has passed and the job is not in a terminal state.
bool dpOrderIsSchedulePastDue(Map<String, dynamic> order) {
  final status =
      (order['status'] ?? order['transit_status'] ?? '').toString().trim();
  if (dpOrderDeliveryStatusIsTerminal(status)) return false;
  final dt = dpParseOrderScheduledDateTime(order);
  if (dt == null) return false;
  return dt.isBefore(DateTime.now());
}

const _months = [
  'Jan',
  'Feb',
  'Mar',
  'Apr',
  'May',
  'Jun',
  'Jul',
  'Aug',
  'Sep',
  'Oct',
  'Nov',
  'Dec',
];
