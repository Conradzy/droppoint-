import 'package:cloud_firestore/cloud_firestore.dart';

/// Firestore collection: **`delivery_reviews`** (one row per customer delivery review).
///
/// Fields:
/// - **`notification_id`** — id of `notifications/{id}` tied to this review
/// - **`order_id`** — `request_orders` document id when available
/// - **`rider_uid`** — rider’s Firebase Auth uid (`request_orders.rider_uid` or notification `delivery_rider_uid`)
/// - **`customer_uid`** — customer’s uid (`notifications.recipient_id`)
/// - **`stars`** — int 1–5
/// - **`comment`** — optional feedback text
/// - **`station_id`** / **`station_name`** — from `request_orders` when rating a delivery tied to that station
/// - **`created_at`** — server timestamp
///
/// Rider-facing aggregates (**`rating`**, **`avg_rating`**, **`avg_delivery_rating`**, **`delivery_rating_count`**)
/// are written on **`riders/{doc}`** matching **`firebase_uid` == `rider_uid`** or document id ==
/// `rider_uid` for dashboard display.
///
/// Station-facing aggregates (**`delivery_review_avg`**, **`delivery_review_count`**) are written on **`stations/{station_id}`**.
class DeliveryReviewService {
  DeliveryReviewService._();

  static CollectionReference<Map<String, dynamic>> get _reviewsCol =>
      FirebaseFirestore.instance.collection('delivery_reviews');

  static final _requestOrders =
      FirebaseFirestore.instance.collection('request_orders');

  /// Finds the order document used for rating rollups. [oid] may be either the
  /// Firestore document id or the human-facing `req_id` (e.g. "29").
  static Future<({Map<String, dynamic>? data, String docId})>
      _resolveRequestOrder(String oid) async {
    final trimmed = oid.trim();
    if (trimmed.isEmpty) {
      return (data: null, docId: '');
    }

    final direct = await _requestOrders.doc(trimmed).get();
    if (direct.exists) {
      return (data: direct.data(), docId: direct.id);
    }

    final asInt = int.tryParse(trimmed);
    if (asInt != null) {
      final q =
          await _requestOrders.where('req_id', isEqualTo: asInt).limit(1).get();
      if (q.docs.isNotEmpty) {
        final d = q.docs.first;
        return (data: d.data(), docId: d.id);
      }
    }

    final q2 =
        await _requestOrders.where('req_id', isEqualTo: trimmed).limit(1).get();
    if (q2.docs.isNotEmpty) {
      final d = q2.docs.first;
      return (data: d.data(), docId: d.id);
    }

    return (data: null, docId: trimmed);
  }

  static String _extractRiderUid(
    Map<String, dynamic>? ord,
    Map<String, dynamic> notification,
  ) {
    if (ord != null) {
      for (final k in ['rider_uid', 'riderUid', 'assigned_rider_uid']) {
        final v = ord[k]?.toString().trim() ?? '';
        if (v.isNotEmpty) return v;
      }
    }
    final n = (notification['delivery_rider_uid'] ??
            notification['deliveryRiderUid'] ??
            '')
        .toString()
        .trim();
    return n;
  }

  /// Saves review + notification fields atomically (deduped per notification id).
  /// Recomputes the rider’s average from all `delivery_reviews` with that `rider_uid`.
  static Future<void> commitCustomerDeliveryReview({
    required DocumentReference<Map<String, dynamic>> notificationRef,
    required String recipientId,
    required String orderId,
    required int stars,
    required String comment,
  }) async {
    if (stars < 1 || stars > 5) {
      throw ArgumentError.value(stars, 'stars', 'must be between 1 and 5');
    }

    final notificationId = notificationRef.id;

    final notifSnap = await notificationRef.get();
    final notifData = notifSnap.data() ?? {};

    var oid = orderId.trim().isNotEmpty
        ? orderId.trim()
        : (notifData['order_id'] ?? '').toString().trim();

    final resolved = await _resolveRequestOrder(oid);
    final ordData = resolved.data;
    final resolvedOrderDocId = ordData != null ? resolved.docId : oid;

    var riderUid = _extractRiderUid(ordData, notifData);
    var stationId = (ordData?['station_id'] ?? '').toString().trim();
    var stationName = (ordData?['station_name'] ?? '').toString().trim();

    /// If we only had wrong/missing order linkage, try again with notification's order_id string.
    if (riderUid.isEmpty) {
      final oid2 = (notifData['order_id'] ?? '').toString().trim();
      if (oid2.isNotEmpty && oid2 != oid) {
        final r2 = await _resolveRequestOrder(oid2);
        if (r2.data != null) {
          riderUid = _extractRiderUid(r2.data, notifData);
          if (stationId.isEmpty) {
            stationId = (r2.data!['station_id'] ?? '').toString().trim();
            stationName = (r2.data!['station_name'] ?? '').toString().trim();
          }
        }
      }
    }

    final reviewRef = _reviewsCol.doc('n_$notificationId');

    await FirebaseFirestore.instance.runTransaction((txn) async {
      final existing = await txn.get(reviewRef);
      if (existing.exists) {
        return;
      }

      txn.set(reviewRef, {
        'notification_id': notificationId,
        'order_id': resolvedOrderDocId,
        'rider_uid': riderUid,
        'station_id': stationId,
        'station_name': stationName,
        'customer_uid': recipientId.trim(),
        'stars': stars,
        'comment': comment.trim(),
        'created_at': FieldValue.serverTimestamp(),
      });

      txn.update(notificationRef, {
        'delivery_rating_stars': stars,
        'delivery_rating_comment': comment.trim(),
        'delivery_rating_submitted': true,
        'delivery_rating_at': FieldValue.serverTimestamp(),
      });
    });

    if (riderUid.isNotEmpty) {
      await syncRiderAggregates(riderUid);
    }
    if (stationId.isNotEmpty) {
      await syncStationAggregates(stationId);
    }
  }

  static final Set<String> _riderBackfillTried = {};

  /// Fixes older reviews saved with an empty `rider_uid` (notification had no
  /// `delivery_rider_uid` and order link failed). Idempotent per app session.
  static Future<void> tryBackfillRiderUidForNotification(
    String notificationId,
  ) async {
    if (notificationId.isEmpty) return;
    if (_riderBackfillTried.contains(notificationId)) return;

    try {
      final reviewRef = _reviewsCol.doc('n_$notificationId');
      final rev = await reviewRef.get();
      if (!rev.exists) return;
      final rv = rev.data() ?? {};
      if ((rv['rider_uid'] ?? '').toString().trim().isNotEmpty) {
        _riderBackfillTried.add(notificationId);
        return;
      }

      final notif = await FirebaseFirestore.instance
          .collection('notifications')
          .doc(notificationId)
          .get();
      final notifData = notif.data() ?? {};
      var oid = (notifData['order_id'] ?? '').toString().trim();
      if (oid.isEmpty) return;

      var resolved = await _resolveRequestOrder(oid);
      var riderUid = _extractRiderUid(resolved.data, notifData);
      var stationId = (resolved.data?['station_id'] ?? '').toString().trim();
      var stationName =
          (resolved.data?['station_name'] ?? '').toString().trim();
      var orderDocId = resolved.data != null ? resolved.docId : oid;

      if (riderUid.isEmpty) return;

      await reviewRef.update({
        'rider_uid': riderUid,
        'order_id': orderDocId,
        if (stationId.isNotEmpty) 'station_id': stationId,
        if (stationName.isNotEmpty) 'station_name': stationName,
      });
      await syncRiderAggregates(riderUid);
      if (stationId.isNotEmpty) {
        await syncStationAggregates(stationId);
      }
      _riderBackfillTried.add(notificationId);
    } catch (_) {}
  }

  /// Rolls up reviews with [station_id] onto `stations/{stationId}` for rider dashboard.
  static Future<void> syncStationAggregates(String stationId) async {
    if (stationId.isEmpty) return;

    final qs =
        await _reviewsCol.where('station_id', isEqualTo: stationId).get();
    var sum = 0;
    var n = 0;
    for (final d in qs.docs) {
      final s = (d.data()['stars'] as num?)?.toInt();
      if (s != null && s >= 1 && s <= 5) {
        sum += s;
        n++;
      }
    }

    final stationRef =
        FirebaseFirestore.instance.collection('stations').doc(stationId);
    final snap = await stationRef.get();
    if (!snap.exists) return;

    if (n == 0) {
      await stationRef.update({
        'delivery_review_count': 0,
        'delivery_review_avg': FieldValue.delete(),
      });
      return;
    }

    final avg = sum / n;
    await stationRef.update({
      'delivery_review_avg': avg,
      'delivery_review_count': n,
    });
  }

  /// Rolls up all reviews for [riderUid] into the matching `riders` document.
  static Future<void> syncRiderAggregates(String riderUid) async {
    if (riderUid.isEmpty) return;

    final qs = await _reviewsCol.where('rider_uid', isEqualTo: riderUid).get();
    var sum = 0;
    var n = 0;
    for (final d in qs.docs) {
      final s = (d.data()['stars'] as num?)?.toInt();
      if (s != null && s >= 1 && s <= 5) {
        sum += s;
        n++;
      }
    }

    DocumentReference<Map<String, dynamic>>? ref;

    final riderMatch = await FirebaseFirestore.instance
        .collection('riders')
        .where('firebase_uid', isEqualTo: riderUid)
        .limit(1)
        .get();
    if (riderMatch.docs.isNotEmpty) {
      ref = riderMatch.docs.first.reference;
    } else {
      final byDocId = await FirebaseFirestore.instance
          .collection('riders')
          .doc(riderUid)
          .get();
      if (byDocId.exists) {
        ref = byDocId.reference;
      }
    }

    if (ref == null) return;

    if (n == 0) {
      await ref.update({
        'delivery_rating_count': 0,
      });
      return;
    }

    final avg = sum / n;
    await ref.update({
      'delivery_rating_count': n,
      'avg_delivery_rating': avg,
      'rating': avg,
      'avg_rating': avg,
    });
  }
}
