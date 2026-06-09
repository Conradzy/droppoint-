import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import 'droppoint_theme.dart';
import 'station_schedule_utils.dart';

const Color _kBrandBlue = Color(0xFF73ADD2);
const Color _kCoral = Color(0xFFFF7F6B);

String _formatPhoneForDisplay(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty) return '—';
  final digits = s.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 11) {
    return '${digits.substring(0, 4)} ${digits.substring(4, 7)} ${digits.substring(7)}';
  }
  return s;
}

/// Product imagery (Order Now / shop).
const String kProductGallonImageUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774124741/Gemini_Generated_Image_uwhewuuwhewuuwhe_jhnkis.png';
const String kProductBottleImageUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774124739/Gemini_Generated_Image_6abfnu6abfnu6abf_wgicdw.png';

/// Next sequential request id (stored in app_meta).
Future<int> getNextRequestId() async {
  final counterRef =
      FirebaseFirestore.instance.collection('app_meta').doc('request_order_counters');
  return FirebaseFirestore.instance.runTransaction((transaction) async {
    final snapshot = await transaction.get(counterRef);
    final lastId = (snapshot.data()?['last_req_id'] as num?)?.toInt() ?? 0;
    final nextId = lastId + 1;
    transaction.set(counterRef, {'last_req_id': nextId}, SetOptions(merge: true));
    return nextId;
  });
}

class StationShopScreen extends StatefulWidget {
  const StationShopScreen({
    super.key,
    required this.station,
    required this.stationDocId,
  });

  final Map<String, dynamic> station;
  final String stationDocId;

  @override
  State<StationShopScreen> createState() => _StationShopScreenState();
}

class _StationShopScreenState extends State<StationShopScreen> {
  int _cartGallons = 0;
  int _cartBottles = 0;

  double get _gallonPrice =>
      (widget.station['pricePerGallon'] as num?)?.toDouble() ?? 30;
  double get _bottlePrice =>
      (widget.station['bottlePrice'] as num?)?.toDouble() ??
      ((_gallonPrice * 0.35).clamp(15.0, 45.0));
  double get _deliveryFee =>
      (widget.station['deliveryFee'] as num?)?.toDouble() ?? 35;

  List<String> get _imageUrls => (widget.station['imageUrls'] as List<dynamic>? ?? [])
      .map((e) => e.toString())
      .where((e) => e.startsWith('http'))
      .toList();

  String get _heroImage => _imageUrls.isNotEmpty ? _imageUrls.first : '';

  String get _stationName => widget.station['name']?.toString() ?? 'Water Station';
  double get _rating => (widget.station['rating'] as num?)?.toDouble() ?? 0;
  int get _reviewHint => (widget.station['reviewCount'] as num?)?.toInt() ?? 120;

  int get _cartCount => _cartGallons + _cartBottles;

  double get _subtotal => _cartGallons * _gallonPrice + _cartBottles * _bottlePrice;
  double get _total => _subtotal + (_subtotal > 0 ? _deliveryFee : 0);

  void _openGallonQuantity() {
    int qty = _cartGallons > 0 ? _cartGallons : 1;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Water gallon',
                    style: TextStyle(
                      fontSize: 20,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF111111),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'PHP ${_gallonPrice.toStringAsFixed(2)} each',
                    style: const TextStyle(color: Color(0xFF424242), fontSize: 14),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton.filled(
                        style: IconButton.styleFrom(backgroundColor: _kBrandBlue),
                        onPressed: () => setModalState(() {
                          if (qty > 1) qty--;
                        }),
                        icon: const Icon(Icons.remove, color: Colors.black),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          '$qty',
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF111111),
                          ),
                        ),
                      ),
                      IconButton.filled(
                        style: IconButton.styleFrom(backgroundColor: _kBrandBlue),
                        onPressed: () => setModalState(() => qty++),
                        icon: const Icon(Icons.add, color: Colors.black),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.black,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                      onPressed: () {
                        setState(() => _cartGallons = qty);
                        Navigator.pop(context);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('$qty gallon(s) added to cart')),
                        );
                      },
                      child: Text(
                        'Add to cart · PHP ${(qty * _gallonPrice).toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _openBottleQuantity() {
    int qty = _cartBottles > 0 ? _cartBottles : 1;
    showModalBottomSheet<void>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Text(
                    'Water bottle',
                    style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800, color: Color(0xFF111111)),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'PHP ${_bottlePrice.toStringAsFixed(2)} each',
                    style: const TextStyle(color: Color(0xFF424242), fontSize: 14),
                  ),
                  const SizedBox(height: 20),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      IconButton.filled(
                        style: IconButton.styleFrom(backgroundColor: _kBrandBlue),
                        onPressed: () => setModalState(() {
                          if (qty > 1) qty--;
                        }),
                        icon: const Icon(Icons.remove, color: Colors.black),
                      ),
                      Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 24),
                        child: Text(
                          '$qty',
                          style: const TextStyle(
                            fontSize: 28,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF111111),
                          ),
                        ),
                      ),
                      IconButton.filled(
                        style: IconButton.styleFrom(backgroundColor: _kBrandBlue),
                        onPressed: () => setModalState(() => qty++),
                        icon: const Icon(Icons.add, color: Colors.black),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  SizedBox(
                    width: double.infinity,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: Colors.black,
                        foregroundColor: Colors.white,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(24),
                        ),
                      ),
                      onPressed: () {
                        setState(() => _cartBottles = qty);
                        Navigator.pop(context);
                        ScaffoldMessenger.of(context).showSnackBar(
                          SnackBar(content: Text('$qty bottle(s) added to cart')),
                        );
                      },
                      child: Text(
                        'Add to cart · PHP ${(qty * _bottlePrice).toStringAsFixed(2)}',
                        style: const TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                ],
              ),
            );
          },
        );
      },
    );
  }

  void _openCart() {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: const Color(0xFFF8FAFC),
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (ctx) {
        return StatefulBuilder(
          builder: (context, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 20,
                right: 20,
                top: 12,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 24,
              ),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                    decoration: BoxDecoration(
                      color: _kBrandBlue.withOpacity(0.35),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(color: Colors.black.withOpacity(0.06)),
                    ),
                    child: Row(
                      children: [
                        const Icon(Icons.storefront_rounded, color: Color(0xFF111827), size: 22),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              const Text(
                                'Purchasing from',
                                style: TextStyle(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w600,
                                  color: Color(0xFF4B5563),
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                _stationName,
                                style: const TextStyle(
                                  fontSize: 16,
                                  fontWeight: FontWeight.w800,
                                  color: Color(0xFF0F172A),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      const Text(
                        'Your cart',
                        style: TextStyle(
                          fontSize: 22,
                          fontWeight: FontWeight.w800,
                          color: Color(0xFF0D1117),
                        ),
                      ),
                      const Spacer(),
                      TextButton(
                        onPressed: () {
                          setState(() {
                            _cartGallons = 0;
                            _cartBottles = 0;
                          });
                          setModalState(() {});
                        },
                        child: const Text(
                          'Clear all',
                          style: TextStyle(
                            color: Color(0xFFB91C1C),
                            fontWeight: FontWeight.w700,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    'Items below are for $_stationName only.',
                    style: const TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Color(0xFF4B5563),
                    ),
                  ),
                  const SizedBox(height: 16),
                  if (_cartGallons == 0 && _cartBottles == 0)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 28),
                      child: Center(
                        child: Text(
                          'Cart is empty',
                          style: TextStyle(
                            color: Color(0xFF6B7280),
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    )
                  else ...[
                    if (_cartGallons > 0)
                      _cartLineCard(
                        title: 'Purified water (gallon)',
                        orderedFromLabel: _stationName,
                        unitPrice: _gallonPrice,
                        quantity: _cartGallons,
                        onMinus: () {
                          setState(() {
                            if (_cartGallons > 0) _cartGallons--;
                          });
                          setModalState(() {});
                        },
                        onPlus: () {
                          setState(() => _cartGallons++);
                          setModalState(() {});
                        },
                        onRemove: () {
                          setState(() => _cartGallons = 0);
                          setModalState(() {});
                        },
                      ),
                    if (_cartBottles > 0) const SizedBox(height: 12),
                    if (_cartBottles > 0)
                      _cartLineCard(
                        title: 'Drinking water (bottle)',
                        orderedFromLabel: _stationName,
                        unitPrice: _bottlePrice,
                        quantity: _cartBottles,
                        onMinus: () {
                          setState(() {
                            if (_cartBottles > 0) _cartBottles--;
                          });
                          setModalState(() {});
                        },
                        onPlus: () {
                          setState(() => _cartBottles++);
                          setModalState(() {});
                        },
                        onRemove: () {
                          setState(() => _cartBottles = 0);
                          setModalState(() {});
                        },
                      ),
                    const SizedBox(height: 16),
                    Container(
                      padding: const EdgeInsets.all(16),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(14),
                        border: Border.all(color: const Color(0xFFE5E7EB)),
                      ),
                      child: Column(
                        children: [
                          _cartSummaryRow(
                            'Delivery fee',
                            _subtotal > 0 ? 'PHP ${_deliveryFee.toStringAsFixed(2)}' : '—',
                          ),
                          const Divider(height: 20, color: Color(0xFFE5E7EB)),
                          _cartSummaryRow(
                            'Total',
                            'PHP ${_total.toStringAsFixed(2)}',
                            isTotal: true,
                          ),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: _kBrandBlue,
                          foregroundColor: const Color(0xFF111111),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        onPressed: _subtotal <= 0
                            ? null
                            : () {
                                Navigator.pop(ctx);
                                Navigator.push<bool>(
                                  context,
                                  MaterialPageRoute<bool>(
                                    builder: (_) => _CheckoutScreen(
                                      stationName: _stationName,
                                      stationDocId: widget.stationDocId,
                                      gallons: _cartGallons,
                                      bottles: _cartBottles,
                                      gallonPrice: _gallonPrice,
                                      bottlePrice: _bottlePrice,
                                      deliveryFee: _deliveryFee,
                                    ),
                                  ),
                                ).then((ok) {
                                  if (ok == true && mounted) {
                                    setState(() {
                                      _cartGallons = 0;
                                      _cartBottles = 0;
                                    });
                                    Navigator.pop(context);
                                  }
                                });
                              },
                        child: const Text(
                          'Checkout',
                          style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            );
          },
        );
      },
    );
  }

  Widget _cartLineCard({
    required String title,
    required String orderedFromLabel,
    required double unitPrice,
    required int quantity,
    required VoidCallback onMinus,
    required VoidCallback onPlus,
    required VoidCallback onRemove,
  }) {
    final lineTotal = quantity * unitPrice;
    return Container(
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: const Color(0xFFE5E7EB)),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.04),
            blurRadius: 8,
            offset: const Offset(0, 2),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      title,
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Color(0xFF111827),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Ordered from: $orderedFromLabel',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                        color: Color(0xFF4B5563),
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'PHP ${unitPrice.toStringAsFixed(2)} each',
                      style: const TextStyle(
                        fontSize: 13,
                        color: Color(0xFF6B7280),
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
              ),
              IconButton(
                onPressed: onRemove,
                icon: const Icon(Icons.delete_outline, color: Color(0xFFB91C1C)),
                tooltip: 'Remove',
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              const Text(
                'Qty',
                style: TextStyle(
                  fontWeight: FontWeight.w700,
                  color: Color(0xFF374151),
                  fontSize: 14,
                ),
              ),
              const Spacer(),
              IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: _kBrandBlue,
                  minimumSize: const Size(40, 40),
                ),
                onPressed: quantity > 0 ? onMinus : null,
                icon: const Icon(Icons.remove, color: Color(0xFF111111), size: 20),
              ),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 16),
                child: Text(
                  '$quantity',
                  style: const TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF111827),
                  ),
                ),
              ),
              IconButton.filled(
                style: IconButton.styleFrom(
                  backgroundColor: _kBrandBlue,
                  minimumSize: const Size(40, 40),
                ),
                onPressed: onPlus,
                icon: const Icon(Icons.add, color: Color(0xFF111111), size: 20),
              ),
            ],
          ),
          const SizedBox(height: 10),
          Align(
            alignment: Alignment.centerRight,
            child: Text(
              'Line total: PHP ${lineTotal.toStringAsFixed(2)}',
              style: const TextStyle(
                fontSize: 15,
                fontWeight: FontWeight.w800,
                color: Color(0xFF0F172A),
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _cartSummaryRow(String label, String value, {bool isTotal = false}) {
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: isTotal ? 17 : 15,
            fontWeight: isTotal ? FontWeight.w800 : FontWeight.w600,
            color: isTotal ? const Color(0xFF111827) : const Color(0xFF374151),
          ),
        ),
        Text(
          value,
          style: TextStyle(
            fontSize: isTotal ? 18 : 15,
            fontWeight: FontWeight.w800,
            color: isTotal ? const Color(0xFF0F172A) : const Color(0xFF1F2937),
          ),
        ),
      ],
    );
  }

  String get _phoneDisplay => _formatPhoneForDisplay(
        widget.station['phone']?.toString() ??
            widget.station['phone_number']?.toString() ??
            widget.station['contact']?.toString(),
      );

  @override
  Widget build(BuildContext context) {
    final address = widget.station['address']?.toString() ?? 'Panabo City';

    return Scaffold(
      backgroundColor: const Color(0xFFF0F4F8),
      body: CustomScrollView(
        slivers: [
          SliverAppBar(
            pinned: true,
            elevation: 0,
            backgroundColor: Colors.transparent,
            flexibleSpace: Container(
              decoration: const BoxDecoration(
                gradient: DPGradients.heroCard,
              ),
            ),
            leading: IconButton(
              icon: const Icon(Icons.arrow_back, color: Colors.white),
              onPressed: () => Navigator.pop(context),
            ),
            title: Text(
              'DropPoint',
              style: DPText.h4(color: Colors.white),
            ),
            centerTitle: true,
            actions: [
              Stack(
                clipBehavior: Clip.none,
                children: [
                  IconButton(
                    onPressed: _openCart,
                    icon: const Icon(Icons.shopping_cart_outlined, color: Colors.white),
                  ),
                  if (_cartCount > 0)
                    Positioned(
                      right: 6,
                      top: 6,
                      child: Container(
                        padding: const EdgeInsets.all(5),
                        decoration: const BoxDecoration(
                          color: Color(0xFFDC2626),
                          shape: BoxShape.circle,
                        ),
                        child: Text(
                          '$_cartCount',
                          style: const TextStyle(
                            color: Colors.white,
                            fontSize: 10,
                            fontWeight: FontWeight.w800,
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(width: 8),
            ],
          ),
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 0, 0, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (!dpStationIsOpenNow())
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          color: const Color(0xFFFFF4EC),
                          borderRadius: BorderRadius.circular(14),
                          border: Border.all(color: const Color(0xFFFFCCBC)),
                        ),
                        child: Padding(
                          padding: const EdgeInsets.all(14),
                          child: Row(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Icon(Icons.schedule_rounded,
                                  color: Colors.deepOrange.shade800, size: 22),
                              const SizedBox(width: 12),
                              Expanded(
                                child: Text(
                                  'Closed now · Schedule delivery during $kStationHoursDisplayLabel. '
                                  'Your slot must be at least $kStationScheduleMinLeadMinutes minutes from the current time.',
                                  style: TextStyle(
                                    fontSize: 13.5,
                                    fontWeight: FontWeight.w600,
                                    height: 1.38,
                                    color: Colors.black.withOpacity(0.82),
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),
                      ),
                    ),
                  _WelcomeStationHeader(
                    stationName: _stationName,
                    address: address,
                    phone: _phoneDisplay,
                    rating: _rating,
                    reviewPlus: _reviewHint,
                    deliveryLabel: 'Est. 25–35 min',
                    bannerImageUrl: _heroImage,
                    verified: widget.station['verified'] == true,
                    promoText: _deliveryFee > 0
                        ? 'Delivery from PHP ${_deliveryFee.toStringAsFixed(0)} · Pure & clear water'
                        : 'Delivery available',
                  ),
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 8, 16, 0),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Text(
                          'Products',
                          style: TextStyle(
                            fontSize: 22,
                            fontWeight: FontWeight.w800,
                            color: Color(0xFF111827),
                          ),
                        ),
                        const SizedBox(height: 6),
                        Text(
                          'Tap an item to choose quantity and add to your cart.',
                          style: TextStyle(
                            fontSize: 14,
                            color: Colors.grey.shade700,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                        const SizedBox(height: 16),
                        _ProductCard(
                          imageUrl: kProductGallonImageUrl,
                          title: 'Purified water (gallon)',
                          merchantLine: _stationName,
                          rating: _rating,
                          reviewCount: _reviewHint,
                          promoText:
                              'Refill · ${widget.station['waterQuality'] ?? 'Quality assured'}',
                          priceLabel: 'PHP ${_gallonPrice.toStringAsFixed(2)}',
                          onTap: _openGallonQuantity,
                        ),
                        const SizedBox(height: 14),
                        _ProductCard(
                          imageUrl: kProductBottleImageUrl,
                          title: 'Drinking water (bottle)',
                          merchantLine: _stationName,
                          rating: _rating,
                          reviewCount: _reviewHint,
                          promoText: '500ml · ready to drink',
                          priceLabel: 'PHP ${_bottlePrice.toStringAsFixed(2)}',
                          onTap: _openBottleQuantity,
                        ),
                        const SizedBox(height: 32),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Welcome block at top of shop (presentable header); products follow below.
class _WelcomeStationHeader extends StatelessWidget {
  const _WelcomeStationHeader({
    required this.stationName,
    required this.address,
    required this.phone,
    required this.rating,
    required this.reviewPlus,
    required this.deliveryLabel,
    required this.bannerImageUrl,
    required this.verified,
    required this.promoText,
  });

  final String stationName;
  final String address;
  final String phone;
  final double rating;
  final int reviewPlus;
  final String deliveryLabel;
  final String bannerImageUrl;
  final bool verified;
  final String promoText;

  @override
  Widget build(BuildContext context) {
    final filled = rating.floor().clamp(0, 5);
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Container(
          width: double.infinity,
          decoration: const BoxDecoration(
            gradient: DPGradients.brand,
          ),
          child: SafeArea(
            bottom: false,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(20, 20, 20, 24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                    decoration: BoxDecoration(
                      color: Colors.white.withOpacity(0.22),
                      borderRadius: BorderRadius.circular(20),
                    ),
                    child: Text(
                      'Welcome from $stationName',
                      style: const TextStyle(
                        color: Colors.white,
                        fontWeight: FontWeight.w700,
                        fontSize: 12,
                        letterSpacing: 0.2,
                        height: 1.25,
                      ),
                      maxLines: 3,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                  const SizedBox(height: 14),
                  Text(
                    stationName,
                    style: const TextStyle(
                      fontSize: 26,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                      height: 1.15,
                    ),
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Icon(Icons.location_on_outlined, color: Colors.white, size: 18),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          address,
                          style: TextStyle(
                            color: Colors.white.withOpacity(0.95),
                            fontSize: 14,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    children: [
                      const Icon(Icons.phone_in_talk_outlined, color: Colors.white, size: 18),
                      const SizedBox(width: 6),
                      Text(
                        phone,
                        style: TextStyle(
                          color: Colors.white.withOpacity(0.95),
                          fontSize: 15,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.2,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 14),
                  Wrap(
                    spacing: 10,
                    runSpacing: 8,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      if (verified)
                        Container(
                          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.25),
                            borderRadius: BorderRadius.circular(8),
                          ),
                          child: const Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Icon(Icons.verified, color: Colors.white, size: 16),
                              SizedBox(width: 4),
                              Text(
                                'Verified station',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          ...List.generate(
                            5,
                            (i) => Icon(
                              Icons.star_rounded,
                              size: 20,
                              color: i < filled ? Colors.amber.shade200 : Colors.white24,
                            ),
                          ),
                          const SizedBox(width: 6),
                          Text(
                            '${rating.toStringAsFixed(1)} · $reviewPlus+ reviews',
                            style: TextStyle(
                              color: Colors.white.withOpacity(0.95),
                              fontWeight: FontWeight.w600,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Text(
                    promoText,
                    style: TextStyle(
                      color: Colors.white.withOpacity(0.92),
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                      height: 1.35,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
        if (bannerImageUrl.isNotEmpty)
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: AspectRatio(
                aspectRatio: 2 / 1,
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image.network(
                      bannerImageUrl,
                      fit: BoxFit.cover,
                      errorBuilder: (_, __, ___) => Container(
                        color: const Color(0xFFE2E8F0),
                        child: const Icon(Icons.store, color: Colors.black26, size: 48),
                      ),
                    ),
                    Positioned(
                      left: 12,
                      bottom: 12,
                      child: Container(
                        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.white,
                          borderRadius: BorderRadius.circular(20),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.12),
                              blurRadius: 8,
                            ),
                          ],
                        ),
                        child: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Icon(Icons.schedule, size: 16, color: Colors.grey.shade800),
                            const SizedBox(width: 6),
                            Text(
                              deliveryLabel,
                              style: const TextStyle(
                                fontWeight: FontWeight.w800,
                                fontSize: 13,
                                color: Color(0xFF111827),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ProductCard extends StatelessWidget {
  const _ProductCard({
    required this.imageUrl,
    required this.title,
    required this.merchantLine,
    required this.rating,
    required this.reviewCount,
    required this.promoText,
    required this.priceLabel,
    required this.onTap,
  });

  final String imageUrl;
  final String title;
  final String merchantLine;
  final double rating;
  final int reviewCount;
  final String promoText;
  final String priceLabel;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) {
    return DPCard(
      radius: 20,
      padding: EdgeInsets.zero,
      onTap: onTap,
      child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            AspectRatio(
              aspectRatio: 16 / 10,
              child: Stack(
                fit: StackFit.expand,
                children: [
                  imageUrl.isNotEmpty
                      ? Image.network(
                          imageUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: const Color(0xFFE8E8E8),
                            child: const Icon(Icons.water_drop, size: 56, color: Colors.black26),
                          ),
                        )
                      : Container(
                          color: const Color(0xFFE8E8E8),
                          child: const Icon(Icons.water_drop, size: 56, color: Colors.black26),
                        ),
                  Positioned(
                    left: 10,
                    bottom: 10,
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                      decoration: BoxDecoration(
                        color: Colors.white,
                        borderRadius: BorderRadius.circular(20),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(Icons.schedule, size: 15, color: Colors.grey.shade700),
                          const SizedBox(width: 4),
                          const Text(
                            '25 min',
                            style: TextStyle(fontWeight: FontWeight.w700, fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 12, 14, 14),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    title,
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFF111827),
                    ),
                  ),
                  const SizedBox(height: 6),
                  Row(
                    children: [
                      Icon(Icons.store_mall_directory_outlined, size: 16, color: Colors.orange.shade800),
                      const SizedBox(width: 4),
                      Expanded(
                        child: Text(
                          merchantLine,
                          style: const TextStyle(
                            fontSize: 13,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF374151),
                          ),
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        '${rating.toStringAsFixed(1)} ',
                        style: const TextStyle(
                          fontWeight: FontWeight.w800,
                          fontSize: 13,
                          color: Color(0xFF111827),
                        ),
                      ),
                      const Icon(Icons.star, color: Colors.amber, size: 16),
                      Text(
                        ' ($reviewCount+)',
                        style: const TextStyle(color: Color(0xFF6B7280), fontSize: 12),
                      ),
                    ],
                  ),
                  const SizedBox(height: 8),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      Expanded(
                        child: Text(
                          promoText,
                          style: const TextStyle(
                            color: _kCoral,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
                        decoration: BoxDecoration(
                          color: Colors.black,
                          borderRadius: BorderRadius.circular(22),
                        ),
                        child: Text(
                          priceLabel,
                          style: const TextStyle(
                            color: Colors.white,
                            fontWeight: FontWeight.w800,
                            fontSize: 14,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
    );
  }
}

class _CheckoutScreen extends StatefulWidget {
  const _CheckoutScreen({
    required this.stationName,
    required this.stationDocId,
    required this.gallons,
    required this.bottles,
    required this.gallonPrice,
    required this.bottlePrice,
    required this.deliveryFee,
  });

  final String stationName;
  final String stationDocId;
  final int gallons;
  final int bottles;
  final double gallonPrice;
  final double bottlePrice;
  final double deliveryFee;

  @override
  State<_CheckoutScreen> createState() => _CheckoutScreenState();
}

class _CheckoutScreenState extends State<_CheckoutScreen> {
  final _addressController = TextEditingController();
  final _spDetailsController = TextEditingController();
  DateTime? _deliveryDate;
  TimeOfDay? _deliveryTime;
  String _paymentMethod = 'cod'; // cod | online
  bool _submitting = false;

  /// Stored in Firestore as 12-hour time with AM/PM (e.g. `9:05 AM`, `12:30 PM`).
  String _preferredTimeSlotForDatabase(TimeOfDay t) {
    final h12 = t.hourOfPeriod;
    final m = t.minute.toString().padLeft(2, '0');
    final period = t.period == DayPeriod.am ? 'AM' : 'PM';
    return '$h12:$m $period';
  }

  double get _subtotal =>
      widget.gallons * widget.gallonPrice + widget.bottles * widget.bottlePrice;
  double get _total => _subtotal + widget.deliveryFee;

  @override
  void dispose() {
    _addressController.dispose();
    _spDetailsController.dispose();
    super.dispose();
  }

  @override
  void initState() {
    super.initState();
    final first = dpSuggestedFirstDeliverySlot();
    _deliveryDate = DateTime(first.year, first.month, first.day);
    _deliveryTime = TimeOfDay(hour: first.hour, minute: first.minute);
    _loadUserAddress();
  }

  void _validateAndAdjustSchedule({bool notifyUser = false}) {
    if (_deliveryDate == null || _deliveryTime == null) return;
    final slot = DateTime(
      _deliveryDate!.year,
      _deliveryDate!.month,
      _deliveryDate!.day,
      _deliveryTime!.hour,
      _deliveryTime!.minute,
    );
    if (dpIsAllowedDeliverySlot(slot)) return;
    final fixed = dpSuggestedFirstDeliverySlot();
    setState(() {
      _deliveryDate = DateTime(fixed.year, fixed.month, fixed.day);
      _deliveryTime = TimeOfDay(hour: fixed.hour, minute: fixed.minute);
    });
    if (notifyUser && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Delivery must be during $kStationHoursDisplayLabel and at least $kStationScheduleMinLeadMinutes minutes from now. Adjusted to the nearest valid time.',
          ),
        ),
      );
    }
  }

  Future<void> _loadUserAddress() async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;
    final doc = await FirebaseFirestore.instance.collection('user').doc(user.uid).get();
    final data = doc.data();
    if (data == null) return;
    final lat = data['latitude'];
    final lng = data['longitude'];
    final label = data['locationLabel']?.toString();
    if (label != null && label.isNotEmpty) {
      _addressController.text = label;
    } else if (lat != null && lng != null) {
      _addressController.text = 'Lat: $lat, Lng: $lng';
    }
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final first = DateTime(now.year, now.month, now.day);
    final picked = await showDatePicker(
      context: context,
      initialDate: _deliveryDate ?? first,
      firstDate: first,
      lastDate: DateTime(now.year + 1),
    );
    if (picked != null) {
      setState(() => _deliveryDate = picked);
      _validateAndAdjustSchedule(notifyUser: true);
    }
  }

  Future<void> _pickTime() async {
    final picked = await showTimePicker(
      context: context,
      initialTime: _deliveryTime ?? const TimeOfDay(hour: 9, minute: 0),
      helpText: 'Choose delivery time',
      cancelText: 'Cancel',
      confirmText: 'OK',
      builder: (context, child) {
        return Theme(
          data: Theme.of(context).copyWith(
            colorScheme: ColorScheme.light(
              primary: _kBrandBlue,
              onPrimary: Colors.black87,
              onSurface: const Color(0xFF111111),
            ),
          ),
          child: child!,
        );
      },
    );
    if (picked != null) {
      setState(() => _deliveryTime = picked);
      _validateAndAdjustSchedule(notifyUser: true);
    }
  }

  Future<void> _submitOrder() async {
    final address = _addressController.text.trim();
    if (address.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter delivery address details.')),
      );
      return;
    }
    if (_deliveryDate == null || _deliveryTime == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Select delivery date and preferred time.')),
      );
      return;
    }

    final slot = DateTime(
      _deliveryDate!.year,
      _deliveryDate!.month,
      _deliveryDate!.day,
      _deliveryTime!.hour,
      _deliveryTime!.minute,
    );
    if (!dpIsAllowedDeliverySlot(slot)) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            'Delivery must fall within $kStationHoursDisplayLabel and be at least $kStationScheduleMinLeadMinutes minutes from now.',
          ),
        ),
      );
      return;
    }

    final authUser = FirebaseAuth.instance.currentUser;
    if (authUser == null) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('You must be logged in.')),
      );
      return;
    }

    setState(() => _submitting = true);
    try {
      final userDoc = await FirebaseFirestore.instance
          .collection('user')
          .doc(authUser.uid)
          .get();
      final userData = userDoc.data() ?? {};
      final userIdNum = (userData['user_id'] as num?)?.toInt();
      if (userIdNum == null) {
        throw Exception('User profile missing user_id. Please re-register or contact support.');
      }

      final reqId = await getNextRequestId();
      final deliveryTs = Timestamp.fromDate(
        DateTime(
          _deliveryDate!.year,
          _deliveryDate!.month,
          _deliveryDate!.day,
        ),
      );

      await FirebaseFirestore.instance.collection('request_orders').add({
        'req_id': reqId,
        'user_id': userIdNum,
        'station_id': widget.stationDocId,
        'station_name': widget.stationName,
        'gallons_ordered': widget.gallons,
        'bottled_qty': widget.bottles,
        'total_amount': _total,
        'payment_method': _paymentMethod,
        'payment_status': 'pending',
        'transit_status': 'pending',
        'order_timestamp': FieldValue.serverTimestamp(),
        'preferred_delivery_date': deliveryTs,
        'preferred_time_slot': _preferredTimeSlotForDatabase(_deliveryTime!),
        'address_details': address,
        'Spdetails': _spDetailsController.text.trim(),
        'firebase_uid': authUser.uid,
      });

      if (!mounted) return;
      final msg = _paymentMethod == 'online'
          ? 'Order #$reqId placed. Complete payment using the QR code or number.'
          : 'Order #$reqId placed. Pay on delivery (COD).';
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      Navigator.of(context).pop<bool>(true);
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.toString())),
        );
      }
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final dateStr = _deliveryDate != null
        ? DateFormat('EEE, MMM d, yyyy').format(_deliveryDate!)
        : 'Select date';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Checkout'),
        backgroundColor: Colors.white,
        foregroundColor: Colors.black,
        elevation: 0,
      ),
      backgroundColor: const Color(0xFFF5F5F5),
      body: Theme(
        data: Theme.of(context).copyWith(
          listTileTheme: const ListTileThemeData(
            titleTextStyle: TextStyle(
              color: Color(0xFF111111),
              fontSize: 16,
              fontWeight: FontWeight.w700,
            ),
            subtitleTextStyle: TextStyle(
              color: Color(0xFF111111),
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
          ),
          radioTheme: RadioThemeData(
            fillColor: MaterialStateProperty.resolveWith((states) {
              if (states.contains(MaterialState.selected)) {
                return const Color(0xFF111111);
              }
              return Colors.black54;
            }),
          ),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
            const Text(
              'Delivery',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Color(0xFF111111),
              ),
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _addressController,
              maxLines: 2,
              minLines: 2,
              style: const TextStyle(color: Color(0xFF111111)),
              decoration: InputDecoration(
                hintText: 'Full delivery address',
                hintStyle: TextStyle(color: Colors.grey.shade600),
                filled: true,
                fillColor: Colors.white,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 12),
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: _spDetailsController,
              maxLines: 4,
              minLines: 2,
              style: const TextStyle(color: Color(0xFF111111)),
              decoration: InputDecoration(
                labelText: 'Location details (optional)',
                alignLabelWithHint: true,
                hintText:
                    'Landmarks, gate codes, floor/unit, or other notes so we can find you',
                hintStyle: TextStyle(color: Colors.grey.shade600, fontSize: 13),
                labelStyle: const TextStyle(
                  color: Color(0xFF111111),
                  fontWeight: FontWeight.w600,
                ),
                floatingLabelStyle: const TextStyle(color: Color(0xFF111111)),
                filled: true,
                fillColor: Colors.white,
                border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
              ),
            ),
            const SizedBox(height: 16),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Delivery date',
                style: TextStyle(
                  color: Color(0xFF111111),
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  dateStr,
                  style: const TextStyle(
                    color: Color(0xFF111111),
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
              ),
              trailing: const Icon(Icons.calendar_today, color: Color(0xFF111111)),
              onTap: _pickDate,
            ),
            ListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text(
                'Preferred delivery time',
                style: TextStyle(
                  color: Color(0xFF111111),
                  fontWeight: FontWeight.w700,
                  fontSize: 16,
                ),
              ),
              subtitle: Padding(
                padding: const EdgeInsets.only(top: 4),
                child: Text(
                  _deliveryTime == null
                      ? 'Tap to choose a time'
                      : _deliveryTime!.format(context),
                  style: const TextStyle(
                    color: Color(0xFF111111),
                    fontWeight: FontWeight.w600,
                    fontSize: 15,
                  ),
                ),
              ),
              trailing: const Icon(Icons.schedule_rounded, color: Color(0xFF111111)),
              onTap: _pickTime,
            ),
            const SizedBox(height: 24),
            const Text(
              'Payment',
              style: TextStyle(
                fontSize: 18,
                fontWeight: FontWeight.w800,
                color: Color(0xFF111111),
              ),
            ),
            const SizedBox(height: 8),
            RadioListTile<String>(
              title: const Text(
                'Cash on delivery (COD)',
                style: TextStyle(
                  color: Color(0xFF111111),
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                ),
              ),
              value: 'cod',
              groupValue: _paymentMethod,
              onChanged: (v) => setState(() => _paymentMethod = v!),
            ),
            RadioListTile<String>(
              title: const Text(
                'Online (QR / number)',
                style: TextStyle(
                  color: Color(0xFF111111),
                  fontWeight: FontWeight.w600,
                  fontSize: 16,
                ),
              ),
              value: 'online',
              groupValue: _paymentMethod,
              onChanged: (v) => setState(() => _paymentMethod = v!),
            ),
            if (_paymentMethod == 'online') ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(16),
                decoration: BoxDecoration(
                  color: Colors.white,
                  borderRadius: BorderRadius.circular(14),
                  border: Border.all(color: Colors.black12),
                ),
                child: Column(
                  children: [
                    const Text(
                      'Scan to pay (GCash / Maya)',
                      style: TextStyle(fontWeight: FontWeight.w700),
                    ),
                    const SizedBox(height: 12),
                    Container(
                      width: 140,
                      height: 140,
                      decoration: BoxDecoration(
                        color: Colors.grey.shade200,
                        borderRadius: BorderRadius.circular(12),
                      ),
                      child: Icon(Icons.qr_code_2, size: 100, color: Colors.grey.shade700),
                    ),
                    const SizedBox(height: 12),
                    const Text(
                      'Or send to number:',
                      style: TextStyle(color: Colors.black54),
                    ),
                    const SelectableText(
                      '0917 000 0000',
                      style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w800,
                        letterSpacing: 1.2,
                      ),
                    ),
                    const SizedBox(height: 6),
                    Text(
                      'Reference: DropPoint · ${widget.stationName}',
                      style: TextStyle(color: Colors.grey.shade600, fontSize: 12),
                    ),
                  ],
                ),
              ),
            ],
            const SizedBox(height: 24),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(16),
              decoration: BoxDecoration(
                color: Colors.white,
                borderRadius: BorderRadius.circular(14),
              ),
              child: DefaultTextStyle.merge(
                style: const TextStyle(
                  color: Color(0xFF000000),
                  fontWeight: FontWeight.w500,
                  fontSize: 14,
                  height: 1.35,
                  inherit: false,
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                  const Text(
                    'Order summary',
                    style: TextStyle(
                      inherit: false,
                      color: Color(0xFF000000),
                      fontWeight: FontWeight.w800,
                      fontSize: 16,
                    ),
                  ),
                  const SizedBox(height: 8),
                  Text(
                    'Station: ${widget.stationName}',
                    style: const TextStyle(
                      inherit: false,
                      color: Color(0xFF000000),
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  Text(
                    'Gallons: ${widget.gallons} · Bottles: ${widget.bottles}',
                    style: const TextStyle(
                      inherit: false,
                      color: Color(0xFF000000),
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Divider(color: Colors.black26),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Subtotal',
                        style: TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'PHP ${_subtotal.toStringAsFixed(2)}',
                        style: const TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Delivery',
                        style: TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      Text(
                        'PHP ${widget.deliveryFee.toStringAsFixed(2)}',
                        style: const TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                  const Divider(color: Colors.black26),
                  Row(
                    mainAxisAlignment: MainAxisAlignment.spaceBetween,
                    children: [
                      const Text(
                        'Total',
                        style: TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w800,
                          fontSize: 16,
                        ),
                      ),
                      Text(
                        'PHP ${_total.toStringAsFixed(2)}',
                        style: const TextStyle(
                          inherit: false,
                          color: Color(0xFF000000),
                          fontWeight: FontWeight.w800,
                          fontSize: 18,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            ),
            const SizedBox(height: 24),
            SizedBox(
              width: double.infinity,
              child: ElevatedButton(
                style: ElevatedButton.styleFrom(
                  backgroundColor: _kBrandBlue,
                  foregroundColor: Colors.black,
                  padding: const EdgeInsets.symmetric(vertical: 16),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14),
                  ),
                ),
                onPressed: _submitting ? null : _submitOrder,
                child: _submitting
                    ? const SizedBox(
                        height: 22,
                        width: 22,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : const Text(
                        'Place order',
                        style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
                      ),
              ),
            ),
          ],
        ),
        ),
      ),
    );
  }
}
