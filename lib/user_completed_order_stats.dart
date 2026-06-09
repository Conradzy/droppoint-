import 'package:cloud_firestore/cloud_firestore.dart';

/// Statuses that count as a successfully completed delivery for user stats.
bool _isUserStatsCompletedStatus(String lc) {
  final s = lc.trim().toLowerCase();
  return s == 'delivered' || s == 'completed';
}

String _normalizedOrderStatus(Map<String, dynamic> m) {
  return (m['status'] ?? m['transit_status'] ?? '')
      .toString()
      .trim()
      .toLowerCase();
}

String? _orderOwnerUid(Map<String, dynamic> m) {
  for (final k in ['firebase_uid', 'userId', 'user_uid', 'customer_uid']) {
    final v = m[k]?.toString().trim();
    if (v != null && v.isNotEmpty) return v;
  }
  return null;
}

bool _orderBelongsToUser(Map<String, dynamic> m, String uid) =>
    _orderOwnerUid(m) == uid;

int _orderGallons(Map<String, dynamic> m) =>
    (m['gallons'] as num?)?.toInt() ??
    (m['gallons_ordered'] as num?)?.toInt() ??
    0;

double _orderTotalPaid(Map<String, dynamic> m) =>
    (m['totalAmount'] as num?)?.toDouble() ??
    (m['total_amount'] as num?)?.toDouble() ??
    (m['totalFee'] as num?)?.toDouble() ??
    0.0;

/// De-duplicates the same logical order if it appears in both Firestore paths.
String userOrderDedupeKey(Map<String, dynamic> m, String docId) {
  final n = (m['order_number'] ?? m['req_id'] ?? m['request_id'] ?? docId)
      .toString()
      .trim();
  return n.isEmpty ? docId : n;
}

/// Gallons, spend, and completed count from [delivered]/[completed] orders only.
class UserCompletedOrderStats {
  const UserCompletedOrderStats({
    required this.completedOrderCount,
    required this.totalGallons,
    required this.totalAmountSpent,
  });

  final int completedOrderCount;
  final int totalGallons;
  final double totalAmountSpent;

  /// Merges **`request_orders`** and legacy **`orders`** docs for [uid].
  static UserCompletedOrderStats aggregateFromDocs({
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> requestOrderDocs,
    required List<QueryDocumentSnapshot<Map<String, dynamic>>> legacyOrderDocs,
    required String uid,
  }) {
    final seenKeys = <String>{};
    var gallons = 0;
    var count = 0;
    var spent = 0.0;

    void consider(QueryDocumentSnapshot<Map<String, dynamic>> d) {
      final m = d.data();
      if (!_orderBelongsToUser(m, uid)) return;
      final st = _normalizedOrderStatus(m);
      if (!_isUserStatsCompletedStatus(st)) return;
      final key = userOrderDedupeKey(m, d.id);
      if (seenKeys.contains(key)) return;
      seenKeys.add(key);
      count++;
      gallons += _orderGallons(m);
      spent += _orderTotalPaid(m);
    }

    for (final d in requestOrderDocs) {
      consider(d);
    }
    for (final d in legacyOrderDocs) {
      consider(d);
    }

    return UserCompletedOrderStats(
      completedOrderCount: count,
      totalGallons: gallons,
      totalAmountSpent: spent,
    );
  }
}
