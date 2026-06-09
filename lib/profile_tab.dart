import 'dart:convert';

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';

import 'api_config.dart' show kCloudinaryCloudName, kCloudinaryUploadPreset;
import 'droppoint_theme.dart';
import 'user_completed_order_stats.dart';

const Color _kBrandBlue = Color(0xFF73ADD2);
const Color _kDeepBlue = Color(0xFF07284B);

bool _accountEmailVerified(
    Map<String, dynamic> data, bool firebaseEmailVerified) {
  if (firebaseEmailVerified) {
    return true;
  }
  return data['email_verified'] == true ||
      data['verification_status']?.toString() == 'Verified';
}

String _verificationLabel(
    Map<String, dynamic> data, bool firebaseEmailVerified) {
  final status = data['verification_status']?.toString().trim();
  final verifiedFlag = data['email_verified'] == true;
  if (firebaseEmailVerified || verifiedFlag || status == 'Verified') {
    return 'Verified';
  }
  if (status == null || status.isEmpty) {
    return 'Account not fully verified';
  }
  return status;
}

String _cloudinaryErrorMessage(String body) {
  try {
    final m = jsonDecode(body);
    if (m is Map && m['error'] is Map) {
      return (m['error'] as Map)['message']?.toString() ?? body;
    }
  } catch (_) {}
  return body.isNotEmpty ? body : 'Cloudinary upload failed';
}

/// Firestore field `profile` (your manual field); falls back to legacy `profile_image_url`.
String? _profileImageUrlFromMap(Map<String, dynamic> d) {
  final p = d['profile']?.toString().trim();
  if (p != null && p.isNotEmpty) {
    return p;
  }
  final legacy = d['profile_image_url']?.toString().trim();
  if (legacy != null && legacy.isNotEmpty) {
    return legacy;
  }
  return null;
}

bool _isTerminalProfileOrderStatus(String raw) {
  final s = raw.trim().toLowerCase();
  if (s.isEmpty) return false;
  const done = <String>{
    'delivered',
    'completed',
    'failed',
    'returned',
    'returned_failed',
    'cancelled',
    'canceled',
    'declined',
    'rejected',
  };
  if (done.contains(s)) return true;
  if (s.contains('fail')) return true;
  if (s.contains('return')) return true;
  return false;
}

DateTime _profileHistorySortDate(Map<String, dynamic> m) {
  for (final key in <String>[
    'delivered_at',
    'completed_at',
    'updated_at',
    'order_timestamp',
    'createdAt',
    'created_at',
    'created',
    'dateCreated',
    'orderDate',
  ]) {
    final v = m[key];
    if (v is Timestamp) return v.toDate();
    if (v is DateTime) return v;
    if (v is String) {
      final d = DateTime.tryParse(v);
      if (d != null) return d;
    }
  }
  return DateTime.fromMillisecondsSinceEpoch(0);
}

String _profileHistoryStatusDisplay(String raw) {
  final s = raw.trim().toLowerCase();
  switch (s) {
    case 'delivered':
    case 'completed':
      return 'Completed';
    case 'failed':
      return 'Failed';
    case 'returned':
      return 'Returned';
    case 'returned_failed':
      return 'Returned (failed)';
    case 'cancelled':
    case 'canceled':
      return 'Cancelled';
    default:
      if (raw.trim().isEmpty) return '—';
      final t = raw.trim();
      return '${t[0].toUpperCase()}${t.length > 1 ? t.substring(1) : ''}';
  }
}

Color _profileHistoryStatusColor(String raw) {
  final s = raw.trim().toLowerCase();
  if (s == 'delivered' || s == 'completed') {
    return DPColors.success;
  }
  if (s == 'returned_failed' || (s.contains('return') && s.contains('fail'))) {
    return const Color(0xFFE65100);
  }
  if (s == 'failed' || s.contains('fail')) {
    return DPColors.danger;
  }
  if (s == 'returned') {
    return const Color(0xFFE65100);
  }
  if (s == 'cancelled' || s == 'canceled') {
    return Colors.grey.shade700;
  }
  return Colors.blueGrey.shade700;
}

String _profileOrderNumberKey(Map<String, dynamic> m, String docId) {
  final n = (m['order_number'] ?? m['req_id'] ?? m['request_id'] ?? docId)
      .toString()
      .trim();
  return n.isEmpty ? docId : n;
}

class _ProfileHistoryEntry {
  _ProfileHistoryEntry({
    required this.sortAt,
    required this.orderLabel,
    required this.detail,
    required this.statusRaw,
  });

  final DateTime sortAt;
  final String orderLabel;
  final String detail;
  final String statusRaw;
}

class ProfileTabContent extends StatelessWidget {
  const ProfileTabContent({super.key});

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const Center(child: CircularProgressIndicator());
    }

    return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('user')
          .doc(user.uid)
          .snapshots(),
      builder: (context, snapshot) {
        if (snapshot.hasError) {
          return Center(
              child: Text('Could not load profile: ${snapshot.error}'));
        }
        if (!snapshot.hasData || !snapshot.data!.exists) {
          return const Center(child: CircularProgressIndicator());
        }
        final data = snapshot.data!.data() ?? {};
        return _ProfileScrollView(user: user, data: data);
      },
    );
  }
}

class _ProfileScrollView extends StatefulWidget {
  const _ProfileScrollView({required this.user, required this.data});

  final User user;
  final Map<String, dynamic> data;

  @override
  State<_ProfileScrollView> createState() => _ProfileScrollViewState();
}

class _ProfileScrollViewState extends State<_ProfileScrollView> {
  static const _kPreviewHistoryOrders = 3;

  bool _uploadingPhoto = false;
  bool _showFullOrderHistory = false;

  Future<void> _saveProfileImageUrl(String url) async {
    await FirebaseFirestore.instance
        .collection('user')
        .doc(widget.user.uid)
        .update({
      'profile': url,
    });
  }

  Future<http.Response> _cloudinaryMultipartUpload(
    String path, {
    bool includePublicId = false,
  }) async {
    final uri = Uri.parse(
      'https://api.cloudinary.com/v1_1/$kCloudinaryCloudName/image/upload',
    );
    final request = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = kCloudinaryUploadPreset;
    if (includePublicId) {
      // Optional: stable filename per user (only if your preset allows public_id).
      request.fields['public_id'] = 'user_${widget.user.uid}';
    }
    request.files.add(await http.MultipartFile.fromPath('file', path));

    final streamed = await request.send().timeout(const Duration(seconds: 60));
    return http.Response.fromStream(streamed);
  }

  /// Unsigned presets often **disallow** a custom `public_id`. We try minimal upload
  /// first, then retry with `public_id` if the preset allows it (overwrite same asset).
  Future<String> _uploadPhotoViaCloudinary(String path) async {
    if (kCloudinaryUploadPreset.isEmpty) {
      throw Exception('Cloudinary upload preset is not set');
    }

    var res = await _cloudinaryMultipartUpload(path, includePublicId: false);
    if (res.statusCode >= 400) {
      final err = _cloudinaryErrorMessage(res.body);
      res = await _cloudinaryMultipartUpload(path, includePublicId: true);
      if (res.statusCode >= 400) {
        throw Exception(
          err.isNotEmpty ? err : _cloudinaryErrorMessage(res.body),
        );
      }
    }

    final decoded = jsonDecode(res.body);
    if (decoded is! Map) {
      throw Exception('Invalid Cloudinary response');
    }
    final url = decoded['secure_url']?.toString();
    if (url == null || url.isEmpty) {
      throw Exception('Cloudinary did not return an image URL');
    }
    return url;
  }

  Future<void> _pickAndUploadPhoto() async {
    final picker = ImagePicker();
    final x = await picker.pickImage(
      source: ImageSource.gallery,
      maxWidth: 1200,
      maxHeight: 1200,
      imageQuality: 88,
    );
    if (x == null) return;

    setState(() => _uploadingPhoto = true);
    try {
      if (kCloudinaryUploadPreset.isEmpty) {
        throw Exception(
          'Set CLOUDINARY_UPLOAD_PRESET (unsigned preset in Cloudinary) for profile photos.',
        );
      }
      final url = await _uploadPhotoViaCloudinary(x.path);
      await _saveProfileImageUrl(url);
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Profile photo updated.'),
          behavior: SnackBarBehavior.floating,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e is Exception
                ? e.toString().replaceFirst('Exception: ', '')
                : e.toString(),
            maxLines: 10,
          ),
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 10),
        ),
      );
    } finally {
      if (mounted) setState(() => _uploadingPhoto = false);
    }
  }

  void _openEditSheet() {
    final fname =
        TextEditingController(text: widget.data['fname']?.toString() ?? '');
    final lname =
        TextEditingController(text: widget.data['lname']?.toString() ?? '');
    final phone = TextEditingController(
        text: widget.data['phone_number']?.toString() ?? '');

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (ctx) {
        return Padding(
          padding:
              EdgeInsets.only(bottom: MediaQuery.of(ctx).viewInsets.bottom),
          child: Container(
            margin: const EdgeInsets.all(12),
            padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius: BorderRadius.circular(20),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.12),
                  blurRadius: 24,
                  offset: const Offset(0, 8),
                ),
              ],
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Text(
                  'Edit profile',
                  style: GoogleFonts.poppins(
                      fontSize: 20, fontWeight: FontWeight.w800),
                ),
                const SizedBox(height: 16),
                TextField(
                  controller: fname,
                  decoration: _sheetDecoration('First name'),
                  textCapitalization: TextCapitalization.words,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: lname,
                  decoration: _sheetDecoration('Last name'),
                  textCapitalization: TextCapitalization.words,
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: phone,
                  decoration: _sheetDecoration('Contact number'),
                  keyboardType: TextInputType.phone,
                ),
                const SizedBox(height: 20),
                FilledButton(
                  onPressed: () async {
                    final fn = fname.text.trim();
                    final ln = lname.text.trim();
                    final ph = phone.text.trim();
                    if (fn.isEmpty) {
                      ScaffoldMessenger.of(ctx).showSnackBar(
                        const SnackBar(
                            content: Text('First name is required.')),
                      );
                      return;
                    }
                    try {
                      await FirebaseFirestore.instance
                          .collection('user')
                          .doc(widget.user.uid)
                          .update({
                        'fname': fn,
                        'lname': ln,
                        'phone_number': ph,
                      });
                      if (ctx.mounted) Navigator.pop(ctx);
                      if (context.mounted) {
                        ScaffoldMessenger.of(context).showSnackBar(
                          const SnackBar(
                            content: Text('Profile saved.'),
                            behavior: SnackBarBehavior.floating,
                          ),
                        );
                      }
                    } catch (e) {
                      if (ctx.mounted) {
                        ScaffoldMessenger.of(ctx).showSnackBar(
                          SnackBar(content: Text(e.toString())),
                        );
                      }
                    }
                  },
                  style: FilledButton.styleFrom(
                    backgroundColor: _kDeepBlue,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(14)),
                  ),
                  child: const Text('Save changes'),
                ),
              ],
            ),
          ),
        );
      },
    ).whenComplete(() {
      fname.dispose();
      lname.dispose();
      phone.dispose();
    });
  }

  static InputDecoration _sheetDecoration(String label) {
    return InputDecoration(
      labelText: label,
      filled: true,
      fillColor: const Color(0xFFF0F4F8),
      border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
    );
  }

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<User?>(
      stream: FirebaseAuth.instance.userChanges(),
      builder: (context, snapshot) {
        final authUser = FirebaseAuth.instance.currentUser;
        final firebaseEmailVerified = authUser?.emailVerified ?? false;
        final d = widget.data;
        final fname = d['fname']?.toString().trim() ?? '';
        final lname = d['lname']?.toString().trim() ?? '';
        final fullName =
            lname.isEmpty ? (fname.isEmpty ? 'User' : fname) : '$fname $lname';
        final phone = d['phone_number']?.toString() ?? '—';
        final email = widget.user.email ?? '—';
        final photoUrl = _profileImageUrlFromMap(d);
        final verified = _accountEmailVerified(d, firebaseEmailVerified);
        final statusLabel = _verificationLabel(d, firebaseEmailVerified);

        return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('orders')
              .where('userId', isEqualTo: widget.user.uid)
              .snapshots(),
          builder: (context, orderSnap) {
            final orderDocs = orderSnap.data?.docs ?? [];

            return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('request_orders')
                  .where('firebase_uid', isEqualTo: widget.user.uid)
                  .snapshots(),
              builder: (context, reqSnap) {
                final reqDocs = reqSnap.data?.docs ?? [];
                final stats = UserCompletedOrderStats.aggregateFromDocs(
                  requestOrderDocs: reqDocs,
                  legacyOrderDocs: orderDocs,
                  uid: widget.user.uid,
                );
                final history = <_ProfileHistoryEntry>[];
                final seenKeys = <String>{};

                void tryAdd(QueryDocumentSnapshot<Map<String, dynamic>> doc) {
                  final m = doc.data();
                  final statusRaw = (m['status'] ?? m['transit_status'] ?? '')
                      .toString()
                      .trim();
                  final statusLc = statusRaw.toLowerCase();
                  if (!_isTerminalProfileOrderStatus(statusLc)) return;
                  final key = _profileOrderNumberKey(m, doc.id);
                  if (seenKeys.contains(key)) return;
                  seenKeys.add(key);
                  final gallons = (m['gallons'] as num?)?.toInt() ??
                      (m['gallons_ordered'] as num?)?.toInt() ??
                      0;
                  final station = (m['station_name'] ?? m['stationName'] ?? '')
                      .toString()
                      .trim();
                  final label =
                      key.startsWith('#') ? 'Order $key' : 'Order #$key';
                  final bits = <String>[];
                  if (gallons > 0) bits.add('$gallons gal');
                  if (station.isNotEmpty) bits.add(station);
                  history.add(
                    _ProfileHistoryEntry(
                      sortAt: _profileHistorySortDate(m),
                      orderLabel: label,
                      detail: bits.isEmpty ? '—' : bits.join(' · '),
                      statusRaw: statusLc,
                    ),
                  );
                }

                for (final doc in reqDocs) {
                  tryAdd(doc);
                }
                for (final doc in orderDocs) {
                  tryAdd(doc);
                }
                history.sort((a, b) => b.sortAt.compareTo(a.sortAt));

                final showPreviewOnly = !_showFullOrderHistory &&
                    history.length > _kPreviewHistoryOrders;
                final visibleHistory = showPreviewOnly
                    ? history.take(_kPreviewHistoryOrders).toList()
                    : history;

                return ColoredBox(
                  color: DPColors.surfaceAlt,
                  child: SingleChildScrollView(
                    padding: const EdgeInsets.only(bottom: 32),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Padding(
                          padding: const EdgeInsets.fromLTRB(20, 10, 20, 4),
                          child: Text('Profile', style: DPText.h3()),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                          child: Container(
                            padding: const EdgeInsets.fromLTRB(18, 18, 12, 18),
                            decoration: BoxDecoration(
                              gradient: DPGradients.heroCard,
                              borderRadius: BorderRadius.circular(24),
                              boxShadow: DPShadows.hero,
                            ),
                            child: Stack(
                              children: [
                                Positioned(
                                  top: 0,
                                  right: 0,
                                  child: IconButton(
                                    tooltip: 'Edit profile',
                                    onPressed: _openEditSheet,
                                    icon: Icon(Icons.edit_rounded,
                                        color: Colors.orange.shade700,
                                        size: 22),
                                  ),
                                ),
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Stack(
                                      clipBehavior: Clip.none,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.all(3),
                                          decoration: BoxDecoration(
                                            shape: BoxShape.circle,
                                            border: Border.all(
                                                color: Colors.white
                                                    .withOpacity(0.85),
                                                width: 2),
                                          ),
                                          child: CircleAvatar(
                                            key: ValueKey(photoUrl),
                                            radius: 36,
                                            backgroundColor: Colors.white,
                                            backgroundImage:
                                                (photoUrl != null &&
                                                        photoUrl.isNotEmpty)
                                                    ? NetworkImage(photoUrl)
                                                    : null,
                                            child: (photoUrl == null ||
                                                    photoUrl.isEmpty)
                                                ? Icon(Icons.person_rounded,
                                                    size: 40,
                                                    color: Colors.grey.shade400)
                                                : null,
                                          ),
                                        ),
                                        Positioned(
                                          right: -2,
                                          bottom: 0,
                                          child: Material(
                                            color: _kBrandBlue,
                                            shape: const CircleBorder(),
                                            elevation: 3,
                                            child: InkWell(
                                              customBorder:
                                                  const CircleBorder(),
                                              onTap: _uploadingPhoto
                                                  ? null
                                                  : _pickAndUploadPhoto,
                                              child: Padding(
                                                padding:
                                                    const EdgeInsets.all(8),
                                                child: _uploadingPhoto
                                                    ? const SizedBox(
                                                        width: 18,
                                                        height: 18,
                                                        child:
                                                            CircularProgressIndicator(
                                                          strokeWidth: 2,
                                                          color: Colors.white,
                                                        ),
                                                      )
                                                    : const Icon(
                                                        Icons
                                                            .camera_alt_rounded,
                                                        color: Colors.white,
                                                        size: 18),
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                    const SizedBox(width: 14),
                                    Expanded(
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.only(right: 36),
                                        child: Column(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.start,
                                          children: [
                                            Text(
                                              fullName,
                                              style: DPText.h2(
                                                  color: Colors.white),
                                            ),
                                            const SizedBox(height: 4),
                                            Text(
                                              email,
                                              style: DPText.small(
                                                  color: Colors.white
                                                      .withOpacity(0.88)),
                                              maxLines: 2,
                                              overflow: TextOverflow.ellipsis,
                                            ),
                                            const SizedBox(height: 10),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 12,
                                                      vertical: 6),
                                              decoration: BoxDecoration(
                                                color: verified
                                                    ? Colors.white
                                                        .withOpacity(0.22)
                                                    : const Color(0xFFFFA726)
                                                        .withOpacity(0.35),
                                                borderRadius:
                                                    BorderRadius.circular(999),
                                                border: Border.all(
                                                  color: verified
                                                      ? Colors.white
                                                          .withOpacity(0.4)
                                                      : Colors.white54,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  Icon(
                                                    verified
                                                        ? Icons.verified_rounded
                                                        : Icons
                                                            .warning_amber_rounded,
                                                    color: Colors.white,
                                                    size: 16,
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Flexible(
                                                    child: Text(
                                                      verified
                                                          ? 'Verified Account'
                                                          : statusLabel,
                                                      style:
                                                          GoogleFonts.poppins(
                                                        color: Colors.white,
                                                        fontWeight:
                                                            FontWeight.w700,
                                                        fontSize: 12,
                                                      ),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ],
                            ),
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Expanded(
                                child: DPMetricCard(
                                  label: 'Gallons',
                                  value: '${stats.totalGallons}',
                                  icon: Icons.water_drop_rounded,
                                  tint: DPColors.blueAccent2,
                                ),
                              ),
                              const SizedBox(width: 10),
                              Expanded(
                                child: DPMetricCard(
                                  label: 'Completed',
                                  value: '${stats.completedOrderCount}',
                                  icon: Icons.inventory_2_rounded,
                                  tint: DPColors.success,
                                ),
                              ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Row(
                                crossAxisAlignment: CrossAxisAlignment.center,
                                children: [
                                  Expanded(
                                    child: Text(
                                      'Order history',
                                      style: GoogleFonts.poppins(
                                        fontSize: 17,
                                        fontWeight: FontWeight.w800,
                                        color: Colors.black87,
                                      ),
                                    ),
                                  ),
                                  if (history.length > _kPreviewHistoryOrders)
                                    GestureDetector(
                                      onTap: () => setState(() {
                                        _showFullOrderHistory =
                                            !_showFullOrderHistory;
                                      }),
                                      behavior: HitTestBehavior.opaque,
                                      child: Padding(
                                        padding: const EdgeInsets.symmetric(
                                          vertical: 4,
                                          horizontal: 4,
                                        ),
                                        child: Text(
                                          _showFullOrderHistory
                                              ? 'Show less'
                                              : 'See all',
                                          style: GoogleFonts.poppins(
                                            fontSize: 14,
                                            fontWeight: FontWeight.w400,
                                            color: Colors.grey.shade600,
                                          ),
                                        ),
                                      ),
                                    ),
                                ],
                              ),
                              const SizedBox(height: 12),
                              if (history.isEmpty)
                                DPCard(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 18, vertical: 22),
                                  radius: 16,
                                  child: Text(
                                    'No completed or unsuccessful orders yet. '
                                    'Delivered, returned, failed, and cancelled orders appear here.',
                                    style: GoogleFonts.poppins(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w500,
                                      color: Colors.grey.shade700,
                                      height: 1.4,
                                    ),
                                  ),
                                )
                              else
                                Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    for (var i = 0;
                                        i < visibleHistory.length;
                                        i++) ...[
                                      DPCard(
                                        padding: EdgeInsets.zero,
                                        radius: 16,
                                        child: _profileHistoryRow(
                                            visibleHistory[i]),
                                      ),
                                      if (i < visibleHistory.length - 1)
                                        const SizedBox(height: 10),
                                    ],
                                  ],
                                ),
                            ],
                          ),
                        ),
                        Padding(
                          padding: const EdgeInsets.fromLTRB(16, 22, 16, 0),
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              Text(
                                'Account details',
                                style: GoogleFonts.poppins(
                                  fontSize: 17,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.black87,
                                ),
                              ),
                              const SizedBox(height: 12),
                              DPCard(
                                padding: EdgeInsets.zero,
                                radius: 20,
                                child: Column(
                                  children: [
                                    _tile(Icons.alternate_email_rounded,
                                        'Email', email),
                                    const Divider(height: 1),
                                    _tile(Icons.phone_iphone_rounded,
                                        'Contact number', phone),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 12),
                              OutlinedButton.icon(
                                onPressed: _openEditSheet,
                                style: OutlinedButton.styleFrom(
                                  foregroundColor: _kDeepBlue,
                                  side: const BorderSide(color: _kBrandBlue),
                                  padding:
                                      const EdgeInsets.symmetric(vertical: 14),
                                  shape: RoundedRectangleBorder(
                                      borderRadius: BorderRadius.circular(14)),
                                  backgroundColor: Colors.white,
                                ),
                                icon: const Icon(Icons.edit_rounded, size: 22),
                                label: const Text('Edit name & contact number'),
                              ),
                              const SizedBox(height: 28),
                              FilledButton.icon(
                                onPressed: () =>
                                    FirebaseAuth.instance.signOut(),
                                style: dpPrimaryButtonStyle(
                                  background: DPColors.dangerSoft,
                                  foreground: DPColors.danger,
                                  radius: 14,
                                ),
                                icon: const Icon(Icons.logout_rounded),
                                label: const Text('Sign out'),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                );
              },
            );
          },
        );
      },
    );
  }
}

Widget _profileHistoryRow(_ProfileHistoryEntry e) {
  final chipColor = _profileHistoryStatusColor(e.statusRaw);
  final chipLabel = _profileHistoryStatusDisplay(e.statusRaw);
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _kBrandBlue.withOpacity(0.14),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(Icons.receipt_long_rounded, color: _kDeepBlue, size: 22),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                e.orderLabel,
                style: GoogleFonts.poppins(
                  fontSize: 15,
                  fontWeight: FontWeight.w700,
                  color: Colors.black87,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                e.detail,
                style: GoogleFonts.poppins(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: Colors.grey.shade600,
                  height: 1.3,
                ),
              ),
              const SizedBox(height: 8),
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                decoration: BoxDecoration(
                  color: chipColor.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: chipColor.withOpacity(0.35)),
                ),
                child: Text(
                  chipLabel,
                  style: GoogleFonts.poppins(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w700,
                    color: chipColor,
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}

Widget _tile(IconData icon, String label, String value) {
  return Padding(
    padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
    child: Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Container(
          padding: const EdgeInsets.all(10),
          decoration: BoxDecoration(
            color: _kBrandBlue.withOpacity(0.2),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Icon(icon, color: _kDeepBlue, size: 22),
        ),
        const SizedBox(width: 14),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                label,
                style: GoogleFonts.poppins(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade600,
                  letterSpacing: 0.2,
                ),
              ),
              const SizedBox(height: 4),
              SelectableText(
                value,
                style: GoogleFonts.poppins(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                  color: Colors.black87,
                  height: 1.3,
                ),
              ),
            ],
          ),
        ),
      ],
    ),
  );
}
