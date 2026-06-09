import 'dart:async';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Android channel — sound + heads-up visibility (user can disable in Settings).
const String _kAndroidChannelId = 'droppoint_notifications';
const String _kAndroidChannelName = 'DropPoint updates';

/// Shows OS-level notifications when new rows appear in Firestore `notifications`.
///
/// Requires post-login Firestore reads; **when the app process is killed**, no listener
/// runs unless you add FCM + Cloud Functions separately.
class LocalNotificationService {
  LocalNotificationService._();
  static final LocalNotificationService instance = LocalNotificationService._();

  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _initialized = false;

  Future<void> initialize() async {
    if (_initialized) return;

    const androidInit = AndroidInitializationSettings('@mipmap/ic_launcher');
    const iosInit = DarwinInitializationSettings(
      requestAlertPermission: true,
      requestBadgePermission: true,
      requestSoundPermission: true,
    );

    await _plugin.initialize(
      const InitializationSettings(android: androidInit, iOS: iosInit),
      onDidReceiveNotificationResponse: (_) {},
    );

    final androidPlugin = _plugin.resolvePlatformSpecificImplementation<
        AndroidFlutterLocalNotificationsPlugin>();

    const channel = AndroidNotificationChannel(
      _kAndroidChannelId,
      _kAndroidChannelName,
      description: 'Order updates, deliveries, and reminders',
      importance: Importance.high,
      playSound: true,
      enableVibration: true,
    );

    await androidPlugin?.createNotificationChannel(channel);

    await androidPlugin?.requestNotificationsPermission();

    _initialized = true;
  }

  Future<void> showBriefMessage({
    required int notificationId,
    required String title,
    required String body,
  }) async {
    if (!_initialized) await initialize();

    final android = AndroidNotificationDetails(
      _kAndroidChannelId,
      _kAndroidChannelName,
      channelDescription: 'Order updates, deliveries, and reminders',
      importance: Importance.high,
      priority: Priority.high,
      playSound: true,
      enableVibration: true,
      icon: '@mipmap/ic_launcher',
    );

    const ios = DarwinNotificationDetails(
      presentAlert: true,
      presentBadge: true,
      presentSound: true,
    );

    await _plugin.show(
      notificationId,
      title,
      body,
      NotificationDetails(android: android, iOS: ios),
    );
  }

  static String bodyForNotification(Map<String, dynamic> data) {
    final type = (data['type'] ?? '').toString();
    final raw = (data['message'] ?? '').toString().trim();
    if (raw.isNotEmpty) {
      return raw.length > 180 ? '${raw.substring(0, 177)}…' : raw;
    }
    switch (type) {
      case 'order_delivered':
        return 'Your order was delivered. Open the app to view details.';
      case 'order_assigned':
        return 'A new delivery is available or assigned to you.';
      case 'order_update':
        return 'One of your orders was updated.';
      default:
        return 'Open DropPoint for details.';
    }
  }

  static int stableId(String firestoreDocId) {
    var hash = 0;
    for (final codeUnit in firestoreDocId.codeUnits) {
      hash = 0x1fffffff & (hash + codeUnit);
      hash = 0x1fffffff & (hash + ((0x0007ffff & hash) << 10));
      hash ^= hash >> 6;
    }
    hash = 0x1fffffff & (hash + ((0x03ffffff & hash) << 3));
    hash ^= hash >> 11;
    hash = 0x1fffffff & (hash + ((0x00003fff & hash) << 15));
    return hash == 0 ? 1 : hash;
  }
}

/// Bridges Firestore notification documents to OS notifications for the signed-in user.
class FirestoreOsNotificationRelay extends StatefulWidget {
  const FirestoreOsNotificationRelay({super.key, required this.child});

  final Widget child;

  @override
  State<FirestoreOsNotificationRelay> createState() =>
      _FirestoreOsNotificationRelayState();
}

class _FirestoreOsNotificationRelayState extends State<FirestoreOsNotificationRelay> {
  StreamSubscription<User?>? _authSub;
  StreamSubscription<QuerySnapshot<Map<String, dynamic>>>? _notifSub;
  String? _listenerUid;

  @override
  void initState() {
    super.initState();
    _authSub = FirebaseAuth.instance.userChanges().listen((user) {
      if (!mounted) return;
      if (user == null) {
        _teardownNotifListener();
      } else {
        _ensureNotifListener(user.uid);
      }
    });
    final u = FirebaseAuth.instance.currentUser;
    if (u != null) {
      WidgetsBinding.instance
          .addPostFrameCallback((_) => _ensureNotifListener(u.uid));
    }
  }

  @override
  void dispose() {
    _authSub?.cancel();
    _teardownNotifListener();
    super.dispose();
  }

  void _teardownNotifListener() {
    _notifSub?.cancel();
    _notifSub = null;
    _listenerUid = null;
  }

  void _ensureNotifListener(String uid) {
    if (_listenerUid == uid && _notifSub != null) return;
    _teardownNotifListener();
    _listenerUid = uid;
    unawaited(_attachNotificationsQuery(uid));
  }

  Future<void> _attachNotificationsQuery(String recipientId) async {
    await LocalNotificationService.instance.initialize();

    final prefsKeyInited = 'droppoint_nf_mark_inited_$recipientId';
    final prefsKeyWatermark = 'droppoint_nf_wm_ms_$recipientId';

    int createdMs(DocumentSnapshot<Map<String, dynamic>> d) {
      final data = d.data();
      final t = data?['created_at'];
      if (t is Timestamp) return t.millisecondsSinceEpoch;
      return 0;
    }

    _notifSub = FirebaseFirestore.instance
        .collection('notifications')
        .where('recipient_id', isEqualTo: recipientId)
        .snapshots()
        .listen((snap) async {
      if (!mounted) return;

      final prefs = await SharedPreferences.getInstance();
      final inited = prefs.getBool(prefsKeyInited) ?? false;

      if (!inited) {
        var wm = 0;
        for (final d in snap.docs) {
          final ms = createdMs(d);
          if (ms > wm) wm = ms;
        }
        await prefs.setInt(prefsKeyWatermark, wm);
        await prefs.setBool(prefsKeyInited, true);
        return;
      }

      final wmStored = prefs.getInt(prefsKeyWatermark) ?? 0;
      var newWatermark = wmStored;

      for (final d in snap.docs) {
        final ms = createdMs(d);
        if (ms > newWatermark) newWatermark = ms;
        if (ms <= wmStored || ms <= 0) continue;

        final title = (d.data()['title'] ?? 'DropPoint').toString().trim();
        final brief = LocalNotificationService.bodyForNotification(d.data());

        await LocalNotificationService.instance.showBriefMessage(
          notificationId: LocalNotificationService.stableId(d.id),
          title: title.isEmpty ? 'DropPoint' : title,
          body: brief,
        );
      }

      if (newWatermark > wmStored) {
        await prefs.setInt(prefsKeyWatermark, newWatermark);
      }
    });
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
