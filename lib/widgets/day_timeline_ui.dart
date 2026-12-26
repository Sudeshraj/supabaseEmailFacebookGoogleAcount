// The barber's DAY for the owner and barber appointment screens:
//  - break / leave / end-of-work cards, shown between the appointment cards
//    in the order things will really happen
//  - Start / End / Time / Skip / On time / Extend buttons
//  - preview ("who is affected?") before a change is saved
//  - the list of bookings of earlier days that nobody closed
//
// File: lib/widgets/day_timeline_ui.dart
// Database functions used: get_barber_day_timeline, barber_day_action,
// adjust_queue_on_appointment_end, get_unclosed_appointments,
// close_past_appointment

import 'package:flutter/material.dart';
import 'package:flutter_application_1/theme/app_theme.dart';
import 'package:flutter_application_1/widgets/appointment_ui.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

SupabaseClient get _sb => Supabase.instance.client;

Color _panel(bool dark) => dark ? const Color(0xFF1E1E1E) : Colors.white;
Color _subtle(bool dark) =>
    dark ? const Color(0xFF2A2A2A) : Colors.grey.shade100;
Color _fg(bool dark) => dark ? Colors.white : Colors.black87;
Color _muted(bool dark) => dark ? Colors.white60 : Colors.grey.shade600;

/// An error with a message that is meant to be shown to the user. Public,
/// because appointment_ui.dart shows it too when it comes out of a DayActions
/// call.
class DayError implements Exception {
  final String message;
  DayError(Object? m) : message = m?.toString() ?? '';
  @override
  String toString() => message;
}

/// Only messages meant for the user are shown; anything else (network,
/// parsing...) becomes a generic text instead of raw exception text.
String _errorText(Object e) {
  if (e is DayError) return e.message;
  if (e is PostgrestException) return e.message;
  return 'Something went wrong. Please check your connection and try again.';
}

int _int(dynamic v, [int fallback = 0]) {
  if (v is num) return v.toInt();
  if (v is String) return int.tryParse(v) ?? fallback;
  return fallback;
}

// =====================================================================
// TIME (minutes of the day, salon clock)
// =====================================================================
String apptClock(int minutes) {
  final m = minutes % 1440;
  final h = m ~/ 60;
  final h12 = h % 12 == 0 ? 12 : h % 12;
  final suffix = h >= 12 ? 'PM' : 'AM';
  return '$h12:${(m % 60).toString().padLeft(2, '0')} $suffix';
}

/// 'HH:MM' from the server -> '2:30 PM'
String _clockText(dynamic hhmm) {
  final p = '${hhmm ?? ''}'.split(':');
  if (p.length < 2) return '';
  final h = int.tryParse(p[0]);
  final m = int.tryParse(p[1]);
  if (h == null || m == null) return '${hhmm ?? ''}';
  return apptClock(h * 60 + m);
}

String _hhmm(int minutes) =>
    '${(minutes ~/ 60).toString().padLeft(2, '0')}:${(minutes % 60).toString().padLeft(2, '0')}';

Future<int?> _pickTime(BuildContext context, int initial, String help) async {
  final m = initial.clamp(0, 1439);
  final t = await showTimePicker(
    context: context,
    helpText: help,
    initialTime: TimeOfDay(hour: m ~/ 60, minute: m % 60),
  );
  return t == null ? null : t.hour * 60 + t.minute;
}

// =====================================================================
// MODEL
// =====================================================================
class DayBlock {
  final String type; // 'break' | 'leave'
  final String key;
  final String label;
  final int start, end, originalStart, originalEnd;
  final bool fullDay, fixed;
  final String state; // upcoming | ongoing | done | skipped
  final int? afterAppointmentId;
  final int? waitingId;
  final String waitingNumber, waitingName;
  final List<String> actions;

  DayBlock.from(Map r)
    : type = '${r['type']}',
      key = '${r['key']}',
      label = '${r['label'] ?? ''}',
      start = _int(r['start_min']),
      end = _int(r['end_min']),
      originalStart = _int(r['original_start_min'], _int(r['start_min'])),
      originalEnd = _int(r['original_end_min'], _int(r['end_min'])),
      fullDay = r['full_day'] == true,
      fixed = r['fixed'] == true,
      state = '${r['state'] ?? 'upcoming'}',
      afterAppointmentId = (r['after_appointment_id'] as num?)?.toInt(),
      waitingId = ((r['waiting_for'] as Map?)?['id'] as num?)?.toInt(),
      waitingNumber = '${(r['waiting_for'] as Map?)?['booking_number'] ?? ''}',
      waitingName = '${(r['waiting_for'] as Map?)?['customer_name'] ?? ''}',
      actions = [for (final a in (r['actions'] as List?) ?? const []) '$a'];

  bool get isLeave => type == 'leave';

  String get title {
    final words = label.replaceAll('_', ' ').trim();
    final nice = words.isEmpty
        ? ''
        : words[0].toUpperCase() + words.substring(1);
    if (isLeave) {
      if (nice.isEmpty) return 'Leave';
      return nice.toLowerCase().contains('leave') ? nice : 'Leave • $nice';
    }
    if (nice.isEmpty || nice == 'Custom') return 'Break';
    return '$nice break';
  }
}

class DayTimeline {
  final String barberId;
  final int salonId;
  final String salonName;
  final String date; // yyyy-MM-dd
  final bool isToday, isPast;
  final int nowMin;
  final String workStatus;
  final int? workStart, workEnd, salonClose;
  final bool canExtend;

  /// the server rows in the order things will happen
  final List<Map> items;

  DayTimeline.from(
    Map r, {
    required this.barberId,
    required this.salonId,
    required this.salonName,
  }) : date = '${r['date']}',
       isToday = r['is_today'] == true,
       isPast = r['is_past'] == true,
       nowMin = _int(r['now_min']),
       workStatus = '${(r['work'] as Map?)?['status'] ?? ''}',
       workStart = ((r['work'] as Map?)?['start_min'] as num?)?.toInt(),
       workEnd = ((r['work'] as Map?)?['end_min'] as num?)?.toInt(),
       salonClose = ((r['work'] as Map?)?['salon_close_min'] as num?)?.toInt(),
       canExtend = (r['work'] as Map?)?['can_extend'] == true,
       items = [
         for (final i in (r['items'] is List ? r['items'] as List : const []))
           if (i is Map) i,
       ];

  /// null = could not be loaded (the appointment list still works)
  static Future<DayTimeline?> load({
    required String barberId,
    required int salonId,
    required String date,
    String salonName = '',
  }) async {
    try {
      final r = await _sb.rpc(
        'get_barber_day_timeline',
        params: {
          'p_barber_id': barberId,
          'p_salon_id': salonId,
          'p_date': date,
        },
      );
      if (r is! Map || r['success'] != true) return null;
      return DayTimeline.from(
        r,
        barberId: barberId,
        salonId: salonId,
        salonName: salonName,
      );
    } catch (e) {
      debugPrint('day timeline: $e');
      return null;
    }
  }

  /// Adds "no time left" / "after work end" to the appointment maps.
  void markAppointments(List<Appt> list) {
    final rows = <int, Map>{
      for (final i in items)
        if (i['type'] == 'appointment') _int(i['id']): i,
    };
    for (final a in list) {
      final r = rows[(a['id'] as num?)?.toInt()];
      if (r == null) continue;
      a['no_time'] = r['no_time'] == true;
      a['after_close'] = r['after_close'] == true;
    }
  }
}

// =====================================================================
// MERGE: appointment cards + block cards + work-end card, in real order
//   tab 0 = Pending (finished breaks are hidden), tab 4 = All.
//   The other tabs show appointments only.
// =====================================================================
bool isDayEntry(Appt a) => a['_day'] != null;

List<Appt> buildDayEntries(List<Appt> shown, List<DayTimeline> days, int tab) {
  if (days.isEmpty || (tab != 0 && tab != 4)) return shown;

  final order = <int, (int, int)>{}; // appointment id -> (minute, rank)
  final rows = <(int, int, Appt)>[];

  for (final d in days) {
    for (var i = 0; i < d.items.length; i++) {
      final item = d.items[i];
      if (item['type'] == 'appointment') {
        order[_int(item['id'])] = (_int(item['start_min']), i);
        continue;
      }
      final block = DayBlock.from(item);
      if (tab == 0 && block.state == 'done') continue;
      // no break cards on a day the barber does not work
      if (!block.isLeave && d.workStatus != 'OK') continue;
      rows.add((block.start, i, <String, dynamic>{'_day': d, '_block': block}));
    }
    if (!d.isPast && d.workStatus == 'OK' && d.workEnd != null) {
      // before a customer who starts exactly at (or after) the end of work
      rows.add((d.workEnd!, -1, <String, dynamic>{'_day': d}));
    }
  }

  for (final a in shown) {
    final o = order[(a['id'] as num?)?.toInt()];
    rows.add(
      o != null ? (o.$1, o.$2, a) : (_int(a['start_min'], 9999), 1 << 20, a),
    );
  }

  rows.sort(
    (x, y) => x.$1 != y.$1 ? x.$1.compareTo(y.$1) : x.$2.compareTo(y.$2),
  );
  return [for (final r in rows) r.$3];
}

// =====================================================================
// ACTIONS
// =====================================================================
class DayActions {
  static Future<bool> _guarded(
    BuildContext c,
    Future<bool> Function()? guard,
  ) async {
    if (guard == null) return true;
    final ok = await guard();
    if (!c.mounted) return false;
    if (!ok) {
      ApptActions.snack(c, 'Your employee account is not active.', Colors.red);
      return false;
    }
    return true;
  }

  /// A button on a break / leave card.
  static Future<bool> block(
    BuildContext context,
    DayTimeline day,
    DayBlock b,
    String action, {
    required bool isDark,
    Future<bool> Function()? guard,
  }) async {
    if (!await _guarded(context, guard)) return false;
    if (!context.mounted) return false;

    int? start, end;
    if (action == 'set') {
      final range = await pickRange(context, b, isDark: isDark);
      if (range == null || !context.mounted) return false;
      (start, end) = range;
    }

    return change(
      context,
      barberId: day.barberId,
      salonId: day.salonId,
      date: day.date,
      key: b.key,
      action: action,
      start: start,
      end: end,
      isDark: isDark,
    );
  }

  /// "Work longer today" (only to take more bookings, up to the salon close).
  static Future<bool> extend(
    BuildContext context,
    DayTimeline day, {
    required bool isDark,
    Future<bool> Function()? guard,
  }) async {
    if (!await _guarded(context, guard)) return false;
    if (!context.mounted) return false;
    final from = day.workEnd ?? 0;
    final to = await _pickTime(
      context,
      day.salonClose ?? (from + 60),
      'WORK UNTIL (business closes ${apptClock(day.salonClose ?? from)})',
    );
    if (to == null || !context.mounted) return false;
    return change(
      context,
      barberId: day.barberId,
      salonId: day.salonId,
      date: day.date,
      key: 'work',
      action: 'extend',
      end: to,
      isDark: isDark,
    );
  }

  /// Sends ONE change: preview first, ask what has to be asked, then save.
  /// true = something changed (reload the screen).
  static Future<bool> change(
    BuildContext context, {
    required String barberId,
    required int salonId,
    required String date,
    required String key,
    required String action,
    int? start,
    int? end,
    required bool isDark,
  }) async {
    var changed = false;
    Future<Map> call(bool dryRun, [bool? tellEarlier]) async {
      final r = await _sb.rpc(
        'barber_day_action',
        params: {
          'p_barber_id': barberId,
          'p_salon_id': salonId,
          'p_date': date,
          'p_key': key,
          'p_action': action,
          'p_start': start == null ? null : _hhmm(start),
          'p_end': end == null ? null : _hhmm(end),
          'p_dry_run': dryRun,
          'p_tell_earlier': tellEarlier,
        },
      );
      return r as Map;
    }

    try {
      var preview = await call(true);

      // somebody is still in the chair: finish that one first
      if (preview['needs_end_appointment'] == true) {
        if (!context.mounted) return false;
        final ended = await endRunning(
          context,
          id: _int(preview['busy_appointment_id']),
          number: '${preview['busy_booking_number']}',
          isDark: isDark,
        );
        if (!ended) return false;
        changed = true;
        preview = await call(true);
      }
      if (preview['success'] != true) {
        throw DayError(preview['message'] ?? 'This change is not possible');
      }

      final affected = [
        for (final a in (preview['affected'] as List?) ?? const []) a as Map,
      ];
      final later = [
        for (final a in affected)
          if (a['later'] == true || a['no_time'] == true) a,
      ];
      final earlier = [
        for (final a in affected)
          if (a['later'] != true && a['no_time'] != true) a,
      ];

      if (later.isNotEmpty) {
        if (!context.mounted) return changed;
        final ok = await _confirmLater(context, later, isDark);
        if (!ok) return changed;
      }

      bool? tell;
      if (earlier.isNotEmpty) {
        if (!context.mounted) return changed;
        tell = await _askEarlier(context, earlier, isDark);
        if (tell == null) return changed;
      }

      // one tap on Start / End / Skip / On time with nobody affected:
      // still ask once, like the appointment buttons do
      if (later.isEmpty &&
          earlier.isEmpty &&
          action != 'set' &&
          action != 'extend') {
        if (!context.mounted) return changed;
        final what = switch (action) {
          'start' => 'Start it now?',
          'end' => 'End it now?',
          'skip' => 'Skip this break?',
          _ => 'Go back to the planned time?',
        };
        final ok = await ApptActions.confirm(
          context,
          isDark: isDark,
          icon: Icons.help_outline,
          color: AppTheme.primary,
          title: what,
          message: 'No customer times change.',
          confirmLabel: 'YES',
        );
        if (!ok) return changed;
      }

      final done = await call(false, tell);
      if (done['success'] != true) {
        throw DayError(done['message'] ?? 'Could not save the change');
      }
      if (context.mounted) {
        ApptActions.snack(
          context,
          action == 'extend' ? '✅ ${done['message']}' : '✅ Saved',
          Colors.green,
        );
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        ApptActions.snack(context, _errorText(e), Colors.red);
      }
      return changed;
    }
  }

  /// "Appointment #X is still running. End it now?"
  static Future<bool> endRunning(
    BuildContext context, {
    required int id,
    required String number,
    required bool isDark,
  }) async {
    final ok = await ApptActions.confirm(
      context,
      isDark: isDark,
      icon: Icons.stop_circle,
      color: Colors.orange.shade800,
      title: 'End the running appointment?',
      message:
          'Appointment #$number is still running. End it now and continue?',
      note: 'If it is not paid yet it moves to PENDING PAYMENT.',
      confirmLabel: 'END IT',
    );
    if (!ok || !context.mounted) return false;
    final when = await askEndTime(context, id: id, isDark: isDark);
    if (when == null) return false;
    try {
      final res = await _sb.rpc(
        'adjust_queue_on_appointment_end',
        params: {
          'p_appointment_id': id,
          'p_actual_end_time': when.endUtc, // null = the server clock
          'p_customer_decision': null,
        },
      );
      if (res['success'] != true) {
        throw DayError(res['message'] ?? 'Failed to complete appointment');
      }
      return true;
    } catch (e) {
      if (context.mounted) {
        ApptActions.snack(context, _errorText(e), Colors.red);
      }
      return false;
    }
  }

  // ---------------- late END ----------------
  /// END pressed this long after the expected end -> ask when it ended
  static const _lateEndMinutes = 15;

  /// Asked before an appointment is ended. Normally returns at once with
  /// endUtc = null ("now", the server clock). Pressed long after the expected
  /// end: the user says when it really ended. null = cancelled.
  static Future<({String? endUtc})?> askEndTime(
    BuildContext context, {
    required int id,
    required bool isDark,
  }) async {
    DateTime? started, expected;
    try {
      final r = await _sb
          .from('appointments')
          .select(
            'status, start_time, end_time, actual_start_time, estimated_end_time',
          )
          .eq('id', id)
          .maybeSingle();
      if (r == null || r['status'] != 'in_progress') return (endUtc: null);
      started = DateTime.tryParse('${r['actual_start_time'] ?? ''}')?.toUtc();
      expected = DateTime.tryParse('${r['estimated_end_time'] ?? ''}')?.toUtc();
      if (expected == null && started != null) {
        int minutes(dynamic t) {
          final p = '$t'.split(':');
          return p.length < 2 ? 0 : int.parse(p[0]) * 60 + int.parse(p[1]);
        }

        final length =
            (minutes(r['end_time']) - minutes(r['start_time']) + 1440) % 1440;
        expected = started.add(Duration(minutes: length == 0 ? 30 : length));
      }
    } catch (e) {
      debugPrint('late end check: $e'); // end it "now", as before
    }
    if (started == null || expected == null) return (endUtc: null);

    final now = DateTime.now().toUtc();
    final over = now.difference(expected).inMinutes;
    if (over < _lateEndMinutes) return (endUtc: null);
    if (!context.mounted) return null;

    final running = now.difference(started).inMinutes;
    var other = '';
    return showDialog<({String? endUtc})>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          void done(String? end) => Navigator.pop(ctx, (endUtc: end));
          String ago(int m) =>
              now.subtract(Duration(minutes: m)).toIso8601String();
          Widget option(
            String title,
            String sub,
            IconData icon,
            VoidCallback f,
          ) => ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(icon, color: AppTheme.primary),
            title: Text(
              title,
              style: TextStyle(fontWeight: FontWeight.w600, color: _fg(isDark)),
            ),
            subtitle: sub.isEmpty
                ? null
                : Text(
                    sub,
                    style: TextStyle(fontSize: 12, color: _muted(isDark)),
                  ),
            onTap: f,
          );
          final m = int.tryParse(other) ?? -1;
          final otherOk = m >= 0 && m <= running;

          return AlertDialog(
            backgroundColor: _panel(isDark),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              'When did it end?',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: _fg(isDark),
              ),
            ),
            content: SizedBox(
              width: 380,
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'It was expected to end $over minutes ago. A wrong time moves the next customers and breaks.',
                      style: TextStyle(
                        color: isDark ? Colors.white70 : Colors.black87,
                      ),
                    ),
                    const SizedBox(height: 8),
                    option(
                      'Just now',
                      '',
                      Icons.play_arrow_rounded,
                      () => done(null),
                    ),
                    option(
                      'On time',
                      'About $over minutes ago',
                      Icons.check_circle_outline,
                      () => done(expected!.toIso8601String()),
                    ),
                    for (final x in const [15, 30, 60])
                      if (x < over)
                        option(
                          '$x minutes ago',
                          '',
                          Icons.history,
                          () => done(ago(x)),
                        ),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            keyboardType: TextInputType.number,
                            style: TextStyle(color: _fg(isDark)),
                            decoration: InputDecoration(
                              labelText: 'Other: minutes ago',
                              errorText: other.isNotEmpty && !otherOk
                                  ? '0 - $running'
                                  : null,
                            ),
                            onChanged: (v) => setD(() => other = v.trim()),
                          ),
                        ),
                        const SizedBox(width: 8),
                        TextButton(
                          onPressed: otherOk ? () => done(ago(m)) : null,
                          child: const Text('USE'),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('CANCEL'),
              ),
            ],
          );
        },
      ),
    );
  }

  // ---------------- earlier customers not started ----------------
  /// [customers] come from adjust_on_appointment_start. Returns the answers
  /// [{'key': 'a:12', 'action': 'next'|'later'|'no_show'}] or null.
  static Future<List<Map<String, String>>?> askEarlierCustomers(
    BuildContext context, {
    required List customers,
    required bool isDark,
  }) {
    final rows = [for (final c in customers) c as Map];
    final answers = <String, String>{
      for (final c in rows) '${c['key']}': 'later',
    };
    const help = {
      'next': 'Is here: keeps the place, served right after this customer.',
      'later': 'Not here yet: others go first, served after arriving.',
      'no_show': 'Not coming: the booking is closed.',
    };

    return showDialog<List<Map<String, String>>>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          backgroundColor: _panel(isDark),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            'Earlier customers not started',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: _fg(isDark),
            ),
          ),
          content: SizedBox(
            width: 420,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  for (final c in rows)
                    Container(
                      width: double.infinity,
                      margin: const EdgeInsets.only(bottom: 8),
                      padding: const EdgeInsets.all(10),
                      decoration: BoxDecoration(
                        color: _subtle(isDark),
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            '${c['customer_name']}  •  #${c['booking_number']}',
                            style: TextStyle(
                              fontWeight: FontWeight.w600,
                              color: _fg(isDark),
                            ),
                          ),
                          Text(
                            'Booked ${_clockText(c['booked'])}',
                            style: TextStyle(
                              fontSize: 12,
                              color: _muted(isDark),
                            ),
                          ),
                          const SizedBox(height: 6),
                          Wrap(
                            spacing: 8,
                            runSpacing: 6,
                            children: [
                              for (final o in const [
                                ('next', 'NEXT'),
                                ('later', 'LATER'),
                                ('no_show', 'NO-SHOW'),
                              ])
                                ChoiceChip(
                                  label: Text(o.$2),
                                  selected: answers['${c['key']}'] == o.$1,
                                  onSelected: (_) =>
                                      setD(() => answers['${c['key']}'] = o.$1),
                                ),
                            ],
                          ),
                          const SizedBox(height: 4),
                          Text(
                            help[answers['${c['key']}']]!,
                            style: TextStyle(
                              fontSize: 12,
                              color: _muted(isDark),
                            ),
                          ),
                        ],
                      ),
                    ),
                ],
              ),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('CANCEL'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, [
                for (final e in answers.entries)
                  {'key': e.key, 'action': e.value},
              ]),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('START'),
            ),
          ],
        ),
      ),
    );
  }

  // ---------------- a break waiting for a removed customer ----------------
  /// Before a staff no-show / cancel. A break that is waiting for this
  /// customer starts by itself (full length) once the customer is removed. If
  /// the barber already took it, it is skipped first so it is not given twice.
  /// null = cancelled, true = something was saved, false = nothing to do.
  static Future<bool?> settleWaitingBreaks(
    BuildContext context,
    Appt apt, {
    required bool isDark,
  }) async {
    if (apt['is_today'] == false) return false;
    final barberId = apt['barber_id'] as String?;
    final salonId = (apt['salon_id'] as num?)?.toInt();
    final id = (apt['id'] as num?)?.toInt();
    if (barberId == null || salonId == null || id == null) return false;

    final day = await DayTimeline.load(
      barberId: barberId,
      salonId: salonId,
      date: '${apt['appointment_date']}',
    );
    if (day == null || !day.isToday) return false;

    var changed = false;
    for (final item in day.items) {
      if (item['type'] != 'break') continue;
      final b = DayBlock.from(item);
      if (b.waitingId != id) continue;
      if (!context.mounted) return null;
      final taken = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (ctx) => AlertDialog(
          backgroundColor: _panel(isDark),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          title: Text(
            '${b.title} was waiting',
            style: TextStyle(
              fontSize: 18,
              fontWeight: FontWeight.bold,
              color: _fg(isDark),
            ),
          ),
          content: Text(
            'The ${b.title.toLowerCase()} was waiting for this customer. Take it now (full time), or was it already taken?',
            style: TextStyle(color: isDark ? Colors.white70 : Colors.black87),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('CANCEL'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('ALREADY TAKEN'),
            ),
            ElevatedButton(
              onPressed: () => Navigator.pop(ctx, false),
              style: ElevatedButton.styleFrom(
                backgroundColor: AppTheme.primary,
                foregroundColor: Colors.white,
              ),
              child: const Text('TAKE IT NOW'),
            ),
          ],
        ),
      );
      if (taken == null) return changed ? true : null;
      if (!taken) continue; // the database starts it
      final r = await _sb.rpc(
        'barber_day_action',
        params: {
          'p_barber_id': barberId,
          'p_salon_id': salonId,
          'p_date': day.date,
          'p_key': b.key,
          'p_action': 'skip',
          'p_start': null,
          'p_end': null,
          'p_dry_run': false,
          'p_tell_earlier': false,
        },
      );
      if (r['success'] != true) {
        throw DayError(r['message'] ?? 'Could not skip the break');
      }
      changed = true;
    }
    return changed;
  }

  // ---------------- dialogs ----------------
  static Widget _affectedRow(Map a, bool isDark) {
    final noTime = a['no_time'] == true;
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(bottom: 6),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: _subtle(isDark),
        borderRadius: BorderRadius.circular(10),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${a['customer_name']}  •  #${a['booking_number']}',
            style: TextStyle(fontWeight: FontWeight.w600, color: _fg(isDark)),
          ),
          const SizedBox(height: 2),
          Text(
            noTime
                ? 'No time left on this day (booked ${_clockText(a['booked'])})'
                : '${_clockText(a['was'])}  →  ${_clockText(a['now'])}   (booked ${_clockText(a['booked'])})',
            style: TextStyle(
              fontSize: 12,
              color: noTime ? Colors.red : _muted(isDark),
            ),
          ),
          if (!noTime && a['after_close'] == true)
            const Text(
              'Ends after the work time',
              style: TextStyle(fontSize: 12, color: Colors.deepOrange),
            ),
        ],
      ),
    );
  }

  static AlertDialog _listDialog(
    bool isDark, {
    required String title,
    required String message,
    required List<Map> rows,
    required List<Widget> actions,
  }) {
    return AlertDialog(
      backgroundColor: _panel(isDark),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
      title: Text(
        title,
        style: TextStyle(
          fontSize: 18,
          fontWeight: FontWeight.bold,
          color: _fg(isDark),
        ),
      ),
      content: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 420),
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                message,
                style: TextStyle(
                  color: isDark ? Colors.white70 : Colors.black87,
                ),
              ),
              const SizedBox(height: 12),
              for (final a in rows) _affectedRow(a, isDark),
            ],
          ),
        ),
      ),
      actions: actions,
    );
  }

  static Future<bool> _confirmLater(
    BuildContext context,
    List<Map> rows,
    bool isDark,
  ) async {
    final r = await showDialog<bool>(
      context: context,
      builder: (ctx) => _listDialog(
        isDark,
        title: 'These customers will wait',
        message:
            '${rows.length} customer(s) get a later time. Their booked time does not change. They are notified.',
        rows: rows,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('CANCEL'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: Colors.orange.shade800,
              foregroundColor: Colors.white,
            ),
            child: const Text('CONFIRM'),
          ),
        ],
      ),
    );
    return r == true;
  }

  /// true = tell them, false = keep the told time, null = cancel everything
  static Future<bool?> _askEarlier(
    BuildContext context,
    List<Map> rows,
    bool isDark,
  ) {
    return showDialog<bool>(
      context: context,
      builder: (ctx) => _listDialog(
        isDark,
        title: 'Tell them the new time?',
        message:
            '${rows.length} customer(s) could come earlier (never before the booked time). If you keep the old time you can still start early when they are here.',
        rows: rows,
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CANCEL'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('NO, KEEP OLD TIME'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(ctx, true),
            style: ElevatedButton.styleFrom(
              backgroundColor: AppTheme.primary,
              foregroundColor: Colors.white,
            ),
            child: const Text('YES, TELL THEM'),
          ),
        ],
      ),
    );
  }

  /// Start and end time of a break / leave.
  static Future<(int, int)?> pickRange(
    BuildContext context,
    DayBlock b, {
    required bool isDark,
  }) {
    var start = b.start;
    // a leave that was fully used by a customer has no length any more
    var end = b.end > b.start ? b.end : b.originalEnd;
    final length = b.originalEnd - b.originalStart;

    return showDialog<(int, int)>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) {
          Widget row(String label, int value, ValueChanged<int> onPicked) {
            return ListTile(
              contentPadding: EdgeInsets.zero,
              leading: Icon(Icons.access_time, color: AppTheme.primary),
              title: Text(
                label,
                style: TextStyle(fontSize: 13, color: _muted(isDark)),
              ),
              subtitle: Text(
                apptClock(value),
                style: TextStyle(
                  fontSize: 18,
                  fontWeight: FontWeight.bold,
                  color: _fg(isDark),
                ),
              ),
              trailing: const Icon(Icons.edit, size: 18),
              onTap: () async {
                final t = await _pickTime(ctx, value, label.toUpperCase());
                if (t != null && ctx.mounted) setD(() => onPicked(t));
              },
            );
          }

          final valid = end > start;
          return AlertDialog(
            backgroundColor: _panel(isDark),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(20),
            ),
            title: Text(
              'Set time • ${b.title}',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.bold,
                color: _fg(isDark),
              ),
            ),
            content: SizedBox(
              width: 360,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  row('Start', start, (t) {
                    start = t;
                    // a break keeps its length unless the end is changed too
                    if (!b.isLeave && length > 0) {
                      end = (t + length).clamp(0, 1439);
                    }
                  }),
                  row('End', end, (t) => end = t),
                  if (!valid)
                    const Text(
                      'The end time must be after the start time',
                      style: TextStyle(fontSize: 12, color: Colors.red),
                    ),
                  const SizedBox(height: 4),
                  Text(
                    'Only for ${b.isLeave ? 'this leave' : 'this day'}. Booked times never change.',
                    style: TextStyle(fontSize: 12, color: _muted(isDark)),
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('CANCEL'),
              ),
              ElevatedButton(
                onPressed: valid
                    ? () => Navigator.pop(ctx, (start, end))
                    : null,
                style: ElevatedButton.styleFrom(
                  backgroundColor: AppTheme.primary,
                  foregroundColor: Colors.white,
                ),
                child: const Text('NEXT'),
              ),
            ],
          );
        },
      ),
    );
  }

  /// Asked when a customer is started and a break / leave is in the way.
  /// [block] and [choices] come from adjust_on_appointment_start.
  /// Returns {'action': ..., 'start': 'HH:MM', 'end': 'HH:MM'} or null.
  static Future<Map<String, String>?> askStartChoice(
    BuildContext context, {
    required Map block,
    required List choices,
    required bool isDark,
  }) async {
    final b = DayBlock.from(block);
    final isLeave = b.isLeave;

    (String, String, IconData) info(String c) {
      switch (c) {
        case 'after':
          return (
            isLeave
                ? 'Customer first, then leave'
                : 'Break after this customer',
            isLeave
                ? 'The leave starts when you finish. It still ends at the same time.'
                : 'The break starts when you finish this customer.',
            Icons.skip_next,
          );
        case 'now':
          return (
            'Take the break now',
            'The customer is not started; they wait until the break ends.',
            Icons.free_breakfast,
          );
        case 'set':
          return (
            'Set another time',
            'Choose the start and end yourself.',
            Icons.edit_calendar,
          );
        case 'skip':
          return (
            'Skip this break',
            'No break at this time today.',
            Icons.block,
          );
        default:
          return (
            isLeave ? 'The leave is finished' : 'The break is finished',
            'End it now and start the customer.',
            Icons.check_circle_outline,
          );
      }
    }

    final picked = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: _panel(isDark),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
        title: Text(
          '${b.title}: ${apptClock(b.start)} - ${apptClock(b.end)}',
          style: TextStyle(
            fontSize: 17,
            fontWeight: FontWeight.bold,
            color: _fg(isDark),
          ),
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 420),
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  'This customer runs into ${isLeave ? 'the leave' : 'the break'}. What should happen?',
                  style: TextStyle(
                    color: isDark ? Colors.white70 : Colors.black87,
                  ),
                ),
                const SizedBox(height: 8),
                for (final c in choices)
                  ListTile(
                    contentPadding: EdgeInsets.zero,
                    leading: Icon(info('$c').$3, color: AppTheme.primary),
                    title: Text(
                      info('$c').$1,
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: _fg(isDark),
                      ),
                    ),
                    subtitle: Text(
                      info('$c').$2,
                      style: TextStyle(fontSize: 12, color: _muted(isDark)),
                    ),
                    onTap: () => Navigator.pop(ctx, '$c'),
                  ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('CANCEL'),
          ),
        ],
      ),
    );
    if (picked == null || !context.mounted) return null;

    if (picked != 'set') return {'action': picked};

    final range = await pickRange(context, b, isDark: isDark);
    if (range == null) return null;
    return {'action': 'set', 'start': _hhmm(range.$1), 'end': _hhmm(range.$2)};
  }
}

// =====================================================================
// BREAK / LEAVE CARD (no queue number)
// =====================================================================
class DayBlockCard extends StatelessWidget {
  final DayTimeline day;
  final DayBlock block;
  final bool isDark;
  final bool busy;
  final bool showSalon;

  /// booking number of an appointment id (for "after #...")
  final String? Function(int id) bookingNumber;
  final void Function(String action) onAction;
  final void Function(int appointmentId) onNoShow;

  const DayBlockCard({
    super.key,
    required this.day,
    required this.block,
    required this.isDark,
    required this.busy,
    required this.showSalon,
    required this.bookingNumber,
    required this.onAction,
    required this.onNoShow,
  });

  @override
  Widget build(BuildContext context) {
    final b = block;
    final base = b.isLeave ? Colors.purple : Colors.teal;
    final dim = b.state == 'done' || b.state == 'skipped';
    final color = dim ? Colors.grey : base;

    final (stateText, stateColor) = switch (b.state) {
      'ongoing' => ('NOW', Colors.green),
      'done' => ('DONE', Colors.grey),
      'skipped' => ('SKIPPED', Colors.grey),
      _ =>
        b.waitingId != null
            ? ('WAITING', Colors.orange)
            : ('UPCOMING', Colors.blue),
    };

    final usedUp = b.isLeave && !b.fullDay && b.end <= b.start;
    final timeText = b.fullDay
        ? 'Whole day'
        : usedUp
        ? 'Used by an appointment'
        : '${apptClock(b.start)} - ${apptClock(b.end)}';
    final moved =
        !b.fullDay &&
        b.state != 'skipped' &&
        (b.start != b.originalStart || b.end != b.originalEnd);
    final after = b.afterAppointmentId == null
        ? null
        : bookingNumber(b.afterAppointmentId!);

    return Card(
      margin: EdgeInsets.zero,
      color: Color.alphaBlend(
        color.withValues(alpha: isDark ? 0.14 : 0.07),
        _panel(isDark),
      ),
      elevation: 1,
      clipBehavior: Clip.antiAlias,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.6), width: 1.4),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(
                  b.isLeave ? Icons.beach_access : Icons.free_breakfast,
                  color: color,
                ),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    b.title,
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: _fg(isDark),
                    ),
                  ),
                ),
                ApptChip(stateText, stateColor),
              ],
            ),
            const SizedBox(height: 8),
            Text(
              timeText,
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w700,
                color: _fg(isDark),
                decoration: b.state == 'skipped'
                    ? TextDecoration.lineThrough
                    : null,
              ),
            ),
            if (moved)
              _note(
                'Planned: ${apptClock(b.originalStart)} - ${apptClock(b.originalEnd)}',
              ),
            if (b.fixed && b.state != 'skipped') _note('Time set for today'),
            if (after != null) _note('After appointment #$after'),
            if (showSalon && day.salonName.isNotEmpty) _note(day.salonName),

            // the time has come but the customer before it has not started
            if (b.waitingId != null) _waiting(),

            if (b.actions.isNotEmpty) ...[
              const SizedBox(height: 12),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [for (final a in b.actions) _button(a)],
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _note(String t) => Padding(
    padding: const EdgeInsets.only(top: 3),
    child: Text(t, style: TextStyle(fontSize: 12, color: _muted(isDark))),
  );

  Widget _waiting() {
    final what = block.isLeave ? 'leave' : 'break';
    return Container(
      width: double.infinity,
      margin: const EdgeInsets.only(top: 10),
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.orange.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: Colors.orange.withValues(alpha: 0.5)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            '${block.waitingName} (#${block.waitingNumber}) has not started yet. The $what is waiting — if you wait, do nothing.',
            style: TextStyle(fontSize: 12, color: _fg(isDark)),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              if (block.actions.contains('start'))
                _small(
                  'TAKE ${what.toUpperCase()} NOW',
                  Icons.play_arrow,
                  Colors.orange.shade800,
                  () => onAction('start'),
                ),
              _small(
                'NO-SHOW',
                Icons.person_off_outlined,
                Colors.deepOrange,
                () => onNoShow(block.waitingId!),
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _button(String a) {
    final (label, icon, color) = switch (a) {
      'start' => ('START', Icons.play_arrow_rounded, Colors.green.shade600),
      'end' => ('END', Icons.stop_circle_outlined, Colors.orange.shade800),
      'set' => ('TIME', Icons.edit_calendar, AppTheme.primary),
      'skip' => ('SKIP', Icons.block, Colors.red),
      'on_time' => ('ON TIME', Icons.restore, Colors.blue),
      _ => (a.toUpperCase(), Icons.touch_app, AppTheme.primary),
    };
    return _small(label, icon, color, () => onAction(a));
  }

  Widget _small(String label, IconData icon, Color color, VoidCallback f) =>
      OutlinedButton.icon(
        onPressed: busy ? null : f,
        icon: Icon(icon, size: 17),
        label: Text(
          label,
          style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
        ),
        style: OutlinedButton.styleFrom(
          foregroundColor: color,
          side: BorderSide(color: color, width: 1.3),
          padding: const EdgeInsets.symmetric(horizontal: 10),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(10),
          ),
        ),
      );
}

// =====================================================================
// END OF WORK CARD
// =====================================================================
class DayWorkCard extends StatelessWidget {
  final DayTimeline day;
  final bool isDark;
  final bool busy;
  final bool showSalon;
  final VoidCallback onExtend;

  const DayWorkCard({
    super.key,
    required this.day,
    required this.isDark,
    required this.busy,
    required this.showSalon,
    required this.onExtend,
  });

  @override
  Widget build(BuildContext context) {
    final end = day.workEnd ?? 0;
    final over = day.items
        .where((i) => i['type'] == 'appointment' && i['after_close'] == true)
        .length;
    final color = over > 0 ? Colors.deepOrange : Colors.blueGrey;

    return Card(
      margin: EdgeInsets.zero,
      color: Color.alphaBlend(
        color.withValues(alpha: isDark ? 0.14 : 0.07),
        _panel(isDark),
      ),
      elevation: 1,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(color: color.withValues(alpha: 0.6), width: 1.4),
      ),
      child: Padding(
        padding: const EdgeInsets.all(14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Icon(Icons.nightlight_round, color: color),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Work ends ${apptClock(end)}',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.bold,
                      color: _fg(isDark),
                    ),
                  ),
                ),
              ],
            ),
            if (over > 0)
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  '$over appointment(s) will end after this time.',
                  style: const TextStyle(
                    fontSize: 12,
                    color: Colors.deepOrange,
                  ),
                ),
              ),
            if (day.salonClose != null)
              Padding(
                padding: const EdgeInsets.only(top: 3),
                child: Text(
                  'Business closes ${apptClock(day.salonClose!)}',
                  style: TextStyle(fontSize: 12, color: _muted(isDark)),
                ),
              ),
            if (showSalon && day.salonName.isNotEmpty)
              Text(
                day.salonName,
                style: TextStyle(fontSize: 12, color: _muted(isDark)),
              ),
            if (day.canExtend) ...[
              const SizedBox(height: 10),
              OutlinedButton.icon(
                onPressed: busy ? null : onExtend,
                icon: const Icon(Icons.more_time, size: 17),
                label: const Text(
                  'EXTEND (more bookings)',
                  style: TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
                ),
                style: OutlinedButton.styleFrom(
                  foregroundColor: AppTheme.primary,
                  side: BorderSide(color: AppTheme.primary, width: 1.3),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

// =====================================================================
// BOOKINGS OF EARLIER DAYS THAT NOBODY CLOSED
// =====================================================================
Future<List<Map>> loadUnclosedAppointments({
  int? salonId,
  String? barberId,
}) async {
  try {
    final r = await _sb.rpc(
      'get_unclosed_appointments',
      params: {'p_salon_id': salonId, 'p_barber_id': barberId},
    );
    return [for (final a in r as List) a as Map];
  } catch (e) {
    debugPrint('unclosed appointments: $e');
    return const [];
  }
}

class UnclosedBanner extends StatelessWidget {
  final int count;
  final bool isDark;
  final VoidCallback onTap;
  const UnclosedBanner({
    super.key,
    required this.count,
    required this.isDark,
    required this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Colors.orange.withValues(alpha: isDark ? 0.18 : 0.12),
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(12),
          child: Row(
            children: [
              Icon(Icons.assignment_late, color: Colors.orange.shade800),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  '$count booking(s) from earlier days are not closed',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: _fg(isDark),
                  ),
                ),
              ),
              Text(
                'CLOSE',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: Colors.orange.shade800,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

/// true = at least one booking was closed (reload the screen)
Future<bool> showUnclosedSheet(
  BuildContext context, {
  required List<Map> items,
  required bool isDark,
  Future<bool> Function()? guard,
}) async {
  var changed = false;
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: Colors.transparent,
    constraints: const BoxConstraints(maxWidth: 640),
    builder: (_) => _UnclosedSheet(
      items: items,
      isDark: isDark,
      guard: guard,
      onChanged: () => changed = true,
    ),
  );
  return changed;
}

class _UnclosedSheet extends StatefulWidget {
  final List<Map> items;
  final bool isDark;
  final Future<bool> Function()? guard;
  final VoidCallback onChanged;
  const _UnclosedSheet({
    required this.items,
    required this.isDark,
    required this.guard,
    required this.onChanged,
  });

  @override
  State<_UnclosedSheet> createState() => _UnclosedSheetState();
}

class _UnclosedSheetState extends State<_UnclosedSheet> {
  late final List<Map> _items = List<Map>.from(widget.items);
  bool _busy = false;
  String? _error;

  Future<void> _close(Map a, String action) async {
    if (_busy) return;
    final d = widget.isDark;
    if (!await DayActions._guarded(context, widget.guard)) return;
    if (!mounted) return;

    final label = switch (action) {
      'completed' => 'Completed',
      'no_show' => 'No-show',
      _ => 'Cancelled',
    };
    final ok = await ApptActions.confirm(
      context,
      isDark: d,
      icon: Icons.assignment_turned_in,
      color: action == 'completed' ? Colors.green : Colors.deepOrange,
      title: 'Close as $label?',
      message:
          '${a['customer_name']} • #${a['booking_number']} • ${a['appointment_date']}',
      confirmLabel: label.toUpperCase(),
    );
    if (!ok || !mounted) return;

    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final res = await _sb.rpc(
        'close_past_appointment',
        params: {'p_appointment_id': a['id'], 'p_action': action},
      );
      if (res['success'] != true) {
        throw DayError(res['message'] ?? 'Could not close the booking');
      }
      widget.onChanged();
      if (mounted) setState(() => _items.remove(a));
    } catch (e) {
      if (mounted) setState(() => _error = _errorText(e));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Widget _button(String label, Color color, VoidCallback f) => OutlinedButton(
    onPressed: _busy ? null : f,
    style: OutlinedButton.styleFrom(
      foregroundColor: color,
      side: BorderSide(color: color),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
    ),
    child: Text(
      label,
      style: const TextStyle(fontSize: 12, fontWeight: FontWeight.w700),
    ),
  );

  @override
  Widget build(BuildContext context) {
    final d = widget.isDark;
    return Container(
      constraints: BoxConstraints(
        maxHeight: MediaQuery.sizeOf(context).height * 0.85,
      ),
      decoration: BoxDecoration(
        color: _panel(d),
        borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
      ),
      padding: const EdgeInsets.all(16),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  'Close earlier bookings',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.bold,
                    color: _fg(d),
                  ),
                ),
              ),
              IconButton(
                tooltip: 'Close',
                icon: const Icon(Icons.close),
                onPressed: () => Navigator.pop(context),
              ),
            ],
          ),
          if (_error != null)
            Padding(
              padding: const EdgeInsets.only(bottom: 8),
              child: Text(
                _error!,
                style: const TextStyle(fontSize: 12, color: Colors.red),
              ),
            ),
          if (_items.isEmpty)
            Padding(
              padding: const EdgeInsets.symmetric(vertical: 30),
              child: Center(
                child: Text(
                  'All bookings are closed',
                  style: TextStyle(color: _muted(d)),
                ),
              ),
            )
          else
            Flexible(
              child: ListView.separated(
                shrinkWrap: true,
                itemCount: _items.length,
                separatorBuilder: (_, _) => const SizedBox(height: 10),
                itemBuilder: (_, i) {
                  final a = _items[i];
                  final start = (a['start_min'] as num?)?.toInt();
                  final end = (a['end_min'] as num?)?.toInt();
                  final time = start == null || end == null
                      ? ''
                      : '  ${apptClock(start)} - ${apptClock(end)}';
                  return Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: _subtle(d),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          '${a['customer_name']}  •  #${a['booking_number']}',
                          style: TextStyle(
                            fontWeight: FontWeight.w600,
                            color: _fg(d),
                          ),
                        ),
                        const SizedBox(height: 3),
                        Text(
                          '${a['appointment_date']}$time',
                          style: TextStyle(fontSize: 12, color: _muted(d)),
                        ),
                        Text(
                          '${a['barber_name'] ?? ''}${a['status'] == 'in_progress' ? '  •  started, not ended' : ''}',
                          style: TextStyle(fontSize: 12, color: _muted(d)),
                        ),
                        const SizedBox(height: 8),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            _button(
                              'COMPLETED',
                              Colors.green,
                              () => _close(a, 'completed'),
                            ),
                            if (a['status'] != 'in_progress')
                              _button(
                                'NO-SHOW',
                                Colors.deepOrange,
                                () => _close(a, 'no_show'),
                              ),
                            _button(
                              'CANCEL',
                              Colors.red,
                              () => _close(a, 'cancelled'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  );
                },
              ),
            ),
        ],
      ),
    );
  }
}
