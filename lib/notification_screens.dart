import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';

import 'delivery_reviews_service.dart';
import 'droppoint_theme.dart';

/// App brand colors (mirrors `kBrandBlue` in main.dart).
const Color _kBrandBlue = Color(0xFF73ADD2);
const Color _kBrandDark = Color(0xFF0C2F56);

/// High-contrast text for typed / saved review comments on light backgrounds.
const Color _kReviewCommentInk = Color(0xFF062041);

/// Firestore data model:
///
/// `notifications/{notificationId}`
///   - `recipient_id`   (string)  firebase uid of the recipient
///   - `recipient_role` ('user' | 'rider')
///   - `type`           ('order_delivered' | 'order_assigned' | 'order_update')
///   - `title`          (string)
///   - `message`        (string)
///   - `order_id`       (string?)  related order doc id, if any
///   - `delivery_rider_uid` (string?) firebase uid of the rider who marked delivered —
///                         used when the order doc has no rider_uid so ratings still roll up.
///   - `delivery_proof_url`  (string?) secure URL of rider delivery photo(s); primary image
///   - `delivery_proof_urls` (list<string>?) optional multiple proof images
///   - `created_at`     (timestamp)
///   - `read`           (bool)
///   - `delivery_rating_submitted` (bool?) set when the user submits a delivery rating
///   - `delivery_rating_stars`     (int?, 1–5)
///   - `delivery_rating_comment`   (string?)
///   - `delivery_rating_at`        (timestamp?)
///
/// Customer reviews are also stored under **`delivery_reviews`** via
/// [DeliveryReviewService]; see `delivery_reviews_service.dart`.
class NotificationService {
  NotificationService._();

  static CollectionReference<Map<String, dynamic>> get _col =>
      FirebaseFirestore.instance.collection('notifications');

  /// Create a new notification document.
  static Future<void> add({
    required String recipientId,
    required String recipientRole,
    required String type,
    required String title,
    required String message,
    String? orderId,
    String? deliveryRiderUid,
    String? deliveryProofUrl,
    List<String>? deliveryProofUrls,
  }) async {
    await _col.add({
      'recipient_id': recipientId,
      'recipient_role': recipientRole,
      'type': type,
      'title': title,
      'message': message,
      if (orderId != null) 'order_id': orderId,
      if (deliveryRiderUid != null && deliveryRiderUid.trim().isNotEmpty)
        'delivery_rider_uid': deliveryRiderUid.trim(),
      if (deliveryProofUrl != null && deliveryProofUrl.trim().isNotEmpty)
        'delivery_proof_url': deliveryProofUrl.trim(),
      if (deliveryProofUrls != null && deliveryProofUrls.isNotEmpty)
        'delivery_proof_urls': deliveryProofUrls,
      'created_at': FieldValue.serverTimestamp(),
      'read': false,
    });
  }

  /// Create a notification with a deterministic doc id. If a document with
  /// that id already exists, this is a no-op — preventing duplicate
  /// notifications when streams emit the same order multiple times.
  static Future<void> addOnce({
    required String notificationId,
    required String recipientId,
    required String recipientRole,
    required String type,
    required String title,
    required String message,
    String? orderId,
    String? deliveryRiderUid,
    String? deliveryProofUrl,
    List<String>? deliveryProofUrls,
  }) async {
    final ref = _col.doc(notificationId);
    final existing = await ref.get();
    if (existing.exists) return;
    await ref.set({
      'recipient_id': recipientId,
      'recipient_role': recipientRole,
      'type': type,
      'title': title,
      'message': message,
      if (orderId != null) 'order_id': orderId,
      if (deliveryRiderUid != null && deliveryRiderUid.trim().isNotEmpty)
        'delivery_rider_uid': deliveryRiderUid.trim(),
      if (deliveryProofUrl != null && deliveryProofUrl.trim().isNotEmpty)
        'delivery_proof_url': deliveryProofUrl.trim(),
      if (deliveryProofUrls != null && deliveryProofUrls.isNotEmpty)
        'delivery_proof_urls': deliveryProofUrls,
      'created_at': FieldValue.serverTimestamp(),
      'read': false,
    });
  }

  /// Stream notifications for a recipient, ordered newest-first.
  static Stream<QuerySnapshot<Map<String, dynamic>>> stream(
      String recipientId) {
    return _col.where('recipient_id', isEqualTo: recipientId).snapshots();
  }

  /// Stream the count of unread notifications for a recipient.
  static Stream<int> unreadCount(String recipientId) {
    return _col
        .where('recipient_id', isEqualTo: recipientId)
        .where('read', isEqualTo: false)
        .snapshots()
        .map((snap) => snap.docs.length);
  }

  /// Mark a single notification as read.
  static Future<void> markRead(String notificationId) async {
    await _col.doc(notificationId).update({'read': true});
  }

  /// Saves the customer's star rating and notification fields, inserts
  /// **`delivery_reviews/n_{notificationId}`**, and recomputes the rider's
  /// average on **`riders`** (see [DeliveryReviewService]).
  static Future<void> submitDeliveryRating({
    required String notificationId,
    required String recipientId,
    required String orderId,
    required int stars,
    required String comment,
  }) {
    return DeliveryReviewService.commitCustomerDeliveryReview(
      notificationRef: _col.doc(notificationId),
      recipientId: recipientId,
      orderId: orderId,
      stars: stars,
      comment: comment,
    );
  }

  /// Mark all unread notifications for the current user as read.
  static Future<void> markAllRead(String recipientId) async {
    final snap = await _col
        .where('recipient_id', isEqualTo: recipientId)
        .where('read', isEqualTo: false)
        .get();
    if (snap.docs.isEmpty) return;
    final batch = FirebaseFirestore.instance.batch();
    for (final d in snap.docs) {
      batch.update(d.reference, {'read': true});
    }
    await batch.commit();
  }
}

/// Reads proof image URL(s) from a notification or order map.
List<String> deliveryProofUrlsFromMap(Map<String, dynamic> data) {
  final rawList = data['delivery_proof_urls'];
  if (rawList is List) {
    return rawList
        .map((e) => e.toString().trim())
        .where((u) => u.startsWith('http'))
        .toList();
  }
  final u = (data['delivery_proof_url'] ?? '').toString().trim();
  return u.startsWith('http') ? [u] : [];
}

Future<List<String>> deliveryProofUrlsFromOrderId(String orderId) async {
  try {
    final snap = await FirebaseFirestore.instance
        .collection('request_orders')
        .doc(orderId)
        .get();
    return deliveryProofUrlsFromMap(snap.data() ?? {});
  } catch (_) {
    return [];
  }
}

/// Full-screen zoomable delivery proof image(s).
class DeliveryProofViewerScreen extends StatelessWidget {
  const DeliveryProofViewerScreen({super.key, required this.imageUrls});

  final List<String> imageUrls;

  @override
  Widget build(BuildContext context) {
    final urls = imageUrls.where((u) => u.startsWith('http')).toList();
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
        elevation: 0,
        title: Text(
          urls.length > 1
              ? 'Delivery photos (${urls.length})'
              : 'Delivery photo',
          style: GoogleFonts.poppins(fontWeight: FontWeight.w600),
        ),
      ),
      body: urls.isEmpty
          ? Center(
              child: Text(
                'No images available.',
                style: GoogleFonts.poppins(color: Colors.white70),
              ),
            )
          : PageView.builder(
              itemCount: urls.length,
              itemBuilder: (context, i) {
                return InteractiveViewer(
                  minScale: 0.6,
                  maxScale: 4,
                  child: Center(
                    child: Image.network(
                      urls[i],
                      fit: BoxFit.contain,
                      loadingBuilder: (context, child, progress) {
                        if (progress == null) return child;
                        return const Padding(
                          padding: EdgeInsets.all(48),
                          child:
                              CircularProgressIndicator(color: Colors.white54),
                        );
                      },
                      errorBuilder: (_, __, ___) => Padding(
                        padding: const EdgeInsets.all(24),
                        child: Text(
                          'Could not load image.',
                          textAlign: TextAlign.center,
                          style: GoogleFonts.poppins(color: Colors.white70),
                        ),
                      ),
                    ),
                  ),
                );
              },
            ),
    );
  }
}

/// Bell icon button with an unread-count badge. Tapping opens the
/// [NotificationsListScreen] for the current logged-in user.
class NotificationBell extends StatelessWidget {
  const NotificationBell({
    super.key,
    required this.recipientId,
    required this.recipientRole,
    this.iconColor = Colors.black87,
    this.iconSize = 26,
  });

  final String recipientId;
  final String recipientRole;
  final Color iconColor;
  final double iconSize;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<int>(
      stream: NotificationService.unreadCount(recipientId),
      builder: (context, snap) {
        final count = snap.data ?? 0;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            IconButton(
              tooltip: 'Notifications',
              onPressed: () {
                Navigator.of(context).push(
                  MaterialPageRoute(
                    builder: (_) => NotificationsListScreen(
                      recipientId: recipientId,
                      recipientRole: recipientRole,
                    ),
                  ),
                );
              },
              icon: Icon(
                Icons.notifications_outlined,
                color: iconColor,
                size: iconSize,
              ),
            ),
            if (count > 0)
              Positioned(
                right: 6,
                top: 6,
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 5,
                    vertical: 1,
                  ),
                  constraints: const BoxConstraints(
                    minWidth: 16,
                    minHeight: 16,
                  ),
                  decoration: BoxDecoration(
                    color: DPColors.danger,
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: Colors.white, width: 1.5),
                    boxShadow: const [
                      BoxShadow(
                        color: Color(0x55D32F2F),
                        blurRadius: 8,
                        offset: Offset(0, 2),
                      ),
                    ],
                  ),
                  alignment: Alignment.center,
                  child: Text(
                    count > 99 ? '99+' : '$count',
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 10,
                      fontWeight: FontWeight.w700,
                      height: 1.0,
                    ),
                  ),
                ),
              ),
          ],
        );
      },
    );
  }
}

/// Full notifications list screen. Renders newest-first and marks all
/// notifications as read once they are displayed.
class NotificationsListScreen extends StatefulWidget {
  const NotificationsListScreen({
    super.key,
    required this.recipientId,
    required this.recipientRole,
  });

  final String recipientId;
  final String recipientRole;

  @override
  State<NotificationsListScreen> createState() =>
      _NotificationsListScreenState();
}

class _NotificationsListScreenState extends State<NotificationsListScreen> {
  bool _markedRead = false;

  Future<void> _handleNotificationTap(
    BuildContext context,
    QueryDocumentSnapshot<Map<String, dynamic>> doc,
  ) async {
    final data = doc.data();
    if (data['read'] != true) {
      await NotificationService.markRead(doc.id);
    }

    final type = (data['type'] ?? '').toString();
    if (type != 'order_delivered') return;

    var urls = deliveryProofUrlsFromMap(data);
    if (urls.isEmpty) {
      final oid = (data['order_id'] ?? '').toString().trim();
      if (oid.isNotEmpty) {
        urls = await deliveryProofUrlsFromOrderId(oid);
      }
    }

    if (!context.mounted) return;
    if (urls.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'No delivery photo is available for this order.',
            style: GoogleFonts.poppins(fontWeight: FontWeight.w500),
          ),
        ),
      );
      return;
    }

    await Navigator.of(context).push<void>(
      MaterialPageRoute<void>(
        builder: (_) => DeliveryProofViewerScreen(imageUrls: urls),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: const Color(0xFFF5F7FA),
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        foregroundColor: Colors.white,
        elevation: 0,
        flexibleSpace: Container(
          decoration: const BoxDecoration(gradient: DPGradients.heroCard),
        ),
        title: Text(
          'Notifications',
          style: DPText.h4(color: Colors.white),
        ),
        actions: [
          TextButton.icon(
            onPressed: () async {
              await NotificationService.markAllRead(widget.recipientId);
              if (!mounted) return;
              ScaffoldMessenger.of(context).showSnackBar(
                const SnackBar(content: Text('Marked all as read')),
              );
            },
            icon: const Icon(Icons.done_all, size: 18, color: Colors.white),
            label: Text(
              'Read all',
              style: GoogleFonts.poppins(
                color: Colors.white,
                fontWeight: FontWeight.w700,
              ),
            ),
          ),
        ],
      ),
      body: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
        stream: NotificationService.stream(widget.recipientId),
        builder: (context, snap) {
          if (snap.connectionState == ConnectionState.waiting) {
            return const Center(child: CircularProgressIndicator());
          }
          final docs = snap.data?.docs ?? const [];
          if (docs.isEmpty) {
            return _emptyState();
          }

          // Sort newest-first, fallback to current time for missing fields.
          final sorted = [...docs];
          sorted.sort((a, b) {
            final aT = (a.data()['created_at'] as Timestamp?)?.toDate() ??
                DateTime.fromMillisecondsSinceEpoch(0);
            final bT = (b.data()['created_at'] as Timestamp?)?.toDate() ??
                DateTime.fromMillisecondsSinceEpoch(0);
            return bT.compareTo(aT);
          });

          // Auto-mark all unread as read once after the first build that
          // contains data — only if there are unread items.
          if (!_markedRead) {
            final hasUnread = sorted.any((d) => d.data()['read'] == false);
            if (hasUnread) {
              _markedRead = true;
              WidgetsBinding.instance.addPostFrameCallback((_) {
                NotificationService.markAllRead(widget.recipientId);
              });
            }
          }

          return ListView.separated(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 24),
            itemCount: sorted.length,
            separatorBuilder: (_, __) => const SizedBox(height: 8),
            itemBuilder: (context, i) {
              final doc = sorted[i];
              final t = (doc.data()['type'] ?? '').toString();
              return _NotificationTile(
                doc: doc,
                onTapProof: () => _handleNotificationTap(context, doc),
                onCardTap: t == 'order_delivered'
                    ? null
                    : () async {
                        final data = doc.data();
                        if (data['read'] != true) {
                          await NotificationService.markRead(doc.id);
                        }
                      },
              );
            },
          );
        },
      ),
    );
  }

  Widget _emptyState() {
    return Center(
      child: Padding(
        padding: const EdgeInsets.all(32),
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            Container(
              width: 96,
              height: 96,
              decoration: BoxDecoration(
                color: _kBrandBlue.withOpacity(0.12),
                shape: BoxShape.circle,
              ),
              child: const Icon(
                Icons.notifications_off_outlined,
                size: 48,
                color: _kBrandBlue,
              ),
            ),
            const SizedBox(height: 18),
            const Text(
              'No notifications yet',
              style: TextStyle(
                fontSize: 17,
                fontWeight: FontWeight.w800,
                color: _kBrandDark,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              'You will see updates about your orders here.',
              textAlign: TextAlign.center,
              style: TextStyle(
                fontSize: 13,
                color: Colors.grey.shade600,
              ),
            ),
          ],
        ),
      ),
    );
  }
}

/// Star rating + optional comment for [type] == `order_delivered` notifications.
class _DeliveryRatingBlock extends StatefulWidget {
  const _DeliveryRatingBlock({
    required this.notificationId,
    required this.data,
  });

  final String notificationId;
  final Map<String, dynamic> data;

  @override
  State<_DeliveryRatingBlock> createState() => _DeliveryRatingBlockState();
}

class _DeliveryRatingBlockState extends State<_DeliveryRatingBlock> {
  late final TextEditingController _commentCtrl;
  int _stars = 0;
  bool _submitting = false;
  bool _localSubmitted = false;

  @override
  void initState() {
    super.initState();
    _commentCtrl = TextEditingController(
      text: widget.data['delivery_rating_comment']?.toString() ?? '',
    );
    final s = widget.data['delivery_rating_stars'];
    if (s is num && s >= 1 && s <= 5) {
      _stars = s.toInt();
    }
    if (widget.data['delivery_rating_submitted'] == true) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        DeliveryReviewService.tryBackfillRiderUidForNotification(
          widget.notificationId,
        );
      });
    }
  }

  @override
  void dispose() {
    _commentCtrl.dispose();
    super.dispose();
  }

  bool get _savedOnServer => widget.data['delivery_rating_submitted'] == true;

  @override
  Widget build(BuildContext context) {
    final done = _savedOnServer || _localSubmitted;
    final displayStars = done
        ? (_localSubmitted
                ? _stars
                : ((widget.data['delivery_rating_stars'] as num?)?.toInt() ??
                    _stars))
            .clamp(1, 5)
        : _stars;

    if (done) {
      final comment =
          (widget.data['delivery_rating_comment'] ?? _commentCtrl.text)
              .toString()
              .trim();
      return Padding(
        padding: const EdgeInsets.only(top: 14),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Your rating',
              style: GoogleFonts.poppins(
                fontWeight: FontWeight.w700,
                fontSize: 13,
                color: DPColors.navy,
              ),
            ),
            const SizedBox(height: 6),
            Row(
              children: List.generate(
                5,
                (i) => Icon(
                  i < displayStars
                      ? Icons.star_rounded
                      : Icons.star_outline_rounded,
                  color: const Color(0xFFFFB300),
                  size: 26,
                ),
              ),
            ),
            if (comment.isNotEmpty) ...[
              const SizedBox(height: 8),
              Text(
                comment,
                style: GoogleFonts.poppins(
                  fontSize: 13.5,
                  fontWeight: FontWeight.w500,
                  height: 1.45,
                  color: _kReviewCommentInk,
                  letterSpacing: 0.1,
                ),
              ),
            ],
            const SizedBox(height: 6),
            Text(
              'Thanks for your feedback!',
              style: TextStyle(
                fontSize: 12,
                color: Colors.grey.shade600,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        ),
      );
    }

    return Padding(
      padding: const EdgeInsets.only(top: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            'Rate this delivery',
            style: GoogleFonts.poppins(
              fontWeight: FontWeight.w700,
              fontSize: 13,
              color: DPColors.navy,
            ),
          ),
          const SizedBox(height: 4),
          Row(
            children: List.generate(5, (index) {
              final n = index + 1;
              final filled = _stars >= n;
              return IconButton(
                splashRadius: 22,
                padding: EdgeInsets.zero,
                constraints: const BoxConstraints(minWidth: 40, minHeight: 40),
                onPressed: () => setState(() => _stars = n),
                icon: Icon(
                  filled ? Icons.star_rounded : Icons.star_outline_rounded,
                  color:
                      filled ? const Color(0xFFFFB300) : Colors.grey.shade400,
                  size: 30,
                ),
              );
            }),
          ),
          TextField(
            controller: _commentCtrl,
            maxLines: 3,
            cursorColor: _kBrandBlue,
            style: GoogleFonts.poppins(
              fontSize: 13.5,
              fontWeight: FontWeight.w500,
              color: _kReviewCommentInk,
              height: 1.4,
            ),
            decoration: InputDecoration(
              labelText: 'Feedback',
              labelStyle: GoogleFonts.poppins(
                fontSize: 12,
                fontWeight: FontWeight.w700,
                color: DPColors.navy.withOpacity(0.85),
              ),
              floatingLabelBehavior: FloatingLabelBehavior.always,
              hintText: 'Optional notes for your rider…',
              hintStyle: GoogleFonts.poppins(
                fontSize: 13,
                fontWeight: FontWeight.w400,
                color: const Color(0xFF4A6784),
              ),
              filled: true,
              fillColor: const Color(0xFFEFF6FC),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    BorderSide(color: DPColors.blueAccent.withOpacity(0.35)),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide: BorderSide(color: Colors.blueGrey.shade200),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
                borderSide:
                    const BorderSide(color: Color(0xFF5A9BD4), width: 1.4),
              ),
              contentPadding:
                  const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            ),
          ),
          const SizedBox(height: 10),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: _stars < 1 || _submitting
                  ? null
                  : () async {
                      setState(() => _submitting = true);
                      try {
                        await NotificationService.submitDeliveryRating(
                          notificationId: widget.notificationId,
                          recipientId: (widget.data['recipient_id'] ?? '')
                              .toString()
                              .trim(),
                          orderId:
                              (widget.data['order_id'] ?? '').toString().trim(),
                          stars: _stars,
                          comment: _commentCtrl.text,
                        );
                        if (!mounted) return;
                        setState(() {
                          _submitting = false;
                          _localSubmitted = true;
                        });
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(
                            content: Text(
                              'Thank you for your rating!',
                              style: GoogleFonts.poppins(
                                  fontWeight: FontWeight.w600),
                            ),
                          ),
                        );
                      } catch (e) {
                        if (!mounted) return;
                        setState(() => _submitting = false);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('Could not save rating: $e')),
                        );
                      }
                    },
              style: FilledButton.styleFrom(
                backgroundColor: _kBrandBlue,
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 12),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(12)),
              ),
              child: _submitting
                  ? const SizedBox(
                      height: 22,
                      width: 22,
                      child: CircularProgressIndicator(
                          strokeWidth: 2, color: Colors.white),
                    )
                  : Text('Submit rating',
                      style: GoogleFonts.poppins(fontWeight: FontWeight.w700)),
            ),
          ),
        ],
      ),
    );
  }
}

class _NotificationTile extends StatelessWidget {
  const _NotificationTile({
    required this.doc,
    required this.onTapProof,
    this.onCardTap,
  });

  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final VoidCallback onTapProof;
  final VoidCallback? onCardTap;

  @override
  Widget build(BuildContext context) {
    final data = doc.data();
    final type = (data['type'] ?? '').toString();
    final title = (data['title'] ?? 'Notification').toString();
    final message = (data['message'] ?? '').toString();
    final read = data['read'] == true;
    final ts = (data['created_at'] as Timestamp?)?.toDate();

    final ic = _iconForType(type);
    final proofUrls = deliveryProofUrlsFromMap(data);

    return DPCard(
      padding: const EdgeInsets.all(14),
      radius: 16,
      onTap: onCardTap,
      border: Border.all(
        color:
            read ? DPColors.borderSoft : DPColors.blueAccent.withOpacity(0.35),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.only(top: 4, right: 8),
            child: Container(
              width: 8,
              height: 8,
              decoration: BoxDecoration(
                color: read ? Colors.transparent : DPColors.blueAccent,
                shape: BoxShape.circle,
              ),
            ),
          ),
          Container(
            width: 42,
            height: 42,
            decoration: BoxDecoration(
              color: ic.bg,
              shape: BoxShape.circle,
            ),
            alignment: Alignment.center,
            child: Icon(ic.icon, color: ic.fg, size: 22),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Expanded(
                      child: Text(
                        title,
                        style: read
                            ? DPText.bodyStrong(color: DPColors.navy)
                            : DPText.bodyStrong(color: DPColors.navy)
                                .copyWith(fontWeight: FontWeight.w800),
                      ),
                    ),
                    if (!read)
                      Container(
                        width: 8,
                        height: 8,
                        decoration: const BoxDecoration(
                          color: DPColors.blueAccent,
                          shape: BoxShape.circle,
                        ),
                      ),
                  ],
                ),
                if (message.isNotEmpty) ...[
                  const SizedBox(height: 4),
                  Text(
                    message,
                    style: TextStyle(
                      fontSize: 13,
                      color: Colors.grey.shade700,
                      height: 1.35,
                    ),
                  ),
                ],
                if (type == 'order_delivered' && proofUrls.isNotEmpty) ...[
                  GestureDetector(
                    onTap: onTapProof,
                    behavior: HitTestBehavior.opaque,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 10),
                        ClipRRect(
                          borderRadius: BorderRadius.circular(12),
                          child: AspectRatio(
                            aspectRatio: 16 / 9,
                            child: Image.network(
                              proofUrls.first,
                              fit: BoxFit.cover,
                              loadingBuilder: (context, child, progress) {
                                if (progress == null) return child;
                                return Container(
                                  color: Colors.grey.shade200,
                                  alignment: Alignment.center,
                                  child: const SizedBox(
                                    width: 28,
                                    height: 28,
                                    child: CircularProgressIndicator(
                                        strokeWidth: 2),
                                  ),
                                );
                              },
                              errorBuilder: (_, __, ___) => Container(
                                color: Colors.grey.shade200,
                                alignment: Alignment.center,
                                child: Icon(Icons.broken_image_outlined,
                                    color: Colors.grey.shade500),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          proofUrls.length > 1
                              ? 'Tap to view ${proofUrls.length} photos'
                              : 'Tap to view full size',
                          style: const TextStyle(
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                            color: _kBrandBlue,
                          ),
                        ),
                      ],
                    ),
                  ),
                  _DeliveryRatingBlock(notificationId: doc.id, data: data),
                ] else if (type == 'order_delivered') ...[
                  GestureDetector(
                    onTap: onTapProof,
                    behavior: HitTestBehavior.opaque,
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const SizedBox(height: 8),
                        Row(
                          children: [
                            Icon(Icons.photo_camera_outlined,
                                size: 17, color: Colors.grey.shade600),
                            const SizedBox(width: 6),
                            Expanded(
                              child: Text(
                                'Tap to view delivery photo',
                                style: TextStyle(
                                  fontSize: 12.5,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.grey.shade700,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  _DeliveryRatingBlock(notificationId: doc.id, data: data),
                ],
                if (ts != null) ...[
                  const SizedBox(height: 8),
                  Text(
                    _formatTime(ts),
                    style: TextStyle(
                      fontSize: 11.5,
                      color: Colors.grey.shade500,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
    );
  }

  _NotifIcon _iconForType(String type) {
    switch (type) {
      case 'order_delivered':
        return const _NotifIcon(
          icon: Icons.local_shipping_outlined,
          bg: Color(0xFFE8F5E9),
          fg: Color(0xFF2E7D32),
        );
      case 'order_assigned':
        return const _NotifIcon(
          icon: Icons.assignment_turned_in_outlined,
          bg: Color(0xFFE3F2FD),
          fg: _kBrandBlue,
        );
      case 'order_update':
        return const _NotifIcon(
          icon: Icons.info_outline,
          bg: Color(0xFFFFF3E0),
          fg: Color(0xFFEF6C00),
        );
      default:
        return const _NotifIcon(
          icon: Icons.notifications_outlined,
          bg: Color(0xFFEFF6FB),
          fg: _kBrandBlue,
        );
    }
  }

  String _formatTime(DateTime t) {
    final now = DateTime.now();
    final diff = now.difference(t);
    if (diff.inSeconds < 60) return 'Just now';
    if (diff.inMinutes < 60) return '${diff.inMinutes}m ago';
    if (diff.inHours < 24) return '${diff.inHours}h ago';
    if (diff.inDays < 7) return '${diff.inDays}d ago';

    final months = const [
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
      'Dec'
    ];
    final hh = t.hour == 0
        ? 12
        : t.hour > 12
            ? t.hour - 12
            : t.hour;
    final mm = t.minute.toString().padLeft(2, '0');
    final ampm = t.hour >= 12 ? 'PM' : 'AM';
    return '${months[t.month - 1]} ${t.day}, ${t.year} • $hh:$mm $ampm';
  }
}

class _NotifIcon {
  const _NotifIcon({required this.icon, required this.bg, required this.fg});
  final IconData icon;
  final Color bg;
  final Color fg;
}

/// Helper that creates a single notification per (order, rider) pair when a
/// new in-transit order shows up at the rider's station. Uses a deterministic
/// notification id to prevent duplicates across streams/restarts.
class RiderOrderNotifier {
  RiderOrderNotifier._();

  // Cached customer names keyed by firebase uid to avoid refetching.
  static final Map<String, String> _nameCache = {};

  /// Call this for every in-transit `request_orders` doc the rider sees.
  /// On first notification per (order, rider) the rider gets a notification
  /// with the customer's name, gallons, and a brief location. Subsequent
  /// invocations are no-ops.
  static Future<void> notifyIfNewInTransit({
    required String orderId,
    required Map<String, dynamic> order,
    required String riderUid,
  }) async {
    final notifId = '${orderId}_${riderUid}_assigned';

    // Pull the customer name (fname [lname]) for a friendlier message.
    String customerName = '';
    final customerUid = (order['firebase_uid'] ?? '').toString().trim();
    if (customerUid.isNotEmpty) {
      customerName = _nameCache[customerUid] ?? '';
      if (customerName.isEmpty) {
        try {
          final snap = await FirebaseFirestore.instance
              .collection('user')
              .doc(customerUid)
              .get();
          final data = snap.data() ?? const <String, dynamic>{};
          final fn = (data['fname'] ?? '').toString().trim();
          final ln = (data['lname'] ?? '').toString().trim();
          customerName = (ln.isEmpty ? fn : '$fn $ln').trim();
          if (customerName.isNotEmpty) {
            _nameCache[customerUid] = customerName;
          }
        } catch (_) {/* best-effort */}
      }
    }

    final num? gallons = (order['gallons_ordered'] ?? order['gallons']) as num?;
    final num? bottles = (order['bottled_qty'] ?? order['bottles']) as num?;
    final reqId =
        (order['req_id'] ?? order['order_id'] ?? '').toString().trim();
    final stationName = (order['station_name'] ?? '').toString().trim();

    final addressLine = _briefAddress(
      (order['address_details'] ??
              order['delivery_address'] ??
              order['address'] ??
              '')
          .toString(),
    );

    final qtyParts = <String>[];
    if (gallons != null && gallons > 0)
      qtyParts.add('${gallons.toInt()} gallon(s)');
    if (bottles != null && bottles > 0)
      qtyParts.add('${bottles.toInt()} bottle(s)');
    final qtyText = qtyParts.isEmpty ? 'New delivery' : qtyParts.join(' + ');

    final pieces = <String>[];
    if (customerName.isNotEmpty) {
      pieces.add('$customerName • $qtyText');
    } else {
      pieces.add(qtyText);
    }
    if (addressLine.isNotEmpty) pieces.add(addressLine);
    if (reqId.isNotEmpty) pieces.add('Order #$reqId');

    final title = stationName.isNotEmpty
        ? 'New order at $stationName'
        : 'New order assigned';

    await NotificationService.addOnce(
      notificationId: notifId,
      recipientId: riderUid,
      recipientRole: 'rider',
      type: 'order_assigned',
      title: title,
      message: pieces.join(' • '),
      orderId: orderId,
    );
  }

  /// Returns a short, human-friendly address (first 1-2 segments of a
  /// comma-separated address) — e.g. `123 Main St, Brgy. Pampang`.
  static String _briefAddress(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    final segs = trimmed
        .split(',')
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
    if (segs.isEmpty) return trimmed;
    if (segs.length == 1) return segs.first;
    return '${segs[0]}, ${segs[1]}';
  }
}

/// Convenience accessor for the current user's uid.
String? currentUid() => FirebaseAuth.instance.currentUser?.uid;
