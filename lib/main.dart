import 'dart:async';
import 'dart:convert';
import 'dart:ui' as ui;

import 'package:cloud_firestore/cloud_firestore.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:geocoding/geocoding.dart';
import 'package:geolocator/geolocator.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:http/http.dart' as http;
import 'package:image_picker/image_picker.dart';
import 'package:latlong2/latlong.dart';
import 'package:url_launcher/url_launcher.dart';

import 'api_config.dart' show kCloudinaryCloudName, kCloudinaryUploadPreset;
import 'chat_screens.dart';
import 'droppoint_theme.dart';
import 'firebase_options.dart';
import 'local_notification_service.dart';
import 'notification_screens.dart';
import 'onboarding_screen.dart';
import 'profile_tab.dart';
import 'station_schedule_utils.dart';
import 'station_shop_screen.dart';
import 'user_completed_order_stats.dart';

/// Continue URL for verification links. Must be listed under Authentication → Settings → Authorized domains
/// (your-project.firebaseapp.com is included by default).
ActionCodeSettings kEmailVerificationActionSettings() {
  final projectId = DefaultFirebaseOptions.android.projectId;
  return ActionCodeSettings(
    url: 'https://$projectId.firebaseapp.com/__/auth/action',
    handleCodeInApp: false,
  );
}

/// Toggle to populate the rider dashboard with sample orders when no real ones
/// are assigned yet. Flip to `false` once real Firestore order data is wired up.
const bool kRiderUseDummyOrders = true;

/// Map a `request_orders` Firestore document into the field shape expected by
/// the rider dashboard / detail screen helpers. The rider UI reads keys like
/// `gallons`, `delivery_address`, `totalAmount`, `status`, `createdAt` etc. —
/// while `request_orders` uses `gallons_ordered`, `address_details`,
/// `total_amount`, `transit_status`, `order_timestamp` etc.
///
/// Status convention:
///   transit_status == 'in_transit'  ->  status: 'assigned' (available pool)
///   any other value                 ->  status: same value
Map<String, dynamic> _normalizeRequestOrder(
  String docId,
  Map<String, dynamic> data,
) {
  String transit =
      (data['transit_status'] ?? '').toString().trim().toLowerCase();
  if (transit.isEmpty) transit = 'in_transit';

  String uiStatus;
  switch (transit) {
    case 'in_transit':
      uiStatus = 'assigned';
      break;
    case 'pending':
      uiStatus = 'assigned';
      break;
    default:
      uiStatus = transit;
  }

  return {
    ...data,
    'id': docId,
    // Aliases so existing rider helpers / cards keep working unchanged.
    'order_number': data['req_id'] ?? data['order_number'],
    'gallons': data['gallons_ordered'] ?? data['gallons'] ?? 0,
    'bottles': data['bottled_qty'] ?? data['bottles'] ?? 0,
    'totalAmount': data['total_amount'] ?? data['totalAmount'] ?? 0,
    'delivery_address': data['address_details'] ??
        data['delivery_address'] ??
        data['address'] ??
        '',
    'createdAt': data['order_timestamp'] ?? data['createdAt'],
    'scheduled_at': data['preferred_delivery_date'] ?? data['scheduled_at'],
    'delivery_time': data['preferred_time_slot'] ?? data['delivery_time'],
    // Customer/user identifiers used by notification + status updates.
    'customer_uid': data['firebase_uid'] ?? data['customer_uid'],
    'userId': data['firebase_uid'] ?? data['userId'],
    'status': uiStatus,
  };
}

/// Straight-line distance in meters from the station to the rider’s GPS at
/// proof-of-delivery (proxy for drop-off when the order has no stored coordinates).
Future<double?> _measureStationToRiderDeliveryMeters(
  Map<String, dynamic> order,
) async {
  final sid = (order['station_id'] ?? '').toString().trim();
  if (sid.isEmpty) return null;
  try {
    final st =
        await FirebaseFirestore.instance.collection('stations').doc(sid).get();
    final sd = st.data();
    final slat = (sd?['latitude'] as num?)?.toDouble();
    final slng = (sd?['longitude'] as num?)?.toDouble();
    if (slat == null || slng == null) return null;

    var perm = await Geolocator.checkPermission();
    if (perm == LocationPermission.denied) {
      perm = await Geolocator.requestPermission();
    }
    if (perm == LocationPermission.denied ||
        perm == LocationPermission.deniedForever) {
      return null;
    }

    final pos = await Geolocator.getCurrentPosition(
      desiredAccuracy: LocationAccuracy.medium,
    );
    return Geolocator.distanceBetween(
      slat,
      slng,
      pos.latitude,
      pos.longitude,
    );
  } catch (_) {
    return null;
  }
}

/// Inverse of [_normalizeRequestOrder] for the status field — converts a
/// rider-side UI status into the value to write to `transit_status`.
String _uiStatusToTransitStatus(String uiStatus) {
  final s = uiStatus.trim().toLowerCase();
  if (s == 'assigned') return 'in_transit';
  return s;
}

List<Map<String, dynamic>> _buildRiderDummyOrders() {
  final now = DateTime.now();
  DateTime at(int hour, int minute, {int dayOffset = 0}) {
    final d = now.add(Duration(days: dayOffset));
    return DateTime(d.year, d.month, d.day, hour, minute);
  }

  return [
    {
      'id': 'DRP-1042',
      'order_number': 'DRP-1042',
      'recipient_name': 'Maria Santos',
      'recipient_profile':
          'https://images.unsplash.com/photo-1544005313-94ddf0286df2?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1042',
      'station_name': 'Daily Water Refilling Station',
      'delivery_address':
          'Blk 4 Lot 12, Sampaguita St., Brgy. New Pandan, Panabo City',
      'address_landmark': 'Beside the blue gate, second house from corner',
      'notes': 'Please call upon arrival, gate is blue, dogs are friendly.',
      'status': 'active',
      'gallons': 4,
      'products': [
        {'name': 'Purified 5-gallon', 'quantity': 4},
      ],
      'payment_method': 'COD',
      'payment_status': 'pending',
      'totalAmount': 240.0,
      'collection_fee': 240.0,
      'delivery_date': Timestamp.fromDate(at(0, 0)),
      'scheduled_at': Timestamp.fromDate(at(14, 30)),
      'delivery_latitude': 7.3078,
      'delivery_longitude': 125.6814,
      'createdAt':
          Timestamp.fromDate(now.subtract(const Duration(minutes: 35))),
    },
    {
      'id': 'DRP-1041',
      'order_number': 'DRP-1041',
      'recipient_name': 'Juan Dela Cruz',
      'recipient_profile':
          'https://images.unsplash.com/photo-1535713875002-d1d0cf377fde?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1041',
      'station_name': 'City Water Refilling Station',
      'delivery_address': '24 Mabini Ext., Brgy. San Francisco, Panabo City',
      'address_landmark': 'White house with mango tree in front',
      'notes': 'Leave gallons at the gate if no one answers.',
      'status': 'assigned',
      'gallons': 3,
      'products': [
        {'name': 'Mineral 5-gallon', 'quantity': 3},
      ],
      'payment_method': 'GCash',
      'payment_status': 'paid',
      'totalAmount': 180.0,
      'collection_fee': 0.0,
      'delivery_date': Timestamp.fromDate(at(0, 0)),
      'scheduled_at': Timestamp.fromDate(at(16, 0)),
      'delivery_latitude': 7.3112,
      'delivery_longitude': 125.6861,
      'createdAt': Timestamp.fromDate(
          now.subtract(const Duration(hours: 1, minutes: 10))),
    },
    {
      'id': 'DRP-1040',
      'order_number': 'DRP-1040',
      'recipient_name': 'Ana Reyes',
      'recipient_profile':
          'https://images.unsplash.com/photo-1502685104226-ee32379fefbe?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1040',
      'station_name': 'Water Time Refilling Station',
      'delivery_address':
          'Unit 5B, Skyview Residences, Brgy. Gredu, Panabo City',
      'address_landmark': 'Lobby concierge will receive payment',
      'notes': 'Hand to lobby concierge. No need to ride elevator.',
      'status': 'assigned',
      'gallons': 2,
      'products': [
        {'name': 'Alkaline 5-gallon', 'quantity': 2},
      ],
      'payment_method': 'COD',
      'totalAmount': 160.0,
      'collection_fee': 160.0,
      'delivery_date': Timestamp.fromDate(at(0, 0, dayOffset: 1)),
      'scheduled_at': Timestamp.fromDate(at(9, 30, dayOffset: 1)),
      'createdAt': Timestamp.fromDate(now.subtract(const Duration(hours: 2))),
    },
    {
      'id': 'DRP-1039',
      'order_number': 'DRP-1039',
      'recipient_name': 'Carlos Mendoza',
      'recipient_profile':
          'https://images.unsplash.com/photo-1607746882042-944635dfe10e?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1039',
      'station_name': '3A Water Refilling Station',
      'delivery_address': 'Stall 12, Public Market, Panabo City',
      'address_landmark': 'Front of fish section, ask vendor for Carlos',
      'notes': 'Bring extra empty gallon to swap.',
      'status': 'assigned',
      'gallons': 6,
      'products': [
        {'name': 'Purified 5-gallon', 'quantity': 6},
      ],
      'payment_method': 'COD',
      'totalAmount': 360.0,
      'collection_fee': 360.0,
      'delivery_date': Timestamp.fromDate(at(0, 0, dayOffset: 1)),
      'scheduled_at': Timestamp.fromDate(at(11, 0, dayOffset: 1)),
      'createdAt': Timestamp.fromDate(now.subtract(const Duration(hours: 3))),
    },
    {
      'id': 'DRP-1038',
      'order_number': 'DRP-1038',
      'recipient_name': 'Lorena Bautista',
      'recipient_profile':
          'https://images.unsplash.com/photo-1438761681033-6461ffad8d80?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1038',
      'station_name': 'DEWTAY Water Refilling Station',
      'delivery_address': '88 Acacia St., Brgy. Cagangohan, Panabo City',
      'address_landmark': 'Yellow gate near sari-sari store',
      'notes': 'Customer prefers contactless drop-off.',
      'status': 'delivered',
      'gallons': 5,
      'products': [
        {'name': 'Mineral 5-gallon', 'quantity': 5},
      ],
      'payment_method': 'GCash',
      'totalAmount': 300.0,
      'collection_fee': 0.0,
      'delivery_date': Timestamp.fromDate(at(0, 0)),
      'scheduled_at': Timestamp.fromDate(at(10, 15)),
      'createdAt': Timestamp.fromDate(now.subtract(const Duration(hours: 5))),
    },
    {
      'id': 'DRP-1037',
      'order_number': 'DRP-1037',
      'recipient_name': 'Miguel Tan',
      'recipient_profile':
          'https://images.unsplash.com/photo-1521119989659-a83eee488004?w=200&q=80&auto=format&fit=crop',
      'customer_contact': '0917-555-1037',
      'station_name': "Eve's Water Refilling Station",
      'delivery_address': 'Purok 3, Brgy. Tagpore, Panabo City',
      'address_landmark': 'Two-story house with red roof',
      'notes': 'Paid in advance, just deliver and collect signature.',
      'status': 'completed',
      'gallons': 2,
      'products': [
        {'name': 'Alkaline 5-gallon', 'quantity': 2},
      ],
      'payment_method': 'COD',
      'totalAmount': 130.0,
      'collection_fee': 130.0,
      'delivery_date': Timestamp.fromDate(at(0, 0, dayOffset: -1)),
      'scheduled_at': Timestamp.fromDate(at(15, 45, dayOffset: -1)),
      'createdAt':
          Timestamp.fromDate(now.subtract(const Duration(days: 1, hours: 1))),
    },
  ];
}

/// Cloudinary source for the DropPoint mark (also used by [tool/rebuild_app_icon.dart]
/// when no local master file is present).
const String kAppLogoUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774117165/logodrop_qqtg5p.png';

/// In-app mark: transparent backdrop (splash, auth, chrome). Launcher uses [app_icon.png] only.
const String kAppLogoAsset = 'assets/branding/app_logo_ui.png';

/// Password field: tap open-eye to reveal, tap crossed-eye to obscure again.
const String kPasswordVisibilityAsset = 'assets/auth/password_visibility.png';
const String kPasswordHiddenAsset = 'assets/auth/password_hidden.png';

const String kEmailInputAsset = 'assets/auth/email_input.png';

/// Hero graphic on the home dashboard (replaces circular progress).
const String kDashboardPromoImageUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774120156/8af8b4a3-63b2-4472-960a-57affa1335bd_myzrrv.png';

/// Decorative image on the right of each nearby station list card.
const String kNearbyStationCardSideImageUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774121782/7793bd01-ef1a-4630-bcac-89bfc3cb242a_epzl0b.png';

/// Unified background for home dashboard (nearby area + scaffold).
const Color kNearbySectionBackground = Color(0xFFDDDDDD);
// `kBrandBlue` now lives in `droppoint_theme.dart` and is re-exported there
// for backwards compatibility with existing screens.

/// Shown on station cards and map sheet — remind users to confirm by phone.
const String kStationContactHint =
    'Call or text to confirm hours, stock, and pickup before visiting.';

String _formatStationPhoneDisplay(String? raw) {
  final s = raw?.trim() ?? '';
  if (s.isEmpty) return '—';
  final digits = s.replaceAll(RegExp(r'\D'), '');
  if (digits.length == 11) {
    return '${digits.substring(0, 4)} ${digits.substring(4, 7)} ${digits.substring(7)}';
  }
  return s;
}

Future<void> _launchDialer(String? raw) async {
  final digits = raw?.replaceAll(RegExp(r'\D'), '') ?? '';
  if (digits.isEmpty) return;
  final uri = Uri(scheme: 'tel', path: digits);
  final ok = await canLaunchUrl(uri);
  if (ok) {
    await launchUrl(uri);
  }
}

const List<Map<String, dynamic>> kPanaboStations = [
  {
    'id': 'station_1',
    'name': 'Daily Water Refilling Station',
    'address': 'Panabo City',
    'latitude': 7.3312677167399185,
    'longitude': 125.6616685590416,
    'verified': true,
    'rating': 5.0,
    'waterQuality': 'Excellent',
    'pricePerGallon': 30.0,
    'deliveryFee': 35.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116608/drp1_j0stsn.jpg',
    ],
    'certifications': ['Sanitary Permit 2026'],
    'labResults': {
      'ph': 7.2,
      'tds': 115.0,
      'turbidity': 0.4,
      'temperature': 24.5,
      'uvIntensity': 12.1,
      'volumetricFlowRate': 2.8
    },
    'phone': '09631408718',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_2',
    'name': 'City Water refilling Station',
    'address': 'Panabo City',
    'latitude': 7.305613093002687,
    'longitude': 125.67416490508553,
    'verified': true,
    'rating': 4.0,
    'waterQuality': 'Very Good',
    'pricePerGallon': 25.0,
    'deliveryFee': 30.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116607/drp2_o2zqaa.jpg',
    ],
    'certifications': ['LGU Permit 2026'],
    'labResults': {
      'ph': 7.0,
      'tds': 124.0,
      'turbidity': 0.5,
      'temperature': 25.0,
      'uvIntensity': 11.8,
      'volumetricFlowRate': 2.5
    },
    'phone': '09543916877',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_3',
    'name': 'Water Time Refilling Station',
    'address': 'Panabo City',
    'latitude': 7.305146373440689,
    'longitude': 125.6762048823958,
    'verified': true,
    'rating': 5.0,
    'waterQuality': 'Excellent',
    'pricePerGallon': 27.0,
    'deliveryFee': 32.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116607/drp3_jl5mpe.jpg',
    ],
    'certifications': ['Sanitary Permit 2026'],
    'labResults': {
      'ph': 7.3,
      'tds': 109.0,
      'turbidity': 0.3,
      'temperature': 23.8,
      'uvIntensity': 12.5,
      'volumetricFlowRate': 3.1
    },
    'phone': '09351362697',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_4',
    'name': 'Nap Dap Refilling Stattion',
    'address': 'Panabo City',
    'latitude': 7.308564139050097,
    'longitude': 125.6673422759864,
    'verified': false,
    'rating': 4.0,
    'waterQuality': 'Good',
    'pricePerGallon': 23.0,
    'deliveryFee': 30.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116607/drp4_hhjdlb.jpg',
    ],
    'certifications': ['Pending verification'],
    'labResults': {
      'ph': 6.9,
      'tds': 138.0,
      'turbidity': 0.7,
      'temperature': 26.2,
      'uvIntensity': 10.5,
      'volumetricFlowRate': 2.2
    },
    'phone': '09631408718',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_5',
    'name': '3A Water Refillling Station',
    'address': 'Panabo City',
    'latitude': 7.309653700601408,
    'longitude': 125.66463099192268,
    'verified': true,
    'rating': 4.0,
    'waterQuality': 'Very Good',
    'pricePerGallon': 26.0,
    'deliveryFee': 28.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116608/drp5_delf80.jpg',
    ],
    'certifications': ['DOH Water Potability Pass'],
    'labResults': {
      'ph': 7.1,
      'tds': 120.0,
      'turbidity': 0.45,
      'temperature': 24.0,
      'uvIntensity': 12.0,
      'volumetricFlowRate': 2.7
    },
    'phone': '09543916877',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_6',
    'name': 'DEWTAY Water Refilling Station',
    'address': 'Panabo City',
    'latitude': 7.309567459111996,
    'longitude': 125.67972986569119,
    'verified': true,
    'rating': 5.0,
    'waterQuality': 'Excellent',
    'pricePerGallon': 29.0,
    'deliveryFee': 35.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116608/drp6_ttb4ak.jpg',
    ],
    'certifications': ['Sanitary Permit 2026'],
    'labResults': {
      'ph': 7.2,
      'tds': 112.0,
      'turbidity': 0.35,
      'temperature': 24.2,
      'uvIntensity': 12.3,
      'volumetricFlowRate': 2.9
    },
    'phone': '09351362697',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_7',
    'name': 'FPJACE Water Refilling Station',
    'address': 'Panabo City',
    'latitude': 7.313311365127974,
    'longitude': 125.6745035719,
    'verified': true,
    'rating': 5.0,
    'waterQuality': 'Excellent',
    'pricePerGallon': 30.0,
    'deliveryFee': 38.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116608/drp7_vi1dgp.jpg',
    ],
    'certifications': ['DOH Water Potability Pass'],
    'labResults': {
      'ph': 7.4,
      'tds': 104.0,
      'turbidity': 0.2,
      'temperature': 23.5,
      'uvIntensity': 12.8,
      'volumetricFlowRate': 3.2
    },
    'phone': '09631408718',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_8',
    'name': "Eve's Water Refilling Station",
    'address': 'Panabo City',
    'latitude': 7.30634575664974,
    'longitude': 125.70096472852937,
    'verified': false,
    'rating': 4.0,
    'waterQuality': 'Good',
    'pricePerGallon': 22.0,
    'deliveryFee': 30.0,
    'openNow': false,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116609/drp8_rbdtgu.jpg',
    ],
    'certifications': ['Pending verification'],
    'labResults': {
      'ph': 6.8,
      'tds': 142.0,
      'turbidity': 0.9,
      'temperature': 27.0,
      'uvIntensity': 9.8,
      'volumetricFlowRate': 1.9
    },
    'phone': '09543916877',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_9',
    'name': "Aqua Mik's",
    'address': 'Panabo City',
    'latitude': 7.301444447298059,
    'longitude': 125.7030227234393,
    'verified': true,
    'rating': 4.0,
    'waterQuality': 'Very Good',
    'pricePerGallon': 24.0,
    'deliveryFee': 29.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116609/drp9_wyj5on.jpg',
    ],
    'certifications': ['LGU Permit 2026'],
    'labResults': {
      'ph': 7.0,
      'tds': 127.0,
      'turbidity': 0.55,
      'temperature': 25.5,
      'uvIntensity': 11.5,
      'volumetricFlowRate': 2.4
    },
    'phone': '09351362697',
    'contactMessage': kStationContactHint,
  },
  {
    'id': 'station_10',
    'name': 'Water Market Refilling Station',
    'address': 'Panabo City',
    'latitude': 7.3125494052956475,
    'longitude': 125.67195842574785,
    'verified': true,
    'rating': 5.0,
    'waterQuality': 'Excellent',
    'pricePerGallon': 28.0,
    'deliveryFee': 33.0,
    'openNow': true,
    'imageUrls': [
      'https://res.cloudinary.com/dziqaj90l/image/upload/v1774116607/drp10_z5idef.jpg',
    ],
    'certifications': ['Sanitary Permit 2026'],
    'labResults': {
      'ph': 7.2,
      'tds': 111.0,
      'turbidity': 0.38,
      'temperature': 24.8,
      'uvIntensity': 12.2,
      'volumetricFlowRate': 2.6
    },
    'phone': '09631408718',
    'contactMessage': kStationContactHint,
  },
];

Future<void> seedPanaboStations() async {
  final stationsRef = FirebaseFirestore.instance.collection('stations');
  final batch = FirebaseFirestore.instance.batch();
  for (final station in kPanaboStations) {
    final id = station['id'] as String;
    final payload = Map<String, dynamic>.from(station)..remove('id');
    batch.set(stationsRef.doc(id), payload, SetOptions(merge: true));
  }
  await batch.commit();
}

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();

  Object? initError;
  try {
    await Firebase.initializeApp(
      options: DefaultFirebaseOptions.currentPlatform,
    );
  } catch (e) {
    initError = e;
  }

  if (initError == null) {
    await LocalNotificationService.instance.initialize();
  }

  runApp(DropPointApp(firebaseInitError: initError));
}

class DropPointApp extends StatelessWidget {
  const DropPointApp({super.key, this.firebaseInitError});

  final Object? firebaseInitError;

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: 'DropPoint',
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: const Color(0xFF031A35),
        fontFamily: GoogleFonts.poppins().fontFamily,
        textTheme: GoogleFonts.poppinsTextTheme(
          ThemeData(brightness: Brightness.dark, useMaterial3: true).textTheme,
        ),
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF1E82D7),
          brightness: Brightness.dark,
        ),
      ),
      home: firebaseInitError != null
          ? FirebaseSetupRequiredScreen(error: firebaseInitError.toString())
          : StreamBuilder<User?>(
              stream: FirebaseAuth.instance.userChanges(),
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting &&
                    snapshot.data == null &&
                    FirebaseAuth.instance.currentUser == null) {
                  return const _SplashLoader();
                }
                final user = snapshot.data ?? FirebaseAuth.instance.currentUser;
                if (user == null) {
                  return const UnauthenticatedFlow();
                }
                return FirestoreOsNotificationRelay(
                  child: AuthenticatedHomeScreen(user: user),
                );
              },
            ),
    );
  }
}

class AuthenticatedHomeScreen extends StatelessWidget {
  const AuthenticatedHomeScreen({super.key, required this.user});

  final User user;

  @override
  Widget build(BuildContext context) {
    return FutureBuilder<QuerySnapshot<Map<String, dynamic>>>(
      future: FirebaseFirestore.instance
          .collection('riders')
          .where('email', isEqualTo: user.email)
          .limit(1)
          .get(),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const _SplashLoader();
        }
        final isRider = (snapshot.data?.docs.isNotEmpty ?? false);
        if (isRider) {
          return const RiderDashboardScreen();
        }
        if (!user.emailVerified) {
          return const EmailVerificationGateScreen();
        }
        return const UserDashboardScreen();
      },
    );
  }
}

class RiderDashboardScreen extends StatefulWidget {
  const RiderDashboardScreen({super.key});

  @override
  State<RiderDashboardScreen> createState() => _RiderDashboardScreenState();
}

class _RiderDashboardScreenState extends State<RiderDashboardScreen> {
  int _selectedNavIndex = 0;

  /// 0 = Assigned (all), 1 = Active, 2 = Delivered
  int _myDeliveriesFilter = 0;
  // Tracks status overrides for dummy orders so changes persist through rebuilds.
  final Map<String, String> _dummyStatusOverrides = {};
  final TextEditingController _deliveriesSearchController =
      TextEditingController();
  bool _deliveriesSearchExpanded = false;

  /// Delivery History: 0 = completed within last 29 days, 1 = completed 30+ days ago.
  int _deliveryHistoryTimeFilter = 0;

  @override
  void dispose() {
    _deliveriesSearchController.dispose();
    super.dispose();
  }

  /// Cache of customer profile info keyed by firebase uid. Populated lazily
  /// when the rider stream emits orders. Each entry holds:
  ///   `customer_name`, `customer_profile`, `customer_contact`, `customer_email`.
  final Map<String, Map<String, String>> _customerInfoCache = {};
  final Set<String> _customerInfoFetching = {};

  /// Kick off a one-time fetch of the user document for [uid]. When the
  /// fetch completes the cache is updated and the screen rebuilds so the
  /// next frame can pick up the new info.
  Future<void> _ensureCustomerInfo(String uid) async {
    if (uid.isEmpty) return;
    if (_customerInfoCache.containsKey(uid)) return;
    if (_customerInfoFetching.contains(uid)) return;
    _customerInfoFetching.add(uid);
    try {
      final snap =
          await FirebaseFirestore.instance.collection('user').doc(uid).get();
      final d = snap.data() ?? const <String, dynamic>{};
      final fn = (d['fname'] ?? '').toString().trim();
      final ln = (d['lname'] ?? '').toString().trim();
      final fullName = (ln.isEmpty ? fn : '$fn $ln').trim();
      final profile = (d['profile'] ??
              d['profile_image_url'] ??
              d['profile_picture'] ??
              d['photoUrl'] ??
              '')
          .toString()
          .trim();
      final phone = (d['phone_number'] ??
              d['phoneNumber'] ??
              d['contact_number'] ??
              d['phone'] ??
              '')
          .toString()
          .trim();
      final email = (d['email'] ?? '').toString().trim();
      final custLat = (d['latitude'] as num?)?.toDouble();
      final custLng = (d['longitude'] as num?)?.toDouble();
      _customerInfoCache[uid] = {
        'customer_name': fullName,
        'customer_profile': profile,
        'customer_contact': phone,
        'customer_email': email,
        if (custLat != null) 'customer_lat': custLat.toString(),
        if (custLng != null) 'customer_lng': custLng.toString(),
      };
      if (mounted) setState(() {});
    } catch (_) {
      // Best effort — leave cache miss in place; will retry on next session.
    } finally {
      _customerInfoFetching.remove(uid);
    }
  }

  /// Returns a copy of [order] with cached customer info merged in. Existing
  /// fields on [order] take precedence so we never overwrite real values
  /// (e.g. dummy seed orders that already include a customer name).
  Map<String, dynamic> _augmentWithCustomerInfo(Map<String, dynamic> order) {
    final uid =
        (order['customer_uid'] ?? order['userId'] ?? '').toString().trim();
    if (uid.isEmpty) return order;
    final info = _customerInfoCache[uid];
    if (info == null) return order;

    final merged = <String, dynamic>{...order};
    void putIfMissing(String key, String? value) {
      if (value == null || value.isEmpty) return;
      final existing = (merged[key] ?? '').toString().trim();
      if (existing.isNotEmpty) return;
      merged[key] = value;
    }

    final name = info['customer_name'] ?? '';
    if (name.isNotEmpty) {
      putIfMissing('customer_name', name);
      putIfMissing('recipient_name', name);
    }
    putIfMissing('customer_profile', info['customer_profile']);
    putIfMissing('recipient_profile', info['customer_profile']);
    putIfMissing('customer_contact', info['customer_contact']);
    putIfMissing('customer_phone', info['customer_contact']);
    putIfMissing('phone', info['customer_contact']);
    putIfMissing('customer_email', info['customer_email']);

    final latStr = info['customer_lat'];
    final lngStr = info['customer_lng'];
    if ((merged['delivery_latitude'] == null ||
            merged['delivery_longitude'] == null) &&
        latStr != null &&
        lngStr != null &&
        latStr.toString().trim().isNotEmpty &&
        lngStr.toString().trim().isNotEmpty) {
      final la = double.tryParse(latStr.toString());
      final ln = double.tryParse(lngStr.toString());
      if (la != null && ln != null) {
        merged.putIfAbsent('delivery_latitude', () => la);
        merged.putIfAbsent('delivery_longitude', () => ln);
      }
    }
    return merged;
  }

  Widget _dashEarningsPill(String value, String label) {
    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.2)),
      ),
      child: Column(
        children: [
          Text(
            value,
            textAlign: TextAlign.center,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
            style: GoogleFonts.poppins(
              color: Colors.white,
              fontWeight: FontWeight.w800,
              fontSize: 14,
            ),
          ),
          const SizedBox(height: 2),
          Text(
            label,
            textAlign: TextAlign.center,
            style: DPText.eyebrow(color: Colors.white.withOpacity(0.78)),
          ),
        ],
      ),
    );
  }

  static const Color _dashRatingStarYellow = Color(0xFFFBBF24);

  Widget _dashEarningsRatingPill(dynamic rtRaw, dynamic rcRaw) {
    final hasRating = rtRaw is num;
    final ratingLabel = hasRating ? rtRaw.toStringAsFixed(1) : '—';
    final countSuffix =
        rcRaw is num && rcRaw.toInt() > 0 ? ' (${rcRaw.toInt()})' : '';
    final valueStyle = GoogleFonts.poppins(
      color: Colors.white,
      fontWeight: FontWeight.w800,
      fontSize: 14,
    );

    return Container(
      padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 6),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.12),
        borderRadius: BorderRadius.circular(14),
        border: Border.all(color: Colors.white.withOpacity(0.2)),
      ),
      child: Column(
        children: [
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Flexible(
                child: Text(
                  ratingLabel,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: valueStyle,
                ),
              ),
              if (hasRating) ...[
                const SizedBox(width: 2),
                const Icon(Icons.star_rounded,
                    size: 16, color: _dashRatingStarYellow),
              ],
              if (countSuffix.isNotEmpty)
                Text(
                  countSuffix,
                  textAlign: TextAlign.center,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: valueStyle,
                ),
            ],
          ),
          const SizedBox(height: 2),
          Text(
            'Rating',
            textAlign: TextAlign.center,
            style: DPText.eyebrow(color: Colors.white.withOpacity(0.78)),
          ),
        ],
      ),
    );
  }

  (String label, Color bg, Color fg) _riderPipelineBadge(
      Map<String, dynamic> order) {
    final s = (order['status'] ?? 'assigned').toString().trim().toLowerCase();
    switch (s) {
      case 'on_the_way':
        return ('On the way', const Color(0xFFE3F2FD), const Color(0xFF1565C0));
      case 'picked_up':
        return ('Picked up', const Color(0xFFFFF3E0), const Color(0xFFE65100));
      case 'active':
        return ('Active', const Color(0xFFE8F5E9), const Color(0xFF2E7D32));
      case 'delivered':
      case 'completed':
        return ('Completed', Colors.black.withOpacity(0.08), Colors.black54);
      case 'returned':
        return ('Returned', const Color(0xFFFFF3E0), const Color(0xFFE65100));
      case 'failed':
        return ('Failed', const Color(0xFFFFEBEE), const Color(0xFFD32F2F));
      default:
        return ('Assigned', const Color(0xFFF5F5F5), const Color(0xFF757575));
    }
  }

  String _shortAddressLine(Map<String, dynamic> order) {
    final raw = (order['delivery_address'] ??
            order['deliveryAddress'] ??
            order['address'] ??
            '')
        .toString()
        .trim();
    if (raw.isEmpty) return 'No address';
    final parts =
        raw.split(',').map((s) => s.trim()).where((s) => s.isNotEmpty).toList();
    if (parts.length >= 2) return '${parts[0]}, ${parts[1]}';
    if (raw.length <= 42) return raw;
    return '${raw.substring(0, 39)}…';
  }

  bool _riderShowsOnline(Map<String, dynamic> riderData) {
    if (riderData['is_online'] == false) return false;
    final st = riderData['status']?.toString().trim().toLowerCase();
    if (st == 'offline' || st == 'off_duty' || st == 'inactive') return false;
    return true;
  }

  bool _isOrderForRider({
    required Map<String, dynamic> order,
    required String riderDocId,
    required String riderEmail,
    required String riderUid,
    required String riderId,
  }) {
    final riderDocIdRaw =
        (order['rider_doc_id'] ?? order['riderDocId'] ?? '').toString().trim();
    final riderEmailRaw = (order['rider_email'] ?? order['riderEmail'] ?? '')
        .toString()
        .trim()
        .toLowerCase();
    final riderUidRaw =
        (order['rider_uid'] ?? order['riderUid'] ?? '').toString().trim();
    final riderIdRaw =
        (order['rider_id'] ?? order['riderId'] ?? '').toString().trim();

    return (riderDocIdRaw.isNotEmpty && riderDocIdRaw == riderDocId) ||
        (riderEmailRaw.isNotEmpty && riderEmailRaw == riderEmail) ||
        (riderUidRaw.isNotEmpty && riderUidRaw == riderUid) ||
        (riderIdRaw.isNotEmpty && riderIdRaw == riderId);
  }

  bool _isSameDay(DateTime a, DateTime b) {
    return a.year == b.year && a.month == b.month && a.day == b.day;
  }

  bool _isTodayOrder(Map<String, dynamic> order) {
    final now = DateTime.now();
    final raw = order['createdAt'] ??
        order['created_at'] ??
        order['orderDate'] ??
        order['dateCreated'];
    if (raw is Timestamp) {
      return _isSameDay(raw.toDate(), now);
    }
    if (raw is DateTime) {
      return _isSameDay(raw, now);
    }
    if (raw is String) {
      final parsed = DateTime.tryParse(raw);
      if (parsed != null) return _isSameDay(parsed, now);
    }
    return false;
  }

  bool _wasDeliveredToday(Map<String, dynamic> order) {
    final status = (order['status'] ?? '').toString().trim().toLowerCase();
    if (status != 'delivered' && status != 'completed') return false;
    final now = DateTime.now();
    final raw = order['delivered_at'];
    if (raw is Timestamp) {
      return _isSameDay(raw.toDate(), now);
    }
    if (raw is DateTime) {
      return _isSameDay(raw, now);
    }
    if (raw == null && _isTodayOrder(order)) {
      return true;
    }
    return false;
  }

  bool _riderRouteOrderTerminal(Map<String, dynamic> order) {
    final s = (order['status'] ?? '').toString().trim().toLowerCase();
    return s == 'delivered' ||
        s == 'completed' ||
        s == 'returned' ||
        s == 'failed';
  }

  /// Paid / confirmed placement — excludes cancelled online-unpaid orders.
  bool _orderConfirmedForRouteMap(Map<String, dynamic> order) {
    final ps =
        (order['payment_status'] ?? '').toString().trim().toLowerCase();
    if (ps == 'cancelled' || ps == 'refunded') return false;
    if (['confirmed', 'paid', 'completed'].contains(ps)) return true;
    final pm =
        (order['payment_method'] ?? '').toString().trim().toLowerCase();
    if (pm.contains('cod')) return true;
    return order['order_confirmed'] == true;
  }

  double? _deliveryLatitudeForMap(Map<String, dynamic> order) {
    const keys = [
      'delivery_latitude',
      'delivery_lat',
      'drop_latitude',
      'customer_latitude',
    ];
    for (final k in keys) {
      final v = order[k];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
    }
    return null;
  }

  double? _deliveryLongitudeForMap(Map<String, dynamic> order) {
    const keys = [
      'delivery_longitude',
      'delivery_lng',
      'drop_longitude',
      'customer_longitude',
    ];
    for (final k in keys) {
      final v = order[k];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
    }
    return null;
  }

  List<Map<String, dynamic>> _todayRouteMapOrders(
      List<Map<String, dynamic>> orders) {
    final now = DateTime.now();
    return orders.where((o) {
      if (_riderRouteOrderTerminal(o)) return false;
      if (!_orderConfirmedForRouteMap(o)) return false;
      if (!dpOrderScheduledDateIsCalendarDay(o, now)) return false;
      final lat = _deliveryLatitudeForMap(o);
      final lng = _deliveryLongitudeForMap(o);
      return lat != null && lng != null;
    }).toList();
  }

  double _todayCompletedDeliveryMeters(List<Map<String, dynamic>> orders) {
    return orders.fold<double>(0.0, (acc, o) {
      if (!_wasDeliveredToday(o)) return acc;
      final m =
          (o['delivery_route_meters'] ?? o['deliveryRouteMeters']) as num?;
      return acc + (m?.toDouble() ?? 0);
    });
  }

  String _formatTodayDeliveryDistance(double meters, num? fallbackKmRaw) {
    if (meters > 0) {
      final r = meters.round();
      return '$r m';
    }
    if (fallbackKmRaw is num) {
      return '${fallbackKmRaw.toStringAsFixed(fallbackKmRaw >= 10 ? 0 : 1)} km';
    }
    return '—';
  }

  DateTime? _orderCreatedAt(Map<String, dynamic> order) {
    final raw = order['createdAt'] ??
        order['created_at'] ??
        order['orderDate'] ??
        order['dateCreated'];
    if (raw is Timestamp) return raw.toDate();
    if (raw is DateTime) return raw;
    if (raw is String) return DateTime.tryParse(raw);
    return null;
  }

  /// Earliest scheduled date/time of an order, used to sort rider deliveries
  /// from earliest-first.
  DateTime? _orderScheduledAt(Map<String, dynamic> order) {
    return dpParseOrderScheduledDateTime(order);
  }

  /// Best-effort completion time for delivery history filtering.
  DateTime? _historyOrderCompletedAt(Map<String, dynamic> order) {
    const keys = [
      'delivered_at',
      'deliveredAt',
      'completed_at',
      'completedAt',
      'delivery_date',
      'deliveryDate',
      'createdAt',
      'created_at',
    ];
    for (final k in keys) {
      final raw = order[k];
      if (raw is Timestamp) return raw.toDate();
      if (raw is DateTime) return raw;
      if (raw is String) {
        final p = DateTime.tryParse(raw);
        if (p != null) return p;
      }
    }
    return null;
  }

  int _calendarDaysAgoFromToday(DateTime eventLocal, DateTime nowLocal) {
    final e =
        DateTime(eventLocal.year, eventLocal.month, eventLocal.day);
    final n = DateTime(nowLocal.year, nowLocal.month, nowLocal.day);
    return n.difference(e).inDays;
  }

  /// [which] 0 = recent (completed 0–29 days ago), 1 = long (≥30 days ago).
  bool _historyOrderMatchesTimeFilter(Map<String, dynamic> order, int which) {
    final at = _historyOrderCompletedAt(order);
    final now = DateTime.now();
    if (at == null) {
      return which == 0;
    }
    final daysAgo = _calendarDaysAgoFromToday(at, now);
    if (which == 0) {
      return daysAgo >= 0 && daysAgo <= 29;
    }
    return daysAgo >= 30;
  }

  String _formatDeliveryDate(dynamic raw) {
    DateTime? dt;
    if (raw is Timestamp) {
      dt = raw.toDate();
    } else if (raw is DateTime) {
      dt = raw;
    } else if (raw is String) {
      dt = DateTime.tryParse(raw);
    }
    if (dt == null) return 'Not set';
    const months = [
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
    return '${months[dt.month - 1]} ${dt.day}, ${dt.year}';
  }

  String _orderStatusChipLabel(Map<String, dynamic> order) {
    final s = (order['status'] ?? 'assigned').toString().trim().toLowerCase();
    if (s == 'delivered' || s == 'completed') return 'Completed';
    if (s == 'active') return 'Active';
    if (s == 'returned') return 'Returned';
    if (s == 'failed') return 'Failed';
    return 'Assigned';
  }

  String _orderNumberText(Map<String, dynamic> order) {
    return (order['order_number'] ??
            order['orderNumber'] ??
            order['order_id'] ??
            order['orderId'] ??
            order['id'] ??
            'N/A')
        .toString();
  }

  String _paymentDisplayLabel(Map<String, dynamic> order) {
    final raw = (order['payment_method'] ?? order['paymentMethod'] ?? 'COD')
        .toString()
        .toUpperCase();
    if (raw.contains('GCASH') || raw.contains('ONLINE')) return 'GCash';
    return 'COD';
  }

  double _orderTotalFee(Map<String, dynamic> order) {
    return (order['totalAmount'] as num?)?.toDouble() ??
        (order['total_fee'] as num?)?.toDouble() ??
        (order['totalFee'] as num?)?.toDouble() ??
        0.0;
  }

  /// Amount the rider is associated with collecting (COD → order total when
  /// `collection_fee` is missing; prepaid → explicit collection fee only).
  double _orderRiderEarningsPhp(Map<String, dynamic> order) {
    final charged = (order['collection_fee'] as num?)?.toDouble() ??
        (order['collectionFee'] as num?)?.toDouble();
    if (charged != null && charged > 0) return charged;
    if (_paymentDisplayLabel(order) == 'COD') {
      return _orderTotalFee(order);
    }
    return 0.0;
  }

  String _orderNotes(Map<String, dynamic> order) {
    final n = (order['notes'] ??
            order['instructions'] ??
            order['delivery_notes'] ??
            order['deliveryNotes'] ??
            order['special_instructions'] ??
            '')
        .toString()
        .trim();
    return n.isEmpty ? '—' : n;
  }

  String _recipientFullName(Map<String, dynamic> order) {
    return (order['recipient_name'] ??
            order['recipientName'] ??
            order['customer_name'] ??
            order['customerName'] ??
            'Recipient')
        .toString();
  }

  String _recipientProfileUrl(Map<String, dynamic> order) {
    return (order['recipient_profile'] ??
            order['recipientProfile'] ??
            order['customer_profile'] ??
            order['customerProfile'] ??
            '')
        .toString()
        .trim();
  }

  String _recipientContact(Map<String, dynamic> order) {
    return (order['customer_phone'] ??
            order['customerPhone'] ??
            order['customer_contact'] ??
            order['customerContact'] ??
            order['phone'] ??
            order['phone_number'] ??
            '')
        .toString()
        .trim();
  }

  String _deliveryAddress(Map<String, dynamic> order) {
    return (order['delivery_address'] ??
            order['deliveryAddress'] ??
            order['address'] ??
            'No address')
        .toString();
  }

  List<Map<String, dynamic>> _filterMyDeliveries(
    List<Map<String, dynamic>> riderOrders,
    int filter,
  ) {
    bool isTerminal(String s) {
      return s == 'delivered' ||
          s == 'completed' ||
          s == 'returned' ||
          s == 'failed';
    }

    // 0 = Assigned: awaiting accept / not yet in the "active" pipeline.
    // 1 = Active: accepted and in progress (excludes terminal statuses).
    // Terminal orders only appear under Delivered or Returned / Failed.
    if (filter == 0) {
      return riderOrders.where((order) {
        final s = (order['status'] ?? '').toString().trim().toLowerCase();
        if (isTerminal(s)) return false;
        return s == 'assigned' || s == 'pending';
      }).toList();
    }
    if (filter == 1) {
      return riderOrders.where((order) {
        final s = (order['status'] ?? '').toString().trim().toLowerCase();
        if (isTerminal(s)) return false;
        return s != 'assigned' && s != 'pending';
      }).toList();
    }
    if (filter == 2) {
      return riderOrders.where((order) {
        final s = (order['status'] ?? '').toString().trim().toLowerCase();
        return s == 'delivered' || s == 'completed';
      }).toList();
    }
    return riderOrders.where((order) {
      final s = (order['status'] ?? '').toString().trim().toLowerCase();
      return s == 'returned' || s == 'failed';
    }).toList();
  }

  List<String> _recipientPhoneLines(Map<String, dynamic> order) {
    final raw = _recipientContact(order).trim();
    if (raw.isEmpty) return const [];
    return raw
        .split(RegExp(r'[,;/|]\s*'))
        .map((s) => s.trim())
        .where((s) => s.isNotEmpty)
        .toList();
  }

  bool _orderMatchesDeliveriesSearch(Map<String, dynamic> order, String query) {
    final t = query.trim().toLowerCase();
    if (t.isEmpty) return true;
    final haystack = [
      _orderNumberText(order),
      _recipientFullName(order),
      _deliveryAddress(order),
      _recipientContact(order),
    ].join(' ').toLowerCase();
    return haystack.contains(t);
  }

  void _openRiderOrderDetail(Map<String, dynamic> order) {
    final orderId = (order['id'] ?? '').toString();
    final isDummyId = kRiderUseDummyOrders && _isDummyRiderOrderId(orderId);
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RiderOrderDetailScreen(
          order: order,
          onStatusUpdated: (newStatus) {
            if (isDummyId) {
              setState(() => _dummyStatusOverrides[orderId] = newStatus);
            } else if (orderId.isNotEmpty) {
              final authUser = FirebaseAuth.instance.currentUser;
              final updates = <String, dynamic>{
                'transit_status': _uiStatusToTransitStatus(newStatus),
              };
              // First time the rider acts on an in-transit order, claim it
              // so other riders at the station no longer see it.
              if ((order['rider_uid'] ?? '').toString().trim().isEmpty &&
                  authUser != null) {
                updates['rider_uid'] = authUser.uid;
                updates['rider_email'] = authUser.email ?? '';
                updates['claimed_at'] = FieldValue.serverTimestamp();
              }
              FirebaseFirestore.instance
                  .collection('request_orders')
                  .doc(orderId)
                  .update(updates);
            }
          },
        ),
      ),
    );
  }

  bool _isDummyRiderOrderId(String id) {
    if (id.isEmpty) return false;
    // Dummy orders are seeded with simple ids like "DRP-1042"; real Firestore
    // doc ids are random 20-character strings.
    return id.startsWith('DRP-') || id.startsWith('rider-dummy');
  }

  Widget _buildMyDeliveriesOrderCard(Map<String, dynamic> order) {
    final profileUrl = _recipientProfileUrl(order);
    final fullName = _recipientFullName(order);
    final orderNo = _orderNumberText(order);
    final statusLabel = _orderStatusChipLabel(order);
    final phoneLines = _recipientPhoneLines(order);
    final primaryPhone =
        phoneLines.isNotEmpty ? phoneLines.first : _recipientContact(order);

    Color chipBg;
    Color chipFg;
    if (statusLabel == 'Active') {
      chipBg = const Color(0xFF4CAF50).withOpacity(0.16);
      chipFg = const Color(0xFF2E7D32);
    } else if (statusLabel == 'Completed') {
      chipBg = const Color(0xFFE8F5E9);
      chipFg = const Color(0xFF2E7D32);
    } else if (statusLabel == 'Returned') {
      chipBg = const Color(0xFFE65100).withOpacity(0.14);
      chipFg = const Color(0xFFE65100);
    } else if (statusLabel == 'Failed') {
      chipBg = const Color(0xFFD32F2F).withOpacity(0.14);
      chipFg = const Color(0xFFD32F2F);
    } else {
      chipBg = const Color(0xFF2196F3).withOpacity(0.16);
      chipFg = const Color(0xFF1565C0);
    }

    final notes = _orderNotes(order);
    final gallons = (order['gallons'] as num?)?.toInt() ?? 0;
    final deliveryDate = dpFormatOrderScheduleDate(order);
    final schedule = dpFormatOrderScheduleTime(order);
    final scheduleDue = dpOrderIsSchedulePastDue(order);
    final address = _deliveryAddress(order);
    final payment = _paymentDisplayLabel(order);
    final totalFee = _orderTotalFee(order);
    final isCod = payment == 'COD';

    Widget statusPill() {
      if (statusLabel == 'Completed') {
        return Container(
          padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
          decoration: BoxDecoration(
            color: chipBg,
            borderRadius: BorderRadius.circular(999),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                width: 7,
                height: 7,
                decoration: BoxDecoration(
                  color: chipFg,
                  shape: BoxShape.circle,
                ),
              ),
              const SizedBox(width: 6),
              Text(
                statusLabel,
                style: GoogleFonts.poppins(
                  fontSize: 11.5,
                  fontWeight: FontWeight.w700,
                  color: chipFg,
                ),
              ),
            ],
          ),
        );
      }
      return Container(
        padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
        decoration: BoxDecoration(
          color: chipBg,
          borderRadius: BorderRadius.circular(999),
        ),
        child: Text(
          statusLabel,
          style: GoogleFonts.poppins(
            color: chipFg,
            fontSize: 11.5,
            fontWeight: FontWeight.w700,
          ),
        ),
      );
    }

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(22),
        boxShadow: DPShadows.card,
        border: Border.all(color: DPColors.borderSoft),
      ),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: const Color(0xFFE8F0F8),
                  backgroundImage:
                      profileUrl.isNotEmpty && profileUrl.startsWith('http')
                          ? NetworkImage(profileUrl)
                          : null,
                  child: profileUrl.isEmpty || !profileUrl.startsWith('http')
                      ? const Icon(Icons.person_rounded,
                          color: Color(0xFF0C2F56), size: 28)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        fullName,
                        style: GoogleFonts.poppins(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: DPColors.ink,
                        ),
                      ),
                      const SizedBox(height: 3),
                      Text(
                        'Order #$orderNo',
                        style: GoogleFonts.poppins(
                          fontSize: 13,
                          fontWeight: FontWeight.w600,
                          color: DPColors.textMuted,
                        ),
                      ),
                      if (phoneLines.isNotEmpty)
                        ...phoneLines.map(
                          (p) => Padding(
                            padding: const EdgeInsets.only(top: 2),
                            child: Row(
                              children: [
                                const Icon(Icons.phone_rounded,
                                    size: 14, color: DPColors.textMuted),
                                const SizedBox(width: 6),
                                Expanded(
                                  child: Text(
                                    p,
                                    style: GoogleFonts.poppins(
                                      fontSize: 12.5,
                                      fontWeight: FontWeight.w600,
                                      color: DPColors.text,
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                    ],
                  ),
                ),
                Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    Material(
                      color: const Color(0xFFE8F5E9),
                      shape: const CircleBorder(),
                      child: InkWell(
                        customBorder: const CircleBorder(),
                        onTap: primaryPhone.isEmpty
                            ? null
                            : () => _launchDialer(primaryPhone),
                        child: Padding(
                          padding: const EdgeInsets.all(10),
                          child: Icon(
                            Icons.phone_rounded,
                            size: 22,
                            color: primaryPhone.isEmpty
                                ? Colors.black26
                                : const Color(0xFF2E7D32),
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 10),
                    statusPill(),
                    if (scheduleDue) ...[
                      const SizedBox(height: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: const Color(0xFFE65100).withOpacity(0.14),
                          borderRadius: BorderRadius.circular(999),
                          border: Border.all(
                            color: const Color(0xFFE65100).withOpacity(0.35),
                          ),
                        ),
                        child: Text(
                          'Due',
                          style: GoogleFonts.poppins(
                            fontSize: 11,
                            fontWeight: FontWeight.w800,
                            color: const Color(0xFFE65100),
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ],
            ),
            const SizedBox(height: 14),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(14),
              decoration: BoxDecoration(
                color: const Color(0xFFF3F6FA),
                borderRadius: BorderRadius.circular(16),
                border: Border.all(color: const Color(0xFFE3EAF2)),
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Row(
                    children: [
                      const Icon(Icons.water_drop_rounded,
                          size: 18, color: DPColors.blueAccent2),
                      const SizedBox(width: 8),
                      Text(
                        '$gallons gallon${gallons == 1 ? '' : 's'}',
                        style: GoogleFonts.poppins(
                          fontSize: 13.5,
                          fontWeight: FontWeight.w700,
                          color: Colors.black,
                        ).copyWith(inherit: false),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.center,
                    children: [
                      const Icon(Icons.payments_rounded,
                          size: 18, color: DPColors.textMuted),
                      const SizedBox(width: 8),
                      Container(
                        padding: const EdgeInsets.symmetric(
                            horizontal: 10, vertical: 5),
                        decoration: BoxDecoration(
                          color: isCod
                              ? const Color(0xFFFFF3E0)
                              : const Color(0xFFE8F5E9),
                          borderRadius: BorderRadius.circular(10),
                          border: Border.all(
                            color: isCod
                                ? const Color(0xFFFFB74D).withOpacity(0.65)
                                : DPColors.successSoft,
                          ),
                        ),
                        child: Text(
                          isCod ? 'COD' : payment,
                          style: GoogleFonts.poppins(
                            fontSize: 12,
                            fontWeight: FontWeight.w800,
                            color: isCod
                                ? const Color(0xFFE65100)
                                : DPColors.success,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.calendar_month_rounded,
                          size: 18, color: DPColors.textMuted),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          '$deliveryDate · $schedule',
                          style: GoogleFonts.poppins(
                            fontSize: 13.2,
                            fontWeight: FontWeight.w600,
                            height: 1.35,
                            color: Colors.black,
                          ).copyWith(inherit: false),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Icon(Icons.location_on_rounded,
                          size: 20, color: Color(0xFFD32F2F)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          address,
                          style: GoogleFonts.poppins(
                            fontSize: 13,
                            height: 1.35,
                            color: DPColors.text,
                            fontWeight: FontWeight.w500,
                          ),
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
            if (notes != '—') ...[
              const SizedBox(height: 12),
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const Icon(Icons.notes_rounded,
                      size: 18, color: DPColors.textMuted),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'Notes: $notes',
                      style: GoogleFonts.poppins(
                          fontSize: 13, height: 1.35, color: DPColors.text),
                    ),
                  ),
                ],
              ),
            ],
            const SizedBox(height: 14),
            Row(
              crossAxisAlignment: CrossAxisAlignment.center,
              children: [
                Expanded(
                  child: Text(
                    'PHP ${totalFee.toStringAsFixed(2)}',
                    style: GoogleFonts.poppins(
                      fontSize: 21,
                      fontWeight: FontWeight.w800,
                      color: const Color(0xFF1565C0),
                    ),
                  ),
                ),
                FilledButton(
                  onPressed: () => _openRiderOrderDetail(order),
                  style: dpPrimaryButtonStyle(
                    background: DPColors.navy,
                    foreground: Colors.white,
                    radius: 14,
                    padding: const EdgeInsets.symmetric(
                        horizontal: 18, vertical: 12),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text('View Order',
                          style:
                              GoogleFonts.poppins(fontWeight: FontWeight.w700)),
                      const SizedBox(width: 4),
                      const Icon(Icons.arrow_forward_rounded, size: 18),
                    ],
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  // ── History helpers ────────────────────────────────────────

  Widget _buildHistoryCard(Map<String, dynamic> order) {
    final historyStatus =
        (order['status'] ?? 'delivered').toString().trim().toLowerCase();
    final profileUrl = _recipientProfileUrl(order);
    final fullName = _recipientFullName(order);
    final orderNo = _orderNumberText(order);
    final stationName =
        (order['station_name'] ?? order['stationName'] ?? 'DropPoint Station')
            .toString();
    final gallons = (order['gallons'] as num?)?.toInt() ?? 0;
    final address = _deliveryAddress(order);
    final payment = _paymentDisplayLabel(order);
    final isCod = payment == 'COD';
    final totalFee = _orderTotalFee(order);
    final collectFee = (order['collection_fee'] as num?)?.toDouble() ??
        (order['collectionFee'] as num?)?.toDouble() ??
        0.0;

    // Date completed: use delivery_date or createdAt
    final dateCompleted = _formatDeliveryDate(
      order['delivery_date'] ??
          order['deliveryDate'] ??
          order['createdAt'] ??
          order['created_at'],
    );
    final timeCompleted = dpFormatOrderScheduleTime(order);

    final products = () {
      final raw = order['products'] ?? order['items'] ?? order['order_items'];
      if (raw is List) return raw;
      return [];
    }();

    return Container(
      margin: const EdgeInsets.only(bottom: 14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: DPShadows.card,
        border: Border.all(color: DPColors.borderSoft),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // ── Top: avatar, name, delivered badge ──────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 12),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                CircleAvatar(
                  radius: 26,
                  backgroundColor: const Color(0xFFEAF4FC),
                  backgroundImage:
                      profileUrl.isNotEmpty && profileUrl.startsWith('http')
                          ? NetworkImage(profileUrl)
                          : null,
                  child: profileUrl.isEmpty || !profileUrl.startsWith('http')
                      ? const Icon(Icons.person_rounded,
                          color: Color(0xFF0C2F56), size: 28)
                      : null,
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        fullName,
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: Colors.black87,
                        ),
                      ),
                      const SizedBox(height: 2),
                      Text(
                        'Order #$orderNo',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.black.withOpacity(0.5),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      if (_recipientContact(order).isNotEmpty) ...[
                        const SizedBox(height: 4),
                        Row(
                          children: [
                            Icon(Icons.phone_rounded,
                                size: 13,
                                color: Colors.black.withOpacity(0.55)),
                            const SizedBox(width: 4),
                            Text(
                              _recipientContact(order),
                              style: TextStyle(
                                color: Colors.black.withOpacity(0.7),
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ],
                  ),
                ),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: (historyStatus == 'failed'
                            ? const Color(0xFFD32F2F)
                            : historyStatus == 'returned'
                                ? const Color(0xFFE65100)
                                : const Color(0xFF2E7D32))
                        .withOpacity(0.12),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        historyStatus == 'failed'
                            ? Icons.cancel_rounded
                            : historyStatus == 'returned'
                                ? Icons.assignment_return_rounded
                                : Icons.check_circle_rounded,
                        size: 12,
                        color: historyStatus == 'failed'
                            ? const Color(0xFFD32F2F)
                            : historyStatus == 'returned'
                                ? const Color(0xFFE65100)
                                : const Color(0xFF2E7D32),
                      ),
                      const SizedBox(width: 4),
                      Text(
                        historyStatus == 'failed'
                            ? 'Failed'
                            : historyStatus == 'returned'
                                ? 'Returned'
                                : 'Delivered',
                        style: TextStyle(
                          color: historyStatus == 'failed'
                              ? const Color(0xFFD32F2F)
                              : historyStatus == 'returned'
                                  ? const Color(0xFFE65100)
                                  : const Color(0xFF2E7D32),
                          fontSize: 11,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),

          // ── Divider ──────────────────────────────────────────
          Divider(height: 1, color: Colors.black.withOpacity(0.06)),

          // ── Details grid ─────────────────────────────────────
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                // Station
                _historyDetailRow(Icons.store_rounded, stationName),
                const SizedBox(height: 8),
                // Gallons + products
                _historyDetailRow(
                  Icons.water_drop_rounded,
                  '$gallons gallon${gallons != 1 ? 's' : ''}'
                  '${products.isNotEmpty ? " · ${products.length} item${products.length != 1 ? 's' : ''}" : ""}',
                ),
                const SizedBox(height: 8),
                // Address
                _historyDetailRow(Icons.location_on_rounded, address),
                const SizedBox(height: 8),
                // Date & time
                _historyDetailRow(
                  Icons.calendar_today_rounded,
                  '$dateCompleted · $timeCompleted',
                ),
              ],
            ),
          ),

          // ── Bottom: payment + amount + view button ────────────
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 16),
            decoration: const BoxDecoration(
              color: Color(0xFFF8FAFD),
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(18)),
            ),
            child: Row(
              children: [
                // Payment badge
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 5),
                  decoration: BoxDecoration(
                    color: isCod
                        ? const Color(0xFFFFF3E0)
                        : const Color(0xFFE8F5E9),
                    borderRadius: BorderRadius.circular(999),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        isCod
                            ? Icons.money_rounded
                            : Icons.phone_android_rounded,
                        size: 13,
                        color: isCod
                            ? const Color(0xFFE65100)
                            : const Color(0xFF2E7D32),
                      ),
                      const SizedBox(width: 5),
                      Text(
                        payment,
                        style: TextStyle(
                          color: isCod
                              ? const Color(0xFFE65100)
                              : const Color(0xFF2E7D32),
                          fontSize: 11.5,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ],
                  ),
                ),
                const Spacer(),
                Column(
                  crossAxisAlignment: CrossAxisAlignment.end,
                  children: [
                    if (isCod && collectFee > 0) ...[
                      Text(
                        'Collected: PHP ${collectFee.toStringAsFixed(2)}',
                        style: const TextStyle(
                          fontSize: 11,
                          color: Color(0xFFE65100),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                      const SizedBox(height: 2),
                    ],
                    Text(
                      'PHP ${totalFee.toStringAsFixed(2)}',
                      style: const TextStyle(
                        fontSize: 16,
                        fontWeight: FontWeight.w900,
                        color: Color(0xFF0C2F56),
                      ),
                    ),
                  ],
                ),
                const SizedBox(width: 12),
                OutlinedButton(
                  onPressed: () => _openRiderOrderDetail(order),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: const Color(0xFF0C2F56),
                    side: const BorderSide(color: Color(0xFF0C2F56)),
                    padding:
                        const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                    shape: RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(10)),
                    textStyle: const TextStyle(
                        fontSize: 12, fontWeight: FontWeight.w700),
                  ),
                  child: const Text('Details'),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  Widget _historyDetailRow(IconData icon, String text) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Icon(icon, size: 15, color: Colors.black38),
        const SizedBox(width: 8),
        Expanded(
          child: Text(
            text,
            style: TextStyle(
              fontSize: 13,
              color: Colors.black.withOpacity(0.65),
              height: 1.35,
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildOrderCard(Map<String, dynamic> order) {
    final customerName = (order['customer_name'] ??
            order['customerName'] ??
            order['user_name'] ??
            order['userName'] ??
            'Customer')
        .toString();
    final status = (order['status'] ?? 'Pending').toString();
    final amount = (order['totalAmount'] as num?)?.toDouble() ?? 0.0;
    final fee = (order['collection_fee'] as num?)?.toDouble() ??
        (order['collectionFee'] as num?)?.toDouble() ??
        0.0;

    return Container(
      margin: const EdgeInsets.only(bottom: 10),
      padding: const EdgeInsets.all(14),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(16),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            customerName,
            style: const TextStyle(
              color: Colors.black87,
              fontWeight: FontWeight.w700,
              fontSize: 15,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Status: $status',
            style: TextStyle(
              color: Colors.black.withOpacity(0.7),
              fontSize: 12.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(height: 6),
          Text(
            'Order Amount: PHP ${amount.toStringAsFixed(2)}',
            style: const TextStyle(color: Colors.black87, fontSize: 13),
          ),
          Text(
            'Collection Fee: PHP ${fee.toStringAsFixed(2)}',
            style: const TextStyle(color: Colors.black87, fontSize: 13),
          ),
        ],
      ),
    );
  }

  String _formatScheduledTime(dynamic raw) {
    DateTime? dt;
    if (raw is Timestamp) {
      dt = raw.toDate();
    } else if (raw is DateTime) {
      dt = raw;
    } else if (raw is String) {
      dt = DateTime.tryParse(raw);
    }
    if (dt == null) return 'Not set';
    final hour = dt.hour % 12 == 0 ? 12 : dt.hour % 12;
    final minute = dt.minute.toString().padLeft(2, '0');
    final ampm = dt.hour >= 12 ? 'PM' : 'AM';
    return '$hour:$minute $ampm';
  }

  Widget _assignedOrderPreviewCard(Map<String, dynamic> order) {
    final profileUrl = (order['recipient_profile'] ??
            order['recipientProfile'] ??
            order['customer_profile'] ??
            order['customerProfile'] ??
            '')
        .toString()
        .trim();
    final fullName = (order['recipient_name'] ??
            order['recipientName'] ??
            order['customer_name'] ??
            order['customerName'] ??
            'Recipient')
        .toString();
    final shortAddr = _shortAddressLine(order);
    final contact = _recipientContact(order);
    final badge = _riderPipelineBadge(order);
    final gallons = ((order['gallons'] as num?)?.toInt() ?? 0);
    final scheduled = dpFormatOrderScheduleTime(order);
    final scheduleDue = dpOrderIsSchedulePastDue(order);
    final amount = _orderTotalFee(order);

    return Container(
      margin: const EdgeInsets.only(bottom: 12),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        boxShadow: [...DPShadows.sm, ...DPShadows.card],
        border: Border.all(color: DPColors.borderSoft),
      ),
      child: Material(
        color: Colors.transparent,
        borderRadius: BorderRadius.circular(20),
        clipBehavior: Clip.antiAlias,
        child: InkWell(
          onTap: () => _openRiderOrderDetail(order),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(14, 14, 14, 12),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    CircleAvatar(
                      radius: 24,
                      backgroundColor: const Color(0xFFEAF4FC),
                      backgroundImage: (profileUrl.isNotEmpty &&
                              profileUrl.startsWith('http'))
                          ? NetworkImage(profileUrl)
                          : null,
                      child:
                          (profileUrl.isEmpty || !profileUrl.startsWith('http'))
                              ? const Icon(Icons.person_rounded,
                                  color: Color(0xFF0C2F56), size: 26)
                              : null,
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            fullName,
                            style: GoogleFonts.poppins(
                              fontSize: 16,
                              fontWeight: FontWeight.w700,
                              color: DPColors.text,
                            ),
                          ),
                          if (contact.isNotEmpty) ...[
                            const SizedBox(height: 2),
                            Row(
                              children: [
                                const Icon(Icons.phone_rounded,
                                    size: 13, color: DPColors.textMuted),
                                const SizedBox(width: 4),
                                Expanded(
                                  child: Text(
                                    contact,
                                    style: GoogleFonts.poppins(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w500,
                                      color: DPColors.textMuted,
                                      height: 1.35,
                                    ),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                ),
                              ],
                            ),
                          ],
                          const SizedBox(height: 2),
                          Text(
                            shortAddr,
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w500,
                              color: DPColors.text,
                              height: 1.35,
                            ),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ],
                      ),
                    ),
                    Container(
                      padding: const EdgeInsets.symmetric(
                          horizontal: 10, vertical: 5),
                      decoration: BoxDecoration(
                        color: badge.$2,
                        borderRadius: BorderRadius.circular(999),
                      ),
                      child: Text(
                        badge.$1,
                        style: GoogleFonts.poppins(
                          color: badge.$3,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 12),
                Container(
                  padding: const EdgeInsets.only(top: 10),
                  decoration: const BoxDecoration(
                    border: Border(top: BorderSide(color: DPColors.borderSoft)),
                  ),
                  child: Row(
                    children: [
                      const Icon(Icons.water_drop_rounded,
                          size: 17, color: DPColors.blueAccent2),
                      const SizedBox(width: 6),
                      Expanded(
                        child: Text(
                          '$gallons gallon${gallons == 1 ? '' : 's'} · ${_paymentDisplayLabel(order)} · $scheduled${scheduleDue ? ' · Due' : ''}',
                          style: GoogleFonts.poppins(
                            fontSize: 13,
                            fontWeight: FontWeight.w500,
                            color: DPColors.textMuted,
                            height: 1.35,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      Text(
                        'PHP ${amount.toStringAsFixed(0)}',
                        style: GoogleFonts.poppins(
                          fontSize: 14,
                          fontWeight: FontWeight.w700,
                          color: DPColors.navy,
                        ),
                      ),
                    ],
                  ),
                ),
                const SizedBox(height: 10),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton.icon(
                    onPressed: () => _openRiderOrderDetail(order),
                    style: TextButton.styleFrom(
                      foregroundColor: DPColors.navy,
                      padding: const EdgeInsets.symmetric(horizontal: 8),
                      minimumSize: Size.zero,
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    icon: const Icon(Icons.visibility_rounded, size: 19),
                    label: Text(
                      'View order',
                      style: GoogleFonts.poppins(
                        fontSize: 14,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final authUser = FirebaseAuth.instance.currentUser;
    if (authUser == null) {
      return const _SplashLoader();
    }

    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FB),
      body: SafeArea(
        child: StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('riders')
              .where('email', isEqualTo: authUser.email)
              .limit(1)
              .snapshots(),
          builder: (context, riderSnapshot) {
            if (riderSnapshot.connectionState == ConnectionState.waiting) {
              return const Center(child: CircularProgressIndicator());
            }
            final riderDoc = riderSnapshot.data?.docs.isNotEmpty == true
                ? riderSnapshot.data!.docs.first
                : null;
            if (riderDoc == null) {
              return const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: Text(
                    'Rider profile not found. Please contact admin.',
                    style: TextStyle(color: Colors.black87),
                    textAlign: TextAlign.center,
                  ),
                ),
              );
            }

            final riderData = riderDoc.data();
            final fname =
                (riderData['fname']?.toString().trim().isNotEmpty ?? false)
                    ? riderData['fname'].toString().trim()
                    : 'Rider';
            final lname = riderData['lname']?.toString().trim() ?? '';
            final fullName = lname.isEmpty ? fname : '$fname $lname';
            final riderEmail =
                (riderData['email']?.toString() ?? '').trim().toLowerCase();
            final riderUid =
                (riderData['firebase_uid']?.toString() ?? authUser.uid).trim();
            final riderId = (riderData['rider_id'] ?? '').toString().trim();
            // Station the rider is hired at — used to scope which `request_orders`
            // they pull. Without it we can't show any real orders.
            final riderStationId =
                (riderData['station_id'] ?? '').toString().trim();
            final stationDocStreamId = riderStationId.isEmpty
                ? '__droppoint_no_station__'
                : riderStationId;

            return StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('stations')
                  .doc(stationDocStreamId)
                  .snapshots(),
              builder: (context, stationSnap) {
                final stationLive = stationSnap.data?.data();

                return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: riderStationId.isEmpty
                      ? const Stream<
                          QuerySnapshot<Map<String, dynamic>>>.empty()
                      : FirebaseFirestore.instance
                          .collection('request_orders')
                          .where('station_id', isEqualTo: riderStationId)
                          .snapshots(),
                  builder: (context, orderSnapshot) {
                    final orderDocs = orderSnapshot.data?.docs ?? const [];

                    // Normalize every request_orders doc into the rider-friendly
                    // schema, then keep only orders this rider should see:
                    //   - in-transit available pool (no rider has claimed yet), OR
                    //   - orders this rider has already claimed/handled.
                    var riderOrders = orderDocs
                        .map((d) => _normalizeRequestOrder(d.id, d.data()))
                        .where((order) {
                      final transit = (order['transit_status'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase();
                      final claimedBy =
                          (order['rider_uid'] ?? '').toString().trim();
                      if (transit == 'in_transit' && claimedBy.isEmpty) {
                        return true; // available pool
                      }
                      return claimedBy == riderUid;
                    }).toList();

                    // Make sure we have customer name/contact/profile for every
                    // visible order — fetched once per uid and cached. Then merge
                    // those fields into each order map so the existing card/detail
                    // helpers (`customer_name`, `customer_profile`, etc.) just work.
                    for (final o in riderOrders) {
                      final uid = (o['customer_uid'] ?? o['userId'] ?? '')
                          .toString()
                          .trim();
                      if (uid.isNotEmpty &&
                          !_customerInfoCache.containsKey(uid) &&
                          !_customerInfoFetching.contains(uid)) {
                        WidgetsBinding.instance.addPostFrameCallback(
                          (_) => _ensureCustomerInfo(uid),
                        );
                      }
                    }
                    riderOrders =
                        riderOrders.map(_augmentWithCustomerInfo).toList();

                    // Fire-and-forget notifications for newly-assigned orders.
                    // Uses deterministic notification ids so each (order, rider)
                    // only ever produces a single notification.
                    WidgetsBinding.instance.addPostFrameCallback((_) {
                      for (final o in riderOrders) {
                        final transit = (o['transit_status'] ?? '')
                            .toString()
                            .trim()
                            .toLowerCase();
                        final claimedBy =
                            (o['rider_uid'] ?? '').toString().trim();
                        if (transit != 'in_transit' || claimedBy.isNotEmpty) {
                          continue;
                        }
                        final id = (o['id'] ?? '').toString();
                        if (id.isEmpty) continue;
                        RiderOrderNotifier.notifyIfNewInTransit(
                          orderId: id,
                          order: o,
                          riderUid: riderUid,
                        );
                      }
                    });

                    if (kRiderUseDummyOrders && riderOrders.isEmpty) {
                      riderOrders = _buildRiderDummyOrders().map((o) {
                        final id = (o['id'] ?? '').toString();
                        if (_dummyStatusOverrides.containsKey(id)) {
                          return {...o, 'status': _dummyStatusOverrides[id]!};
                        }
                        return o;
                      }).toList();
                    }

                    final todaysDeliveries =
                        riderOrders.where(_isTodayOrder).length;
                    double sumCompletedEarnings(
                        bool Function(Map<String, dynamic> o) predicate) {
                      return riderOrders.fold<double>(0.0, (total, order) {
                        final status = (order['status'] ?? '')
                            .toString()
                            .trim()
                            .toLowerCase();
                        if (status != 'delivered' && status != 'completed') {
                          return total;
                        }
                        if (!predicate(order)) return total;
                        return total + _orderRiderEarningsPhp(order);
                      });
                    }

                    /// All delivered/completed orders in this rider view (lifetime / session scope).
                    final allTimeEarnedPhp = sumCompletedEarnings((_) => true);

                    /// Completed today (by [delivered_at], same idea as today's route meters).
                    final todayEarnedPhp =
                        sumCompletedEarnings(_wasDeliveredToday);

                    final activeOrders = riderOrders.where((order) {
                      final status = (order['status'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase();
                      return status != 'delivered' &&
                          status != 'completed' &&
                          status != 'returned' &&
                          status != 'failed';
                    }).toList();
                    final assignedOrdersNewest = [...activeOrders]
                      ..sort((a, b) {
                        final aTime = _orderScheduledAt(a) ??
                            _orderCreatedAt(a) ??
                            DateTime.fromMillisecondsSinceEpoch(
                                8640000000000000);
                        final bTime = _orderScheduledAt(b) ??
                            _orderCreatedAt(b) ??
                            DateTime.fromMillisecondsSinceEpoch(
                                8640000000000000);
                        return aTime.compareTo(bTime);
                      });
                    final assignedPreview =
                        assignedOrdersNewest.take(3).toList();
                    final historyOrders = riderOrders.where((order) {
                      final status = (order['status'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase();
                      return status == 'delivered' ||
                          status == 'completed' ||
                          status == 'returned' ||
                          status == 'failed';
                    }).toList();
                    final historyOrdersFiltered = historyOrders
                        .where((o) => _historyOrderMatchesTimeFilter(
                            o, _deliveryHistoryTimeFilter))
                        .toList();
                    final dkRaw = riderData['today_distance_km'] ??
                        riderData['distance_traveled_km'];
                    final todayRouteMetersSum =
                        _todayCompletedDeliveryMeters(riderOrders);
                    final distanceChip = _formatTodayDeliveryDistance(
                        todayRouteMetersSum, dkRaw is num ? dkRaw : null);
                    final rtRaw = riderData['rating'] ??
                        riderData['avg_rating'] ??
                        riderData['avg_delivery_rating'];
                    final rcRaw = riderData['delivery_rating_count'];

                    final dashboardBody = SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Container(
                            width: double.infinity,
                            decoration: const BoxDecoration(
                              gradient: DPGradients.brand,
                              borderRadius: BorderRadius.vertical(
                                bottom: Radius.circular(28),
                              ),
                            ),
                            padding: const EdgeInsets.fromLTRB(20, 22, 20, 22),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'Welcome back',
                                            style: GoogleFonts.poppins(
                                              fontSize: 15,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white
                                                  .withOpacity(0.9),
                                              height: 1.3,
                                            ),
                                          ),
                                          const SizedBox(height: 2),
                                          Text(
                                            '$fullName 🛵',
                                            style:
                                                DPText.h2(color: Colors.white),
                                          ),
                                          const SizedBox(height: 10),
                                        ],
                                      ),
                                    ),
                                    Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.end,
                                      children: [
                                        Container(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 11, vertical: 6),
                                          decoration: BoxDecoration(
                                            color: Colors.white.withOpacity(
                                                _riderShowsOnline(riderData)
                                                    ? 0.2
                                                    : 0.12),
                                            borderRadius:
                                                BorderRadius.circular(999),
                                            border: Border.all(
                                              color: Colors.white
                                                  .withOpacity(0.35),
                                            ),
                                          ),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              Icon(
                                                Icons.circle,
                                                size: 10,
                                                color: _riderShowsOnline(
                                                        riderData)
                                                    ? const Color(0xFF00D4A8)
                                                    : Colors.white54,
                                              ),
                                              const SizedBox(width: 6),
                                              Text(
                                                _riderShowsOnline(riderData)
                                                    ? 'Online'
                                                    : 'Offline',
                                                style: GoogleFonts.poppins(
                                                  color: Colors.white,
                                                  fontSize: 11.5,
                                                  fontWeight: FontWeight.w700,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        const SizedBox(height: 8),
                                        NotificationBell(
                                          recipientId: authUser.uid,
                                          recipientRole: 'rider',
                                          iconColor: Colors.white,
                                        ),
                                      ],
                                    ),
                                  ],
                                ),
                                Container(
                                  width: double.infinity,
                                  padding:
                                      const EdgeInsets.fromLTRB(16, 16, 16, 14),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.13),
                                    borderRadius: BorderRadius.circular(22),
                                    border: Border.all(
                                        color: Colors.white.withOpacity(0.22)),
                                    boxShadow: [
                                      BoxShadow(
                                        color: Colors.black.withOpacity(0.12),
                                        blurRadius: 18,
                                        offset: const Offset(0, 8),
                                      ),
                                    ],
                                  ),
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        'TODAY\'S EARNINGS',
                                        style: DPText.eyebrow(
                                            color:
                                                Colors.white.withOpacity(0.9)),
                                      ),
                                      const SizedBox(height: 4),
                                      Text(
                                        'PHP ${todayEarnedPhp.toStringAsFixed(0)}',
                                        style: GoogleFonts.poppins(
                                          color: Colors.white,
                                          fontSize: 34,
                                          fontWeight: FontWeight.w800,
                                          height: 1.05,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        'Total completed: PHP ${allTimeEarnedPhp.toStringAsFixed(0)}',
                                        style: DPText.small(
                                          color: Colors.white.withOpacity(0.86),
                                        ),
                                        maxLines: 2,
                                        overflow: TextOverflow.ellipsis,
                                      ),
                                      const SizedBox(height: 14),
                                      Row(
                                        children: [
                                          Expanded(
                                            child: _dashEarningsPill(
                                                '$todaysDeliveries',
                                                'Deliveries'),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: _dashEarningsPill(
                                                distanceChip,
                                                todayRouteMetersSum > 0
                                                    ? 'Route (today)'
                                                    : 'Distance'),
                                          ),
                                          const SizedBox(width: 8),
                                          Expanded(
                                            child: _dashEarningsRatingPill(
                                                rtRaw, rcRaw),
                                          ),
                                        ],
                                      ),
                                      if (riderStationId.isNotEmpty) ...[
                                        const SizedBox(height: 12),
                                        Text(
                                          (stationLive?['name'] ??
                                                  riderData['station_name'] ??
                                                  'Station')
                                              .toString(),
                                          style: DPText.small(
                                              color: Colors.white
                                                  .withOpacity(0.88)),
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                      ],
                                    ],
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: _dashboardDateCard(),
                          ),
                          const SizedBox(height: 20),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: Row(
                              children: [
                                Expanded(
                                  child: Text(
                                    'Active Deliveries',
                                    style: GoogleFonts.poppins(
                                      color: Colors.black87,
                                      fontSize: 20,
                                      fontWeight: FontWeight.w800,
                                      height: 1.2,
                                    ),
                                  ),
                                ),
                                TextButton(
                                  onPressed: () =>
                                      setState(() => _selectedNavIndex = 1),
                                  child: const Text(
                                    'See all',
                                    style: TextStyle(
                                      fontWeight: FontWeight.w700,
                                      color: Color(0xFF0C2F56),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                          Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 16),
                            child: assignedPreview.isEmpty
                                ? Container(
                                    width: double.infinity,
                                    padding: const EdgeInsets.all(14),
                                    decoration: BoxDecoration(
                                      color: Colors.white,
                                      borderRadius: BorderRadius.circular(18),
                                      boxShadow: [...DPShadows.sm, ...DPShadows.card],
                                      border: Border.all(
                                          color: DPColors.borderSoft),
                                    ),
                                    child: const Text(
                                      'No active deliveries queued.',
                                      style: TextStyle(
                                        color: Colors.black54,
                                        fontSize: 14,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                                  )
                                : Column(
                                    children: assignedPreview
                                        .map(_assignedOrderPreviewCard)
                                        .toList(),
                                  ),
                          ),
                          const SizedBox(height: 20),
                        ],
                      ),
                    );

                    final deliveriesBase =
                        _filterMyDeliveries(riderOrders, _myDeliveriesFilter)
                          ..sort((a, b) {
                            final aT = _orderScheduledAt(a) ??
                                _orderCreatedAt(a) ??
                                DateTime.fromMillisecondsSinceEpoch(
                                    8640000000000000);
                            final bT = _orderScheduledAt(b) ??
                                _orderCreatedAt(b) ??
                                DateTime.fromMillisecondsSinceEpoch(
                                    8640000000000000);
                            return aT.compareTo(bT);
                          });
                    final myDeliveriesFiltered = deliveriesBase
                        .where((o) => _orderMatchesDeliveriesSearch(
                            o, _deliveriesSearchController.text))
                        .toList();

                    final nTabAssigned =
                        _filterMyDeliveries(riderOrders, 0).length;
                    final nTabActive =
                        _filterMyDeliveries(riderOrders, 1).length;
                    final nTabDelivered =
                        _filterMyDeliveries(riderOrders, 2).length;
                    final nTabReturned =
                        _filterMyDeliveries(riderOrders, 3).length;

                    final rtOrd = riderData['rating'] ??
                        riderData['avg_rating'] ??
                        riderData['avg_delivery_rating'];
                    final rcOrd = riderData['delivery_rating_count'];
                    final ordersRatingStr = rtOrd is num
                        ? '${rtOrd.toStringAsFixed(1)}★'
                            '${rcOrd is num && rcOrd.toInt() > 0 ? ' (${rcOrd.toInt()})' : ''}'
                        : '—';

                    Widget ordersHeaderStat(String value, String subtitle) {
                      return Expanded(
                        child: Container(
                          padding: const EdgeInsets.symmetric(
                              vertical: 11, horizontal: 8),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.14),
                            borderRadius: BorderRadius.circular(14),
                            border: Border.all(
                                color: Colors.white.withOpacity(0.22)),
                          ),
                          child: Column(
                            children: [
                              Text(
                                value,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: GoogleFonts.poppins(
                                  fontSize: 13,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.white,
                                ),
                              ),
                              const SizedBox(height: 2),
                              Text(
                                subtitle,
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                textAlign: TextAlign.center,
                                style: GoogleFonts.poppins(
                                  fontSize: 10,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.white.withOpacity(0.75),
                                ),
                              ),
                            ],
                          ),
                        ),
                      );
                    }

                    Widget filterChip(String label, int index, int count) {
                      final selected = _myDeliveriesFilter == index;
                      return Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Material(
                          color: selected ? DPColors.navy : Colors.white,
                          elevation: selected ? 3 : 1,
                          shadowColor: Colors.black.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () =>
                                setState(() => _myDeliveriesFilter = index),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    label,
                                    style: GoogleFonts.poppins(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: selected
                                          ? Colors.white
                                          : DPColors.ink,
                                    ),
                                  ),
                                  const SizedBox(width: 8),
                                  Container(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 6, vertical: 2),
                                    decoration: BoxDecoration(
                                      borderRadius: BorderRadius.circular(999),
                                      color: selected
                                          ? Colors.white24
                                          : DPColors.navy.withOpacity(0.1),
                                    ),
                                    constraints: const BoxConstraints(
                                        minWidth: 22, minHeight: 20),
                                    alignment: Alignment.center,
                                    child: Text(
                                      '$count',
                                      style: GoogleFonts.poppins(
                                        fontSize: 10,
                                        fontWeight: FontWeight.w800,
                                        color: selected
                                            ? Colors.white
                                            : DPColors.navy,
                                      ),
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }

                    Widget historyTimeFilterChip(
                        String title, String caption, int filterIndex) {
                      final selected = _deliveryHistoryTimeFilter == filterIndex;
                      return Padding(
                        padding: const EdgeInsets.only(right: 10),
                        child: Material(
                          color: selected ? DPColors.navy : Colors.white,
                          elevation: selected ? 3 : 1,
                          shadowColor: Colors.black.withOpacity(0.12),
                          borderRadius: BorderRadius.circular(999),
                          child: InkWell(
                            borderRadius: BorderRadius.circular(999),
                            onTap: () => setState(
                                () => _deliveryHistoryTimeFilter = filterIndex),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 14, vertical: 10),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    title,
                                    style: GoogleFonts.poppins(
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w700,
                                      color: selected
                                          ? Colors.white
                                          : DPColors.ink,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    caption,
                                    style: GoogleFonts.poppins(
                                      fontSize: 10,
                                      fontWeight: FontWeight.w600,
                                      color: selected
                                          ? Colors.white.withOpacity(0.78)
                                          : DPColors.textMuted,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      );
                    }

                    final ordersBody = SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 96),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            width: double.infinity,
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Color(0xFF0A2844),
                                  Color(0xFF0C2F56),
                                  Color(0xFF1565C0),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              borderRadius: BorderRadius.vertical(
                                  bottom: Radius.circular(28)),
                            ),
                            padding: const EdgeInsets.fromLTRB(20, 22, 20, 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Row(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Expanded(
                                      child: Column(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Text(
                                            'My Deliveries',
                                            style: GoogleFonts.poppins(
                                              fontSize: 24,
                                              fontWeight: FontWeight.w800,
                                              color: Colors.white,
                                              height: 1.15,
                                            ),
                                          ),
                                          const SizedBox(height: 6),
                                          Text(
                                            'Manage and track assigned orders',
                                            style: GoogleFonts.poppins(
                                              fontSize: 14,
                                              fontWeight: FontWeight.w600,
                                              color: Colors.white
                                                  .withOpacity(0.82),
                                              height: 1.35,
                                            ),
                                          ),
                                        ],
                                      ),
                                    ),
                                    Material(
                                      color: Colors.white.withOpacity(0.18),
                                      shape: const CircleBorder(),
                                      child: InkWell(
                                        customBorder: const CircleBorder(),
                                        onTap: () => setState(() {
                                          _deliveriesSearchExpanded =
                                              !_deliveriesSearchExpanded;
                                          if (!_deliveriesSearchExpanded) {
                                            _deliveriesSearchController.clear();
                                          }
                                        }),
                                        child: Padding(
                                          padding: const EdgeInsets.all(10),
                                          child: Icon(
                                            _deliveriesSearchExpanded
                                                ? Icons.close_rounded
                                                : Icons.search_rounded,
                                            color: Colors.white,
                                            size: 22,
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                                if (_deliveriesSearchExpanded) ...[
                                  const SizedBox(height: 12),
                                  TextField(
                                    controller: _deliveriesSearchController,
                                    onChanged: (_) => setState(() {}),
                                    style: GoogleFonts.poppins(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w500,
                                    ),
                                    cursorColor: Colors.white,
                                    decoration: InputDecoration(
                                      hintText:
                                          'Search by name, order #, phone, address…',
                                      hintStyle: GoogleFonts.poppins(
                                        fontSize: 13,
                                        color: Colors.white.withOpacity(0.55),
                                        fontWeight: FontWeight.w500,
                                      ),
                                      prefixIcon: Icon(
                                        Icons.search_rounded,
                                        color: Colors.white.withOpacity(0.7),
                                      ),
                                      filled: true,
                                      fillColor:
                                          Colors.white.withOpacity(0.12),
                                      isDense: true,
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(
                                          color: Colors.white.withOpacity(0.25),
                                        ),
                                      ),
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(
                                          color: Colors.white.withOpacity(0.25),
                                        ),
                                      ),
                                      focusedBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(14),
                                        borderSide: BorderSide(
                                          color:
                                              Colors.white.withOpacity(0.85),
                                          width: 1.2,
                                        ),
                                      ),
                                    ),
                                  ),
                                ],
                                const SizedBox(height: 16),
                                Row(
                                  children: [
                                    ordersHeaderStat(
                                        '$todaysDeliveries', 'Today'),
                                    const SizedBox(width: 14),
                                    ordersHeaderStat(
                                      'PHP ${allTimeEarnedPhp.toStringAsFixed(0)}',
                                      'Earnings',
                                    ),
                                    const SizedBox(width: 14),
                                    ordersHeaderStat(
                                        ordersRatingStr, 'Rating'),
                                  ],
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          SingleChildScrollView(
                            scrollDirection: Axis.horizontal,
                            padding: const EdgeInsets.symmetric(horizontal: 12),
                            child: Row(
                              children: [
                                filterChip('Assigned', 0, nTabAssigned),
                                filterChip('Active', 1, nTabActive),
                                filterChip('Delivered', 2, nTabDelivered),
                                filterChip(
                                    'Returned / Failed', 3, nTabReturned),
                              ],
                            ),
                          ),
                          const SizedBox(height: 10),
                          if (myDeliveriesFiltered.isEmpty)
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                              child: Container(
                                width: double.infinity,
                                padding: const EdgeInsets.all(22),
                                decoration: BoxDecoration(
                                  color: Colors.white,
                                  borderRadius: BorderRadius.circular(20),
                                  boxShadow: DPShadows.sm,
                                  border:
                                      Border.all(color: DPColors.borderSoft),
                                ),
                                child: Text(
                                  deliveriesBase.isEmpty
                                      ? (_myDeliveriesFilter == 2
                                          ? 'No delivered orders yet.'
                                          : _myDeliveriesFilter == 1
                                              ? 'No active orders.'
                                              : _myDeliveriesFilter == 3
                                                  ? 'No returned or failed orders.'
                                                  : 'No assigned orders yet.')
                                      : 'No orders match your search.',
                                  style: GoogleFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w500,
                                    color: Colors.black54,
                                  ),
                                ),
                              ),
                            )
                          else
                            Padding(
                              padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                              child: Column(
                                children: [
                                  ...myDeliveriesFiltered
                                      .map(_buildMyDeliveriesOrderCard),
                                ],
                              ),
                            ),
                        ],
                      ),
                    );

                    // ── History Screen ────────────────────────────────
                    final historyBody = SingleChildScrollView(
                      padding: const EdgeInsets.only(bottom: 96),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Container(
                            width: double.infinity,
                            decoration: const BoxDecoration(
                              gradient: LinearGradient(
                                colors: [
                                  Color(0xFF0A2844),
                                  Color(0xFF0C2F56),
                                  Color(0xFF1565C0),
                                ],
                                begin: Alignment.topLeft,
                                end: Alignment.bottomRight,
                              ),
                              borderRadius: BorderRadius.vertical(
                                  bottom: Radius.circular(28)),
                            ),
                            padding:
                                const EdgeInsets.fromLTRB(20, 22, 20, 20),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  'Delivery History',
                                  style: GoogleFonts.poppins(
                                    fontSize: 24,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                    height: 1.15,
                                  ),
                                ),
                                const SizedBox(height: 6),
                                Text(
                                  'Your completed deliveries',
                                  style: GoogleFonts.poppins(
                                    fontSize: 14,
                                    fontWeight: FontWeight.w600,
                                    color: Colors.white.withOpacity(0.82),
                                    height: 1.35,
                                  ),
                                ),
                              ],
                            ),
                          ),
                          const SizedBox(height: 14),
                          if (historyOrders.isEmpty)
                            Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 16),
                              child: Center(
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                      vertical: 48),
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 72,
                                        height: 72,
                                        decoration: BoxDecoration(
                                          color: const Color(0xFFE3F2FD),
                                          borderRadius:
                                              BorderRadius.circular(999),
                                        ),
                                        child: const Icon(
                                          Icons.history_rounded,
                                          size: 36,
                                          color: Color(0xFF1565C0),
                                        ),
                                      ),
                                      const SizedBox(height: 16),
                                      const Text(
                                        'No deliveries yet',
                                        style: TextStyle(
                                          fontSize: 16,
                                          fontWeight: FontWeight.w700,
                                          color: Colors.black54,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      const Text(
                                        'Completed orders will appear here.',
                                        style: TextStyle(
                                            fontSize: 13,
                                            color: Colors.black38),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            )
                          else
                            Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                SingleChildScrollView(
                                  scrollDirection: Axis.horizontal,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12),
                                  child: Row(
                                    children: [
                                      historyTimeFilterChip(
                                        'Recent',
                                        'Last 29 days',
                                        0,
                                      ),
                                      historyTimeFilterChip(
                                        'Long ago',
                                        '30+ days ago',
                                        1,
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 10),
                                if (historyOrdersFiltered.isEmpty)
                                  Padding(
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16),
                                    child: Container(
                                      width: double.infinity,
                                      padding: const EdgeInsets.all(20),
                                      decoration: BoxDecoration(
                                        color: Colors.white,
                                        borderRadius: BorderRadius.circular(18),
                                        border: Border.all(
                                            color: DPColors.borderSoft),
                                        boxShadow: DPShadows.sm,
                                      ),
                                      child: Text(
                                        'No deliveries in this period.',
                                        textAlign: TextAlign.center,
                                        style: GoogleFonts.poppins(
                                          fontSize: 14,
                                          fontWeight: FontWeight.w600,
                                          color: Colors.black54,
                                        ),
                                      ),
                                    ),
                                  )
                                else
                                  Padding(
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 0, 16, 24),
                                    child: Column(
                                      children: [
                                        ...historyOrdersFiltered
                                            .map(_buildHistoryCard),
                                      ],
                                    ),
                                  ),
                              ],
                            ),
                        ],
                      ),
                    );

                    final routeBody = StationMapScreen(
                      riderTodayDeliveries:
                          _todayRouteMapOrders(riderOrders),
                      onRiderDummyStatusChanged:
                          kRiderUseDummyOrders
                              ? (id, status) => setState(
                                    () => _dummyStatusOverrides[id] = status,
                                  )
                              : null,
                      riderAssignedStationDocId: riderStationId.isNotEmpty
                          ? riderStationId
                          : null,
                    );
                    final deliveredDoneGallons = historyOrders.where((order) {
                      final st = (order['status'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase();
                      return st == 'delivered' || st == 'completed';
                    }).fold<int>(
                      0,
                      (acc, o) => acc + ((o['gallons'] as num?)?.toInt() ?? 0),
                    );
                    final riderCompletedCount = historyOrders.where((order) {
                      final st = (order['status'] ?? '')
                          .toString()
                          .trim()
                          .toLowerCase();
                      return st == 'delivered' || st == 'completed';
                    }).length;
                    final ratingRaw = riderData['rating'] ??
                        riderData['avg_rating'] ??
                        riderData['avg_delivery_rating'];
                    final rcProf = riderData['delivery_rating_count'];
                    final riderRatingFormatted = ratingRaw is num
                        ? '${ratingRaw.toStringAsFixed(1)}★'
                            '${rcProf is num && rcProf.toInt() > 0 ? ' (${rcProf.toInt()})' : ''}'
                        : null;

                    final profileBody = RiderProfileTabContent(
                      riderDocId: riderDoc.id,
                      riderData: riderData,
                      deliveredGallonsTotal: deliveredDoneGallons,
                      completedDeliveriesCount: riderCompletedCount,
                      ratingDisplay: riderRatingFormatted,
                    );

                    Widget page;
                    if (_selectedNavIndex == 1) {
                      page = ordersBody;
                    } else if (_selectedNavIndex == 2) {
                      page = historyBody;
                    } else if (_selectedNavIndex == 3) {
                      page = routeBody;
                    } else if (_selectedNavIndex == 4) {
                      page = profileBody;
                    } else {
                      page = dashboardBody;
                    }

                    return page;
                  },
                );
              },
            );
          },
        ),
      ),
      bottomNavigationBar: Builder(
        builder: (context) {
          const double navRadius = 28;
          return SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [DPColors.navy, DPColors.blue],
                    begin: Alignment.bottomLeft,
                    end: Alignment.topRight,
                  ),
                  borderRadius: BorderRadius.circular(navRadius),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.20),
                      blurRadius: 20,
                      offset: const Offset(0, 10),
                      spreadRadius: 0,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(navRadius),
                  child: BottomNavigationBar(
                    currentIndex: _selectedNavIndex,
                    backgroundColor: Colors.transparent,
                    elevation: 0,
                    type: BottomNavigationBarType.fixed,
                    selectedItemColor: Colors.white,
                    unselectedItemColor: Colors.white.withOpacity(0.55),
                    selectedIconTheme:
                        const IconThemeData(color: Colors.white, size: 26),
                    unselectedIconTheme: IconThemeData(
                      color: Colors.white.withOpacity(0.55),
                      size: 24,
                    ),
                    selectedLabelStyle: GoogleFonts.poppins(
                      fontWeight: FontWeight.w700,
                      fontSize: 12,
                      color: Colors.white,
                    ),
                    unselectedLabelStyle: GoogleFonts.poppins(
                      fontWeight: FontWeight.w500,
                      fontSize: 11,
                      color: Colors.white.withOpacity(0.55),
                    ),
                    onTap: (index) => setState(() => _selectedNavIndex = index),
                    items: const [
                      BottomNavigationBarItem(
                        icon: Icon(Icons.home_outlined),
                        activeIcon: Icon(Icons.home_rounded),
                        label: 'Dashboard',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.list_alt_outlined),
                        activeIcon: Icon(Icons.list_alt_rounded),
                        label: 'Orders',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.history_outlined),
                        activeIcon: Icon(Icons.history_rounded),
                        label: 'History',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.alt_route_outlined),
                        activeIcon: Icon(Icons.alt_route),
                        label: 'Route',
                      ),
                      BottomNavigationBarItem(
                        icon: Icon(Icons.person_outline_rounded),
                        activeIcon: Icon(Icons.person_rounded),
                        label: 'Profile',
                      ),
                    ],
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

class RiderProfileTabContent extends StatefulWidget {
  const RiderProfileTabContent({
    super.key,
    required this.riderDocId,
    required this.riderData,
    this.deliveredGallonsTotal = 0,
    this.completedDeliveriesCount = 0,
    this.ratingDisplay,
  });

  final String riderDocId;
  final Map<String, dynamic> riderData;
  final int deliveredGallonsTotal;
  final int completedDeliveriesCount;
  final String? ratingDisplay;

  @override
  State<RiderProfileTabContent> createState() => _RiderProfileTabContentState();
}

class _RiderProfileTabContentState extends State<RiderProfileTabContent> {
  bool _uploadingPhoto = false;

  String? _profileImageUrlFromMap(Map<String, dynamic> data) {
    final p = data['profile']?.toString().trim();
    if (p != null && p.isNotEmpty) return p;
    final legacy = data['profile_image_url']?.toString().trim();
    if (legacy != null && legacy.isNotEmpty) return legacy;
    return null;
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
      request.fields['public_id'] = 'rider_${widget.riderDocId}';
    }
    request.files.add(await http.MultipartFile.fromPath('file', path));

    final streamed = await request.send().timeout(const Duration(seconds: 60));
    return http.Response.fromStream(streamed);
  }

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
            err.isNotEmpty ? err : _cloudinaryErrorMessage(res.body));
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

  Future<void> _saveProfileImageUrl(String url) async {
    await FirebaseFirestore.instance
        .collection('riders')
        .doc(widget.riderDocId)
        .update({
      'profile': url,
    });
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

  @override
  Widget build(BuildContext context) {
    final riderData = widget.riderData;
    final fname = riderData['fname']?.toString().trim() ?? '';
    final lname = riderData['lname']?.toString().trim() ?? '';
    final fullName =
        lname.isEmpty ? (fname.isEmpty ? 'Rider' : fname) : '$fname $lname';
    final phone = riderData['phone_number']?.toString() ?? '—';
    final email = riderData['email']?.toString() ?? '—';
    final photoUrl = _profileImageUrlFromMap(riderData);
    final gallonsLabel = '${widget.deliveredGallonsTotal}';
    final ordersLabel = '${widget.completedDeliveriesCount}';
    final ratingLabel = widget.ratingDisplay ?? '—';

    Widget detailTile(IconData icon, String label, String value) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
        child: Row(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Container(
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(
                color: DPColors.infoSoft,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, color: DPColors.blueAccent2, size: 22),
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

    return ColoredBox(
      color: DPColors.surfaceAlt,
      child: SingleChildScrollView(
        padding: const EdgeInsets.only(bottom: 32),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Padding(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 4),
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
                        tooltip: 'Update photo',
                        onPressed: _uploadingPhoto ? null : _pickAndUploadPhoto,
                        icon: Icon(Icons.edit_rounded,
                            color: Colors.orange.shade700, size: 22),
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
                                    color: Colors.white.withOpacity(0.85),
                                    width: 2),
                              ),
                              child: CircleAvatar(
                                key: ValueKey(photoUrl),
                                radius: 36,
                                backgroundColor: Colors.white,
                                backgroundImage:
                                    (photoUrl != null && photoUrl.isNotEmpty)
                                        ? NetworkImage(photoUrl)
                                        : null,
                                child: (photoUrl == null || photoUrl.isEmpty)
                                    ? Icon(Icons.person_rounded,
                                        size: 40, color: Colors.grey.shade400)
                                    : null,
                              ),
                            ),
                            Positioned(
                              right: -2,
                              bottom: 0,
                              child: Material(
                                color: kBrandBlue,
                                shape: const CircleBorder(),
                                elevation: 3,
                                child: InkWell(
                                  customBorder: const CircleBorder(),
                                  onTap: _uploadingPhoto
                                      ? null
                                      : _pickAndUploadPhoto,
                                  child: Padding(
                                    padding: const EdgeInsets.all(8),
                                    child: _uploadingPhoto
                                        ? const SizedBox(
                                            width: 18,
                                            height: 18,
                                            child: CircularProgressIndicator(
                                              strokeWidth: 2,
                                              color: Colors.white,
                                            ),
                                          )
                                        : const Icon(Icons.camera_alt_rounded,
                                            color: Colors.white, size: 18),
                                  ),
                                ),
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Padding(
                            padding: const EdgeInsets.only(right: 36),
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                Text(
                                  fullName,
                                  style: DPText.h2(color: Colors.white),
                                ),
                                const SizedBox(height: 4),
                                Text(
                                  email,
                                  style: DPText.small(
                                      color: Colors.white.withOpacity(0.88)),
                                  maxLines: 2,
                                  overflow: TextOverflow.ellipsis,
                                ),
                                const SizedBox(height: 10),
                                Container(
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 12, vertical: 6),
                                  decoration: BoxDecoration(
                                    color: Colors.white.withOpacity(0.2),
                                    borderRadius: BorderRadius.circular(999),
                                    border: Border.all(
                                        color: Colors.white.withOpacity(0.35)),
                                  ),
                                  child: Row(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      const Icon(Icons.verified_rounded,
                                          color: Colors.white, size: 16),
                                      const SizedBox(width: 6),
                                      Text(
                                        'Rider account',
                                        style: GoogleFonts.poppins(
                                          color: Colors.white,
                                          fontWeight: FontWeight.w700,
                                          fontSize: 12,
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
                children: [
                  Expanded(
                    child: DPMetricCard(
                      label: 'Gallons',
                      value: gallonsLabel,
                      icon: Icons.water_drop_rounded,
                      tint: DPColors.blueAccent2,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DPMetricCard(
                      label: 'Orders',
                      value: ordersLabel,
                      icon: Icons.inventory_2_rounded,
                      tint: DPColors.success,
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: DPMetricCard(
                      label: 'Rating',
                      value: ratingLabel,
                      icon: Icons.star_rounded,
                      tint: const Color(0xFFFFB300),
                    ),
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
                        detailTile(
                            Icons.alternate_email_rounded, 'Email', email),
                        const Divider(height: 1),
                        detailTile(Icons.phone_iphone_rounded, 'Contact number',
                            phone),
                      ],
                    ),
                  ),
                  const SizedBox(height: 28),
                  FilledButton.icon(
                    onPressed: () => FirebaseAuth.instance.signOut(),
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
  }
}

/// Month header + week strip (same UI as user dashboard date card).
Widget _dashboardDateCard() {
  final now = DateTime.now();
  const wdLetter = ['M', 'T', 'W', 'T', 'F', 'S', 'S'];
  final startOfWeek = now.subtract(Duration(days: now.weekday - 1));
  return DPCard(
    padding: const EdgeInsets.all(16),
    radius: 20,
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text(
              _dashboardMonthYearToday(),
              style: DPText.h4(),
            ),
            Row(
              children: [
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () {},
                  icon: const Icon(Icons.chevron_left, color: Colors.black54),
                ),
                IconButton(
                  padding: EdgeInsets.zero,
                  constraints: const BoxConstraints(),
                  onPressed: () {},
                  icon:
                      const Icon(Icons.chevron_right, color: Colors.black54),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 6),
        Text(
          _dashboardFormatFullDateToday(),
          style: DPText.small(color: DPColors.textMuted),
        ),
        const SizedBox(height: 14),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: List.generate(7, (i) {
            final day = startOfWeek.add(Duration(days: i));
            final isToday = day.year == now.year &&
                day.month == now.month &&
                day.day == now.day;
            return Expanded(
              child: Column(
                children: [
                  Text(
                    wdLetter[day.weekday - 1],
                    style: DPText.eyebrow(color: DPColors.textFaint),
                  ),
                  const SizedBox(height: 6),
                  Container(
                    padding:
                        const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                    decoration: BoxDecoration(
                      color: isToday ? DPColors.blueAccent : Colors.transparent,
                      borderRadius: BorderRadius.circular(10),
                    ),
                    child: Text(
                      '${day.day}',
                      style: TextStyle(
                        fontWeight:
                            isToday ? FontWeight.w800 : FontWeight.w600,
                        color: isToday ? Colors.white : DPColors.text,
                        fontSize: 13,
                      ),
                    ),
                  ),
                ],
              ),
            );
          }),
        ),
      ],
    ),
  );
}

String _dashboardFormatFullDateToday() {
  final d = DateTime.now();
  const weekdays = [
    'Monday',
    'Tuesday',
    'Wednesday',
    'Thursday',
    'Friday',
    'Saturday',
    'Sunday',
  ];
  const months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return '${weekdays[d.weekday - 1]}, ${months[d.month - 1]} ${d.day}, ${d.year}';
}

String _dashboardMonthYearToday() {
  final d = DateTime.now();
  const months = [
    'January',
    'February',
    'March',
    'April',
    'May',
    'June',
    'July',
    'August',
    'September',
    'October',
    'November',
    'December',
  ];
  return '${months[d.month - 1]} ${d.year}';
}

class UserDashboardScreen extends StatefulWidget {
  const UserDashboardScreen({super.key});

  @override
  State<UserDashboardScreen> createState() => _UserDashboardScreenState();
}

class _UserDashboardScreenState extends State<UserDashboardScreen> {
  int _selectedNavIndex = 0;

  @override
  void initState() {
    super.initState();
    _addSeedStationsIfEmpty();
  }

  Future<void> _addSeedStationsIfEmpty() async {
    await seedPanaboStations();
  }

  List<_StationDistance> _getSortedStations(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> stations,
    double? userLat,
    double? userLng,
  ) {
    final mapped = stations.map((doc) {
      final data = doc.data();
      final lat = (data['latitude'] as num?)?.toDouble();
      final lng = (data['longitude'] as num?)?.toDouble();
      final distanceKm =
          (userLat != null && userLng != null && lat != null && lng != null)
              ? Geolocator.distanceBetween(userLat, userLng, lat, lng) / 1000
              : double.infinity;
      return _StationDistance(doc: doc, distanceKm: distanceKm);
    }).toList();

    mapped.sort((a, b) => a.distanceKm.compareTo(b.distanceKm));
    return mapped;
  }

  /// Recommended strip: verified + rating, then distance when tied.
  List<_StationDistance> _pickRecommendedStationDistances(
    List<QueryDocumentSnapshot<Map<String, dynamic>>> allDocs,
    double? userLat,
    double? userLng,
  ) {
    if (allDocs.isEmpty) return [];
    final sortedList = _getSortedStations(allDocs, userLat, userLng);
    final ranked = List<_StationDistance>.from(sortedList);
    ranked.sort((a, b) {
      final da = a.doc.data();
      final db = b.doc.data();
      final va = da['verified'] == true ? 1 : 0;
      final vb = db['verified'] == true ? 1 : 0;
      if (va != vb) return vb.compareTo(va);
      final ra = (da['rating'] as num?)?.toDouble() ?? 0;
      final rb = (db['rating'] as num?)?.toDouble() ?? 0;
      if ((rb - ra).abs() > 0.01) return rb.compareTo(ra);
      return a.distanceKm.compareTo(b.distanceKm);
    });
    return ranked.take(5).toList();
  }

  String _recommendedEtaLabel(double distanceKm) {
    if (distanceKm.isInfinite || distanceKm > 900) return 'Nearby';
    final mins = (distanceKm / 30 * 60).round().clamp(6, 55);
    return '$mins min';
  }

  static const Color _picksOrange = Color(0xFFFF6B00);

  /// Delivo-style horizontal card (tap → station shop).
  Widget _recommendedStationCarouselCard({
    required BuildContext context,
    required _StationDistance entry,
  }) {
    final data = entry.doc.data();
    final name = data['name']?.toString() ?? 'Water station';
    final address = data['address']?.toString() ?? 'Panabo City';
    final rating = (data['rating'] as num?)?.toDouble() ?? 0;
    final price = (data['pricePerGallon'] as num?)?.toDouble() ?? 0;
    final verified = data['verified'] == true;
    final reviewRaw =
        data['reviewCount'] ?? data['reviews'] ?? data['rating_count'];
    final reviewCount =
        reviewRaw is num ? reviewRaw.round().clamp(1, 999999) : 150;
    final urls = data['imageUrls'] as List<dynamic>? ?? [];
    final imageUrl = urls.isNotEmpty && urls.first.toString().startsWith('http')
        ? urls.first.toString()
        : kNearbyStationCardSideImageUrl;
    const cardW = 268.0;
    const imgH = 132.0;
    final eta = _recommendedEtaLabel(entry.distanceKm);
    final openNow = dpStationIsOpenNow();

    return Container(
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(22),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.12),
            blurRadius: 14,
            offset: const Offset(0, 5),
            spreadRadius: 0,
          ),
          BoxShadow(
            color: Colors.black.withOpacity(0.06),
            blurRadius: 4,
            offset: const Offset(0, 1),
          ),
        ],
      ),
      child: ClipRRect(
        borderRadius: BorderRadius.circular(22),
        child: Material(
          color: Colors.white,
          elevation: 0,
          child: SizedBox(
            width: cardW,
            child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              InkWell(
                onTap: () {
                  Navigator.of(context).push<void>(
                    MaterialPageRoute<void>(
                      builder: (_) => StationShopScreen(
                        station: data,
                        stationDocId: entry.doc.id,
                      ),
                    ),
                  );
                },
                child: ClipRRect(
                  borderRadius: const BorderRadius.vertical(
                    top: Radius.circular(22),
                  ),
                  child: SizedBox(
                    height: imgH,
                    width: cardW,
                    child: Stack(
                      fit: StackFit.expand,
                      children: [
                        Image.network(
                          imageUrl,
                          fit: BoxFit.cover,
                          errorBuilder: (_, __, ___) => Container(
                            color: const Color(0xFFF0F0F0),
                            alignment: Alignment.center,
                            child: const Icon(Icons.water_drop_outlined,
                                color: Colors.black26, size: 40),
                          ),
                        ),
                        Positioned(
                          top: 10,
                          right: 10,
                          child: Material(
                            color: Colors.white,
                            shape: const CircleBorder(),
                            child: InkWell(
                              customBorder: const CircleBorder(),
                              onTap: () {},
                              child: const Padding(
                                padding: EdgeInsets.all(8),
                                child: Icon(
                                  Icons.favorite_border_rounded,
                                  color: Color(0xFFE53935),
                                  size: 18,
                                ),
                              ),
                            ),
                          ),
                        ),
                        Positioned(
                          left: 10,
                          bottom: 10,
                          child: DecoratedBox(
                            decoration: BoxDecoration(
                              color: Colors.white,
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Padding(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 6),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.schedule_rounded,
                                      size: 15,
                                      color: Colors.grey.shade800),
                                  const SizedBox(width: 4),
                                  Text(
                                    eta,
                                    style: GoogleFonts.poppins(
                                      fontSize: 13,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.black87,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                        if (!openNow) ...[
                          Positioned.fill(
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black.withOpacity(0.42),
                              ),
                            ),
                          ),
                          Positioned(
                            left: 10,
                            top: 10,
                            child: DecoratedBox(
                              decoration: BoxDecoration(
                                color: Colors.black87,
                                borderRadius: BorderRadius.circular(8),
                              ),
                              child: Padding(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 5),
                                child: Text(
                                  'Closed',
                                  style: GoogleFonts.poppins(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.white,
                                  ),
                                ),
                              ),
                            ),
                          ),
                          Center(
                            child: Padding(
                              padding:
                                  const EdgeInsets.symmetric(horizontal: 12),
                              child: FilledButton(
                                style: FilledButton.styleFrom(
                                  backgroundColor: Colors.white,
                                  foregroundColor: Colors.black,
                                  elevation: 0,
                                  padding: const EdgeInsets.symmetric(
                                      horizontal: 14, vertical: 11),
                                  minimumSize: Size.zero,
                                  tapTargetSize:
                                      MaterialTapTargetSize.shrinkWrap,
                                  shape: RoundedRectangleBorder(
                                    borderRadius: BorderRadius.circular(12),
                                  ),
                                ),
                                onPressed: () {
                                  Navigator.of(context).push<void>(
                                    MaterialPageRoute<void>(
                                      builder: (_) => StationShopScreen(
                                        station: data,
                                        stationDocId: entry.doc.id,
                                      ),
                                    ),
                                  );
                                },
                                child: Text(
                                  'Pre-order for later',
                                  style: GoogleFonts.poppins(
                                    fontSize: 13,
                                    fontWeight: FontWeight.w800,
                                    color: Colors.black,
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ],
                      ],
                    ),
                  ),
                ),
              ),
              Padding(
                padding: const EdgeInsets.fromLTRB(10, 5, 10, 0),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Text(
                      name,
                      maxLines: 1,
                      overflow: TextOverflow.ellipsis,
                      style: GoogleFonts.poppins(
                        fontSize: 16,
                        fontWeight: FontWeight.w800,
                        color: Colors.black87,
                        height: 1.15,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Icon(Icons.storefront_rounded,
                              size: 17, color: _picksOrange),
                        ),
                        const SizedBox(width: 5),
                        Expanded(
                          child: Text(
                            address,
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.poppins(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.black54,
                              height: 1.25,
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Padding(
                          padding: const EdgeInsets.only(top: 1),
                          child: Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Text(
                                rating.toStringAsFixed(1),
                                style: GoogleFonts.poppins(
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                  color: Colors.black87,
                                ),
                              ),
                              const SizedBox(width: 3),
                              const Icon(Icons.star_rounded,
                                  color: Color(0xFFFFC107), size: 17),
                              const SizedBox(width: 2),
                              Text(
                                ' ($reviewCount+)',
                                maxLines: 1,
                                overflow: TextOverflow.fade,
                                softWrap: false,
                                style: GoogleFonts.poppins(
                                  fontSize: 11,
                                  fontWeight: FontWeight.w600,
                                  color: Colors.black45,
                                ),
                              ),
                            ],
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 3),
                    Row(
                      children: [
                        Icon(
                          verified
                              ? Icons.verified_rounded
                              : Icons.verified_outlined,
                          size: 15,
                          color: verified ? kBrandBlue : Colors.black38,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            verified ? 'Verified' : 'Not verified',
                            style: GoogleFonts.poppins(
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                              color: verified ? kBrandBlue : Colors.black45,
                              height: 1.1,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 6),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.end,
                      crossAxisAlignment: CrossAxisAlignment.center,
                      children: [
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 9, vertical: 4),
                          decoration: BoxDecoration(
                            color: DPColors.navy,
                            borderRadius: BorderRadius.circular(16),
                          ),
                          child: Text(
                            price.toStringAsFixed(0),
                            style: GoogleFonts.poppins(
                              fontSize: 13,
                              fontWeight: FontWeight.w800,
                              color: Colors.white,
                              height: 1,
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
        ),
        ),
      ),
    );
  }

  /// White metric cards (mockup: Step to walk / Drink Water style).
  Widget _metricCardWhite(
      String title, String value, IconData icon, Color iconColor,
      {Widget? leading}) {
    return DPMetricCard(
        label: title, value: value, icon: icon, tint: iconColor, leading: leading);
  }

  String _stationPhone(Map<String, dynamic> s) => _formatStationPhoneDisplay(
        s['phone']?.toString() ??
            s['phone_number']?.toString() ??
            s['contact']?.toString(),
      );

  Widget _stationListThumbnail(Map<String, dynamic> station) {
    final urls = station['imageUrls'] as List<dynamic>?;
    final url = (urls != null && urls.isNotEmpty)
        ? urls.first.toString()
        : kNearbyStationCardSideImageUrl;
    if (!url.startsWith('http')) {
      return Container(
        color: const Color(0xFFF0F0F0),
        alignment: Alignment.center,
        child: const Icon(Icons.water_drop_outlined, color: Colors.black26),
      );
    }
    return Image.network(
      url,
      fit: BoxFit.cover,
      loadingBuilder: (context, child, loadingProgress) {
        if (loadingProgress == null) return child;
        return Container(
          color: const Color(0xFFF0F0F0),
          alignment: Alignment.center,
          child: SizedBox(
            width: 22,
            height: 22,
            child: CircularProgressIndicator(
              strokeWidth: 2,
              value: loadingProgress.expectedTotalBytes != null
                  ? loadingProgress.cumulativeBytesLoaded /
                      loadingProgress.expectedTotalBytes!
                  : null,
            ),
          ),
        );
      },
      errorBuilder: (context, error, stackTrace) => Container(
        color: const Color(0xFFF0F0F0),
        alignment: Alignment.center,
        child: const Icon(Icons.water_drop_outlined, color: Colors.black26),
      ),
    );
  }

  Widget _stationCard({
    required BuildContext context,
    required Map<String, dynamic> station,
    required String stationDocId,
    required String name,
    required bool verified,
    required double rating,
    required double distanceKm,
    bool compact = false,
  }) {
    final openNow = dpStationIsOpenNow();
    final filledStars = rating.floor().clamp(0, 5);
    final cardRow = Row(
      crossAxisAlignment: CrossAxisAlignment.center,
      children: [
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                name,
                style: DPText.h4(),
              ),
              const SizedBox(height: 6),
              DPBadge(
                label: openNow ? 'Open now' : 'Closed · $kStationHoursDisplayLabel',
                icon: openNow ? Icons.circle : Icons.circle_outlined,
                color: openNow ? DPColors.success : DPColors.danger,
                background:
                    openNow ? DPColors.successSoft : DPColors.dangerSoft,
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  if (verified) ...[
                    const Icon(Icons.verified, size: 16, color: kBrandBlue),
                    const SizedBox(width: 4),
                    const Text(
                      'Verified',
                      style: TextStyle(
                        color: kBrandBlue,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ] else ...[
                    const Icon(Icons.verified_outlined,
                        size: 16, color: Colors.black45),
                    const SizedBox(width: 4),
                    const Text(
                      'Not verified',
                      style: TextStyle(color: Colors.black54, fontSize: 12),
                    ),
                  ],
                  const SizedBox(width: 10),
                  ...List.generate(
                    5,
                    (index) => Icon(
                      Icons.star,
                      size: 16,
                      color: index < filledStars
                          ? Colors.amber
                          : Colors.black26,
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                '${rating.toStringAsFixed(1)} / 5 reviews',
                style: const TextStyle(color: Colors.black54, fontSize: 12),
              ),
              const SizedBox(height: 8),
              Row(
                children: [
                  const Icon(Icons.phone_in_talk_outlined,
                      size: 16, color: Color(0xFF1565C0)),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _stationPhone(station),
                      style: const TextStyle(
                        color: Color(0xFF111827),
                        fontSize: 13,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                station['contactMessage']?.toString() ?? kStationContactHint,
                style: const TextStyle(
                  color: Colors.black54,
                  fontSize: 11,
                  height: 1.35,
                ),
                maxLines: 2,
                overflow: TextOverflow.ellipsis,
              ),
              const SizedBox(height: 4),
              Text(
                distanceKm.isFinite
                    ? '${distanceKm.toStringAsFixed(2)} km away'
                    : 'Distance unavailable',
                style: const TextStyle(color: Colors.black45, fontSize: 12),
              ),
            ],
          ),
        ),
        const SizedBox(width: 10),
        ClipRRect(
          borderRadius: BorderRadius.circular(14),
          child: SizedBox(
            width: 84,
            height: 84,
            child: _stationListThumbnail(station),
          ),
        ),
      ],
    );

    return Container(
      margin: EdgeInsets.only(bottom: compact ? 10 : 0),
      decoration: BoxDecoration(
        borderRadius: BorderRadius.circular(20),
        color: Colors.white,
        boxShadow: DPShadows.card,
        border: Border.all(color: DPColors.borderSoft, width: 1),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: MainAxisSize.min,
        children: [
          InkWell(
            onTap: () =>
                _showStationDetails(station, stationDocId: stationDocId),
            borderRadius: BorderRadius.circular(20),
            child: Padding(
              padding: const EdgeInsets.all(14),
              child: cardRow,
            ),
          ),
          if (!openNow)
            Padding(
              padding: const EdgeInsets.fromLTRB(14, 0, 14, 14),
              child: SizedBox(
                width: double.infinity,
                child: FilledButton(
                  style: FilledButton.styleFrom(
                    backgroundColor: DPColors.navy,
                    foregroundColor: Colors.white,
                    elevation: 0,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                  onPressed: () {
                    final id = stationDocId.isNotEmpty
                        ? stationDocId
                        : (station['id']?.toString() ?? 'local_station');
                    Navigator.push<void>(
                      context,
                      MaterialPageRoute<void>(
                        builder: (_) => StationShopScreen(
                          station: station,
                          stationDocId: id,
                        ),
                      ),
                    );
                  },
                  child: const Text(
                    'Pre-order for later',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w800,
                      color: Colors.white,
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Future<void> _openChatWithStationData({
    required String stationId,
    required Map<String, dynamic> station,
  }) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final stationName = station['name']?.toString() ?? 'Water Station';
    final imageUrls = (station['imageUrls'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((u) => u.startsWith('http'))
        .toList();
    final stationImage = imageUrls.isNotEmpty ? imageUrls.first : '';

    final userDoc =
        await FirebaseFirestore.instance.collection('user').doc(user.uid).get();
    final userData = userDoc.data() ?? {};
    final fname = userData['fname']?.toString().trim() ?? '';
    final lname = userData['lname']?.toString().trim() ?? '';
    final userName = ('$fname $lname').trim().isNotEmpty
        ? '$fname $lname'.trim()
        : (user.displayName ?? user.email ?? 'User');
    final userProfile = userData['profile']?.toString() ??
        userData['profile_image_url']?.toString() ??
        '';

    await ChatService.openOrCreateChat(
      userId: user.uid,
      userName: userName,
      userProfile: userProfile,
      stationId: stationId,
      stationName: stationName,
      stationImage: stationImage,
    );

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          chatId: ChatService.chatIdFor(user.uid, stationId),
          stationName: stationName,
          stationImage: stationImage,
          role: 'user',
        ),
      ),
    );
  }

  void _showStationDetails(
    Map<String, dynamic> station, {
    String stationDocId = '',
  }) {
    final imageUrls = (station['imageUrls'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .toList();
    final certifications = (station['certifications'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .toList();
    final labResultsRaw = station['labResults'];
    final labResults = <MapEntry<String, double>>[];
    if (labResultsRaw is Map<String, dynamic>) {
      const labels = {
        'ph': 'pH',
        'tds': 'TDS',
        'turbidity': 'Turbidity',
        'temperature': 'Temperature',
        'uvIntensity': 'UV intensity',
        'volumetricFlowRate': 'Volumetric flow rate',
      };
      for (final e in labResultsRaw.entries) {
        final v = (e.value as num?)?.toDouble();
        if (v != null) {
          labResults.add(MapEntry(labels[e.key] ?? e.key, v));
        }
      }
    }
    final verified = station['verified'] == true;
    final openNow = dpStationIsOpenNow();
    final rating = (station['rating'] as num?)?.toDouble() ?? 0;
    final price = (station['pricePerGallon'] as num?)?.toDouble() ?? 0;
    final deliveryFee = (station['deliveryFee'] as num?)?.toDouble() ?? 0;
    final filledStars = rating.floor().clamp(0, 5);
    final address = station['address']?.toString() ?? 'N/A';

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.white,
      showDragHandle: true,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (context) {
        return SafeArea(
          child: Padding(
            padding: EdgeInsets.only(
              left: 20,
              right: 20,
              top: 8,
              bottom: MediaQuery.of(context).viewInsets.bottom + 20,
            ),
            child: SingleChildScrollView(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    station['name']?.toString() ?? 'Station',
                    style: const TextStyle(
                      fontSize: 22,
                      fontWeight: FontWeight.w800,
                      color: Colors.black,
                      height: 1.25,
                    ),
                  ),
                  const SizedBox(height: 12),
                  SizedBox(
                    height: 200,
                    width: double.infinity,
                    child: ClipRRect(
                      borderRadius: BorderRadius.circular(16),
                      child: imageUrls.isEmpty
                          ? Container(
                              color: const Color(0xFFF5F5F5),
                              alignment: Alignment.center,
                              child: const Text(
                                'No image available',
                                style: TextStyle(color: Colors.black54),
                              ),
                            )
                          : PageView(
                              children: imageUrls
                                  .map(
                                    (url) => url.startsWith('http')
                                        ? Image.network(
                                            url,
                                            fit: BoxFit.cover,
                                            errorBuilder: (_, __, ___) =>
                                                Container(
                                              color: const Color(0xFFF5F5F5),
                                              alignment: Alignment.center,
                                              child: const Icon(
                                                Icons.broken_image_outlined,
                                                color: Colors.black45,
                                                size: 48,
                                              ),
                                            ),
                                          )
                                        : Container(
                                            color: const Color(0xFFF5F5F5),
                                            alignment: Alignment.center,
                                            child: const Icon(
                                              Icons.image_outlined,
                                              color: Colors.black45,
                                              size: 48,
                                            ),
                                          ),
                                  )
                                  .toList(),
                            ),
                    ),
                  ),
                  const SizedBox(height: 20),
                  Text(
                    address,
                    style: const TextStyle(
                      fontSize: 15,
                      height: 1.45,
                      color: Colors.black87,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  const SizedBox(height: 12),
                  Text(
                    openNow ? 'Open now' : 'Closed now',
                    style: TextStyle(
                      fontSize: 15,
                      fontWeight: FontWeight.w700,
                      color:
                          openNow ? Colors.green.shade700 : Colors.red.shade700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    'Hours: $kStationHoursDisplayLabel',
                    style: TextStyle(
                      fontSize: 13,
                      fontWeight: FontWeight.w600,
                      color: Colors.black.withOpacity(0.55),
                    ),
                  ),
                  if (!openNow) ...[
                    const SizedBox(height: 8),
                    Text(
                      'You can still schedule a delivery during these hours (at least $kStationScheduleMinLeadMinutes minutes from now).',
                      style: TextStyle(
                        fontSize: 13,
                        height: 1.4,
                        color: Colors.black.withOpacity(0.72),
                      ),
                    ),
                  ],
                  if (verified)
                    const Row(
                      children: [
                        Icon(Icons.verified, color: kBrandBlue, size: 22),
                        SizedBox(width: 6),
                        Text(
                          'Verified',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w700,
                            color: kBrandBlue,
                          ),
                        ),
                      ],
                    )
                  else
                    const Row(
                      children: [
                        Icon(Icons.verified_outlined,
                            color: Colors.black45, size: 22),
                        SizedBox(width: 6),
                        Text(
                          'Not verified',
                          style: TextStyle(
                            fontSize: 15,
                            fontWeight: FontWeight.w500,
                            color: Colors.black54,
                          ),
                        ),
                      ],
                    ),
                  const SizedBox(height: 16),
                  Row(
                    children: [
                      ...List.generate(
                        5,
                        (index) => Icon(
                          Icons.star_rounded,
                          size: 22,
                          color: index < filledStars
                              ? Colors.amber
                              : Colors.black26,
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        '${rating.toStringAsFixed(1)} / 5',
                        style: const TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w600,
                          color: Colors.black,
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 10),
                  Row(
                    children: [
                      const Icon(Icons.phone_in_talk_outlined,
                          size: 18, color: Color(0xFF1565C0)),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Text(
                          _formatStationPhoneDisplay(
                            station['phone']?.toString() ??
                                station['phone_number']?.toString() ??
                                station['contact']?.toString(),
                          ),
                          style: const TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.w600,
                            color: Color(0xFF111827),
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 20),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F7F7),
                      borderRadius: BorderRadius.circular(14),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Per gallon',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.black54,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              'PHP ${price.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: Colors.black,
                              ),
                            ),
                          ],
                        ),
                        const Padding(
                          padding: EdgeInsets.symmetric(vertical: 12),
                          child: Divider(height: 1, color: Color(0xFFE0E0E0)),
                        ),
                        Row(
                          mainAxisAlignment: MainAxisAlignment.spaceBetween,
                          children: [
                            const Text(
                              'Delivery fee',
                              style: TextStyle(
                                fontSize: 13,
                                color: Colors.black54,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                            Text(
                              'PHP ${deliveryFee.toStringAsFixed(2)}',
                              style: const TextStyle(
                                fontSize: 17,
                                fontWeight: FontWeight.w800,
                                color: Colors.black,
                              ),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  if (certifications.isNotEmpty) ...[
                    const SizedBox(height: 22),
                    const Text(
                      'Certifications',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: Colors.black,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...certifications.map(
                      (e) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('• ',
                                style: TextStyle(
                                    color: Colors.black87, fontSize: 15)),
                            Expanded(
                              child: Text(
                                e,
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: Colors.black87,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  if (labResults.isNotEmpty) ...[
                    const SizedBox(height: 16),
                    const Text(
                      'Water lab results',
                      style: TextStyle(
                        fontSize: 14,
                        fontWeight: FontWeight.w800,
                        color: Colors.black,
                        letterSpacing: 0.2,
                      ),
                    ),
                    const SizedBox(height: 8),
                    ...labResults.map(
                      (e) => Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            const Text('• ',
                                style: TextStyle(
                                    color: Colors.black87, fontSize: 15)),
                            Expanded(
                              child: Text(
                                '${e.key}: ${e.value}',
                                style: const TextStyle(
                                  fontSize: 14,
                                  height: 1.4,
                                  color: Colors.black87,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                  const SizedBox(height: 24),
                  SizedBox(
                    width: double.infinity,
                    child: OutlinedButton.icon(
                      style: OutlinedButton.styleFrom(
                        foregroundColor: const Color(0xFF0C2F56),
                        side: const BorderSide(color: Color(0xFF0C2F56)),
                        padding: const EdgeInsets.symmetric(vertical: 14),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () async {
                        Navigator.pop(context);
                        final id = stationDocId.isNotEmpty
                            ? stationDocId
                            : (station['id']?.toString() ?? 'local_station');
                        await _openChatWithStationData(
                          stationId: id,
                          station: station,
                        );
                      },
                      icon: const Icon(Icons.chat_bubble_outline_rounded,
                          size: 20),
                      label: const Text(
                        'Chat with station',
                        style: TextStyle(fontWeight: FontWeight.w700),
                      ),
                    ),
                  ),
                  const SizedBox(height: 10),
                  SizedBox(
                    width: double.infinity,
                    child: FilledButton(
                      style: FilledButton.styleFrom(
                        backgroundColor:
                            openNow ? kBrandBlue : kDpPreOrderAccentColor,
                        foregroundColor:
                            openNow ? Colors.black : Colors.white,
                        elevation: 0,
                        padding: const EdgeInsets.symmetric(vertical: 16),
                        shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(14),
                        ),
                      ),
                      onPressed: () {
                        Navigator.pop(context);
                        final id = stationDocId.isNotEmpty
                            ? stationDocId
                            : (station['id']?.toString() ?? 'local_station');
                        Navigator.push<void>(
                          this.context,
                          MaterialPageRoute<void>(
                            builder: (_) => StationShopScreen(
                              station: station,
                              stationDocId: id,
                            ),
                          ),
                        );
                      },
                      child: Text(
                        openNow ? 'Order now' : 'Pre-order for later',
                        style: TextStyle(
                          fontSize: 16,
                          fontWeight: FontWeight.w800,
                          color: openNow ? Colors.black : Colors.white,
                        ),
                      ),
                    ),
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) {
      return const _SplashLoader();
    }

    return Scaffold(
      backgroundColor: Colors.white,
      extendBody: _selectedNavIndex == 1,
      body: SafeArea(
        bottom: _selectedNavIndex != 1,
        child: StreamBuilder<DocumentSnapshot<Map<String, dynamic>>>(
          stream: FirebaseFirestore.instance
              .collection('user')
              .doc(user.uid)
              .snapshots(),
          builder: (context, userSnapshot) {
            final userData = userSnapshot.data?.data() ?? {};
            final fname =
                (userData['fname']?.toString().trim().isNotEmpty ?? false)
                    ? userData['fname'].toString().trim()
                    : 'User';
            final lnameRaw = userData['lname']?.toString().trim() ?? '';
            final fullName = lnameRaw.isEmpty ? fname : '$fname $lnameRaw';
            final userLat = (userData['latitude'] as num?)?.toDouble();
            final userLng = (userData['longitude'] as num?)?.toDouble();

            return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
              stream: FirebaseFirestore.instance
                  .collection('orders')
                  .where('userId', isEqualTo: user.uid)
                  .snapshots(),
              builder: (context, orderSnapshot) {
                final legacyOrderDocs = orderSnapshot.data?.docs ?? [];

                return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance
                      .collection('request_orders')
                      .where('firebase_uid', isEqualTo: user.uid)
                      .snapshots(),
                  builder: (context, reqSnapshot) {
                    final reqOrderDocs = reqSnapshot.data?.docs ?? [];
                    final stats = UserCompletedOrderStats.aggregateFromDocs(
                      requestOrderDocs: reqOrderDocs,
                      legacyOrderDocs: legacyOrderDocs,
                      uid: user.uid,
                    );
                    final totalGallons = stats.totalGallons;
                    final totalAmount = stats.totalAmountSpent;

                    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                      stream: FirebaseFirestore.instance
                          .collection('stations')
                          .snapshots(),
                      builder: (context, stationSnapshot) {
                        final stationDocs = stationSnapshot.data?.docs ?? [];
                        final sortedStations =
                            _getSortedStations(stationDocs, userLat, userLng);
                        final nearby = sortedStations.length > 1
                            ? sortedStations.skip(1).take(3).toList()
                            : <_StationDistance>[];
                        final recommended = _pickRecommendedStationDistances(
                            stationDocs, userLat, userLng);

                        final dashboardBody = SingleChildScrollView(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Container(
                                width: double.infinity,
                                decoration: const BoxDecoration(
                                  gradient: DPGradients.brand,
                                  borderRadius: BorderRadius.vertical(
                                    bottom: Radius.circular(28),
                                  ),
                                ),
                                padding:
                                    const EdgeInsets.fromLTRB(20, 16, 20, 24),
                                child: Column(
                                  crossAxisAlignment: CrossAxisAlignment.start,
                                  children: [
                                    Padding(
                                      padding:
                                          const EdgeInsets.fromLTRB(0, 0, 0, 0),
                                      child: Row(
                                        crossAxisAlignment:
                                            CrossAxisAlignment.start,
                                        children: [
                                          Expanded(
                                            child: Column(
                                              crossAxisAlignment:
                                                  CrossAxisAlignment.start,
                                              children: [
                                                Text(
                                                  'Good day,',
                                                  style: DPText.body(
                                                      color: Colors.white70),
                                                ),
                                                const SizedBox(height: 4),
                                                Text(
                                                  '$fullName!',
                                                  style: DPText.h2(
                                                      color: Colors.white),
                                                ),
                                              ],
                                            ),
                                          ),
                                          NotificationBell(
                                            recipientId: user.uid,
                                            recipientRole: 'user',
                                            iconColor: Colors.white,
                                          ),
                                        ],
                                      ),
                                    ),
                                    const SizedBox(height: 18),
                                    Padding(
                                      padding: const EdgeInsets.symmetric(
                                          horizontal: 0),
                                      child: Container(
                                        padding: const EdgeInsets.all(20),
                                        decoration: BoxDecoration(
                                          color: Colors.white.withOpacity(0.18),
                                          borderRadius:
                                              BorderRadius.circular(22),
                                          border: Border.all(
                                              color: Colors.white
                                                  .withOpacity(0.25)),
                                        ),
                                        child: Row(
                                          crossAxisAlignment:
                                              CrossAxisAlignment.center,
                                          children: [
                                            Expanded(
                                              child: Column(
                                                crossAxisAlignment:
                                                    CrossAxisAlignment.start,
                                                children: [
                                                  Text(
                                                    'DropPoint',
                                                    style: DPText.h2(
                                                        color: Colors.white),
                                                  ),
                                                  const SizedBox(height: 8),
                                                  Text(
                                                    'Pure and Near, Water made Clear',
                                                    style: DPText.body(
                                                      color: Colors.white
                                                          .withOpacity(0.92),
                                                    ),
                                                  ),
                                                ],
                                              ),
                                            ),
                                            const SizedBox(width: 8),
                                            ClipRRect(
                                              borderRadius:
                                                  BorderRadius.circular(12),
                                              child: Image.network(
                                                kDashboardPromoImageUrl,
                                                width: 100,
                                                height: 100,
                                                fit: BoxFit.cover,
                                                errorBuilder: (_, __, ___) =>
                                                    Container(
                                                  width: 100,
                                                  height: 100,
                                                  color: Colors.white24,
                                                  child: const Icon(Icons.image,
                                                      color: Colors.white70),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                child: Row(
                                  children: [
                                    Expanded(
                                      child: _metricCardWhite(
                                        'Total gallons ordered',
                                        '$totalGallons',
                                        Icons.water_drop_outlined,
                                        const Color(0xFF2196F3),
                                      ),
                                    ),
                                    const SizedBox(width: 12),
                                    Expanded(
                                      child: _metricCardWhite(
                                        'Total amount spent',
                                        totalAmount.toStringAsFixed(2),
                                        Icons.payments_outlined,
                                        const Color(0xFF2196F3),
                                        leading: Text(
                                          '₱',
                                          style: GoogleFonts.poppins(
                                            fontSize: 17,
                                            fontWeight: FontWeight.w800,
                                            color: const Color(0xFF2196F3),
                                          ),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              ),
                              const SizedBox(height: 16),
                              Padding(
                                padding:
                                    const EdgeInsets.symmetric(horizontal: 16),
                                child: _dashboardDateCard(),
                              ),
                              if (recommended.isNotEmpty) ...[
                                const SizedBox(height: 20),
                                Padding(
                                  padding:
                                      const EdgeInsets.symmetric(horizontal: 16),
                                  child: Row(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.center,
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Top picks for you',
                                          style: GoogleFonts.poppins(
                                            fontSize: 18,
                                            fontWeight: FontWeight.w800,
                                            color: Colors.black87,
                                          ),
                                        ),
                                      ),
                                      TextButton(
                                        style: TextButton.styleFrom(
                                          padding: const EdgeInsets.symmetric(
                                              horizontal: 4, vertical: 2),
                                          minimumSize: Size.zero,
                                          tapTargetSize:
                                              MaterialTapTargetSize.shrinkWrap,
                                          foregroundColor: DPColors.navy,
                                        ),
                                        onPressed: () => setState(
                                            () => _selectedNavIndex = 1),
                                        child: Text(
                                          'See all',
                                          style: GoogleFonts.poppins(
                                            fontSize: 13,
                                            fontWeight: FontWeight.w700,
                                            color: DPColors.navy,
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                const SizedBox(height: 12),
                                SizedBox(
                                  height: 268,
                                  child: ListView.separated(
                                    clipBehavior: Clip.none,
                                    scrollDirection: Axis.horizontal,
                                    padding: const EdgeInsets.fromLTRB(
                                        16, 0, 16, 28),
                                    physics: const BouncingScrollPhysics(),
                                    itemCount: recommended.length,
                                    separatorBuilder: (_, __) =>
                                        const SizedBox(width: 14),
                                    itemBuilder: (context, i) {
                                      return _recommendedStationCarouselCard(
                                        context: context,
                                        entry: recommended[i],
                                      );
                                    },
                                  ),
                                ),
                              ],
                              SizedBox(
                                  height:
                                      recommended.isNotEmpty ? 8 : 20),
                              Padding(
                                padding: recommended.isNotEmpty
                                    ? const EdgeInsets.fromLTRB(
                                        16, 0, 16, 24)
                                    : const EdgeInsets.fromLTRB(
                                        16, 8, 16, 24),
                                child: Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.start,
                                  children: [
                                      Text(
                                        'Nearby Water Refilling Stations',
                                        style: GoogleFonts.poppins(
                                          color: Colors.black,
                                          fontSize: 18,
                                          fontWeight: FontWeight.w800,
                                          height: 1.1,
                                        ),
                                      ),
                                      const SizedBox(height: 6),
                                      Text(
                                        kStationContactHint,
                                        style: TextStyle(
                                          color: Colors.black
                                              .withOpacity(0.55),
                                          fontSize: 12,
                                          height: 1.35,
                                        ),
                                      ),
                                      const SizedBox(height: 12),
                                      if (nearby.isEmpty)
                                        const Padding(
                                          padding: EdgeInsets.symmetric(
                                              vertical: 12),
                                          child: Text(
                                            'No nearby stations available.',
                                            style: TextStyle(
                                                color: Colors.black54),
                                          ),
                                        )
                                      else
                                        ...nearby.map(
                                          (entry) => _stationCard(
                                            context: context,
                                            station: entry.doc.data(),
                                            stationDocId: entry.doc.id,
                                            name: entry.doc
                                                    .data()['name']
                                                    ?.toString() ??
                                                'Station',
                                            verified:
                                                entry.doc.data()['verified'] ==
                                                    true,
                                            rating:
                                                (entry.doc.data()['rating']
                                                            as num?)
                                                        ?.toDouble() ??
                                                    0,
                                            distanceKm: entry.distanceKm,
                                            compact: true,
                                          ),
                                        ),
                                      const SizedBox(height: 8),
                                      SizedBox(
                                        width: double.infinity,
                                        child: OutlinedButton.icon(
                                          onPressed: () {
                                            Navigator.push(
                                              context,
                                              MaterialPageRoute<void>(
                                                builder: (_) =>
                                                    const StationMapScreen(),
                                              ),
                                            );
                                          },
                                          style: OutlinedButton.styleFrom(
                                            backgroundColor:
                                                Colors.transparent,
                                            foregroundColor:
                                                const Color(0xFF1C8AF1),
                                          ),
                                          icon: const Icon(Icons.map,
                                              color: Color(0xFF1C8AF1)),
                                          label: const Text(
                                            'Open Station Map',
                                            style: TextStyle(
                                              color: Color(0xFF1C8AF1),
                                              fontWeight: FontWeight.w600,
                                            ),
                                          ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                            ],
                          ),
                        );
                        const profileBody = ProfileTabContent();
                        if (_selectedNavIndex == 1) {
                          return const StationMapScreen();
                        }
                        if (_selectedNavIndex == 2) {
                          return const UserMessagesListScreen();
                        }
                        return _selectedNavIndex == 0
                            ? dashboardBody
                            : profileBody;
                      },
                    );
                  },
                );
              },
            );
          },
        ),
      ),
      bottomNavigationBar: Builder(
        builder: (context) {
          final bar = BottomNavigationBar(
            currentIndex: _selectedNavIndex,
            backgroundColor: Colors.transparent,
            elevation: 0,
            type: BottomNavigationBarType.fixed,
            selectedItemColor: Colors.white,
            unselectedItemColor: Colors.white.withOpacity(0.55),
            selectedIconTheme:
                const IconThemeData(color: Colors.white, size: 26),
            unselectedIconTheme: IconThemeData(
              color: Colors.white.withOpacity(0.55),
              size: 24,
            ),
            selectedLabelStyle: GoogleFonts.poppins(
              fontWeight: FontWeight.w700,
              fontSize: 12,
              color: Colors.white,
            ),
            unselectedLabelStyle: GoogleFonts.poppins(
              fontWeight: FontWeight.w500,
              fontSize: 11,
              color: Colors.white.withOpacity(0.55),
            ),
            onTap: (index) => setState(() => _selectedNavIndex = index),
            items: [
              const BottomNavigationBarItem(
                icon: Icon(Icons.home_outlined),
                activeIcon: Icon(Icons.home_rounded),
                label: 'Home',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.map_outlined),
                activeIcon: Icon(Icons.map_rounded),
                label: 'Stations',
              ),
              BottomNavigationBarItem(
                icon: _UserMessagesNavIcon(uid: user.uid, active: false),
                activeIcon: _UserMessagesNavIcon(uid: user.uid, active: true),
                label: 'Messages',
              ),
              const BottomNavigationBarItem(
                icon: Icon(Icons.person_outline_rounded),
                activeIcon: Icon(Icons.person_rounded),
                label: 'Profile',
              ),
            ],
          );

          const double navRadius = 28;
          return SafeArea(
            top: false,
            minimum: const EdgeInsets.only(bottom: 4),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: const LinearGradient(
                    colors: [DPColors.navy, DPColors.blue],
                    begin: Alignment.bottomLeft,
                    end: Alignment.topRight,
                  ),
                  borderRadius: BorderRadius.circular(navRadius),
                  boxShadow: [
                    BoxShadow(
                      color: Colors.black.withOpacity(0.20),
                      blurRadius: 20,
                      offset: const Offset(0, 10),
                      spreadRadius: 0,
                    ),
                  ],
                ),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(navRadius),
                  child: bar,
                ),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _StationDistance {
  _StationDistance({required this.doc, required this.distanceKm});

  final QueryDocumentSnapshot<Map<String, dynamic>> doc;
  final double distanceKm;
}

class _UserMessagesNavIcon extends StatelessWidget {
  const _UserMessagesNavIcon({required this.uid, required this.active});

  final String uid;
  final bool active;

  @override
  Widget build(BuildContext context) {
    return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
      stream: FirebaseFirestore.instance
          .collection('chats')
          .where('user_id', isEqualTo: uid)
          .snapshots(),
      builder: (context, snap) {
        int unread = 0;
        for (final doc in snap.data?.docs ?? const []) {
          unread += (doc.data()['user_unread'] as num?)?.toInt() ?? 0;
        }
        final iconWidget = Icon(
          active
              ? Icons.chat_bubble_rounded
              : Icons.chat_bubble_outline_rounded,
        );
        if (unread <= 0) return iconWidget;
        return Stack(
          clipBehavior: Clip.none,
          children: [
            iconWidget,
            Positioned(
              right: -8,
              top: -4,
              child: Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
                constraints: const BoxConstraints(minWidth: 18, minHeight: 16),
                decoration: BoxDecoration(
                  color: const Color(0xFFD32F2F),
                  borderRadius: BorderRadius.circular(999),
                  border: Border.all(color: Colors.white, width: 1.5),
                ),
                child: Text(
                  unread > 99 ? '99+' : '$unread',
                  textAlign: TextAlign.center,
                  style: const TextStyle(
                    color: Colors.white,
                    fontSize: 10,
                    fontWeight: FontWeight.w800,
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

class FirebaseSetupRequiredScreen extends StatelessWidget {
  const FirebaseSetupRequiredScreen({super.key, required this.error});

  final String error;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        padding: const EdgeInsets.all(24),
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0C2F56), Color(0xFF76BDE9), Color(0xFF011129)],
          ),
        ),
        child: Center(
          child: Container(
            constraints: const BoxConstraints(maxWidth: 460),
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
              color: Colors.white.withOpacity(0.12),
              borderRadius: BorderRadius.circular(20),
              border: Border.all(color: Colors.white24),
            ),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Firebase setup required',
                  style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 10),
                const Text(
                  'Add your Firebase Android config files to continue:',
                ),
                const SizedBox(height: 8),
                const Text('- android/app/google-services.json'),
                const Text('- project Firebase options via FlutterFire'),
                const SizedBox(height: 12),
                Text(
                  error,
                  style: const TextStyle(fontSize: 12, color: Colors.white70),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

class _SplashLoader extends StatelessWidget {
  const _SplashLoader();

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(999),
              child: Image.asset(
                kAppLogoAsset,
                width: 70,
                height: 70,
                fit: BoxFit.contain,
              ),
            ),
            const SizedBox(height: 24),
            const CircularProgressIndicator(),
          ],
        ),
      ),
    );
  }
}

/// Blocks app use until Firebase Auth marks the email as verified (link in inbox).
/// Syncs Firestore `verification_status` / `email_verified` when verification completes.
class EmailVerificationGateScreen extends StatefulWidget {
  const EmailVerificationGateScreen({super.key});

  @override
  State<EmailVerificationGateScreen> createState() =>
      _EmailVerificationGateScreenState();
}

class _EmailVerificationGateScreenState
    extends State<EmailVerificationGateScreen> {
  bool _busyVerify = false;
  bool _busyResend = false;
  DateTime? _lastResendAt;
  static const _resendCooldown = Duration(seconds: 60);
  static const _resendNetworkTimeout = Duration(seconds: 45);
  static const _reloadTimeout = Duration(seconds: 30);
  static const _firestoreWriteTimeout = Duration(seconds: 25);

  Future<void> _resendEmail() async {
    final now = DateTime.now();
    if (_lastResendAt != null &&
        now.difference(_lastResendAt!) < _resendCooldown) {
      final wait = _resendCooldown - now.difference(_lastResendAt!);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Wait ${wait.inSeconds}s before resending.')),
        );
      }
      return;
    }
    setState(() => _busyResend = true);
    try {
      final u = FirebaseAuth.instance.currentUser;
      if (u == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Session expired. Sign in again.')),
          );
        }
        return;
      }
      await u.sendEmailVerification(kEmailVerificationActionSettings()).timeout(
            _resendNetworkTimeout,
            onTimeout: () => throw TimeoutException(
              'Sending the verification email took too long. Check your connection and try again.',
            ),
          );
      _lastResendAt = DateTime.now();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text(
            'Verification email sent. Check Inbox, Spam, and Promotions — it can take a few minutes.',
          ),
        ),
      );
    } on TimeoutException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message ?? 'Request timed out.')),
      );
    } on FirebaseAuthException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            e.message ??
                '${e.code}. If this persists, wait a few minutes or try another network.',
          ),
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) setState(() => _busyResend = false);
    }
  }

  Future<void> _confirmVerified() async {
    setState(() => _busyVerify = true);
    try {
      final u = FirebaseAuth.instance.currentUser;
      if (u == null) {
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Session expired. Sign in again.')),
          );
        }
        return;
      }
      await u.reload().timeout(
            _reloadTimeout,
            onTimeout: () => throw TimeoutException(
              'Could not refresh your account. Check your connection and try again.',
            ),
          );
      final fresh = FirebaseAuth.instance.currentUser;
      if (fresh?.emailVerified == true && fresh != null) {
        await FirebaseFirestore.instance.collection('user').doc(fresh.uid).set(
          {
            'email_verified': true,
            'verification_status': 'Verified',
          },
          SetOptions(merge: true),
        ).timeout(
          _firestoreWriteTimeout,
          onTimeout: () => throw TimeoutException(
            'Verified, but saving to your profile timed out. Tap again in a moment.',
          ),
        );
      }
      if (!mounted) return;
      if (fresh?.emailVerified != true) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Not verified yet. Open the link in the email from Firebase, then try again.',
            ),
          ),
        );
      }
    } on TimeoutException catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.message ?? 'Request timed out.')),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text(e.toString())),
      );
    } finally {
      if (mounted) setState(() => _busyVerify = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final user = FirebaseAuth.instance.currentUser;
    final email = user?.email ?? '';

    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topLeft,
            end: Alignment.bottomRight,
            colors: [Color(0xFF0C2F56), Color(0xFF76BDE9), Color(0xFF011129)],
          ),
        ),
        child: SafeArea(
          child: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Column(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    ClipRRect(
                      borderRadius: BorderRadius.circular(999),
                      child: Image.asset(kAppLogoAsset,
                          width: 78, height: 78, fit: BoxFit.contain),
                    ),
                    const SizedBox(height: 28),
                    Text(
                      'Verify your email',
                      textAlign: TextAlign.center,
                      style: GoogleFonts.poppins(
                        fontSize: 24,
                        fontWeight: FontWeight.w800,
                        color: Colors.white,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      'We sent a link to:\n$email\n\n'
                      'Open it to activate your account. If nothing arrives, check Spam and the '
                      'Promotions tab — mail from Firebase often lands there. Wait a few minutes, '
                      'then tap Resend.\n\n'
                      'This screen will close automatically after verification.',
                      textAlign: TextAlign.center,
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.92),
                        height: 1.45,
                        fontSize: 14,
                      ),
                    ),
                    const SizedBox(height: 28),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton(
                        onPressed: _busyVerify ? null : _confirmVerified,
                        style: FilledButton.styleFrom(
                          backgroundColor: const Color(0xFF113A67),
                          foregroundColor: Colors.white,
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: _busyVerify
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'I’ve verified — continue',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                      ),
                    ),
                    const SizedBox(height: 12),
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: _busyResend ? null : _resendEmail,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                              color: Colors.white.withOpacity(0.85),
                              width: 1.5),
                          padding: const EdgeInsets.symmetric(vertical: 14),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(14),
                          ),
                        ),
                        child: _busyResend
                            ? const SizedBox(
                                width: 22,
                                height: 22,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                  color: Colors.white,
                                ),
                              )
                            : const Text(
                                'Resend verification email',
                                style: TextStyle(fontWeight: FontWeight.w600),
                              ),
                      ),
                    ),
                    const SizedBox(height: 20),
                    TextButton(
                      onPressed: (_busyVerify || _busyResend)
                          ? null
                          : () => FirebaseAuth.instance.signOut(),
                      child: Text(
                        'Sign out',
                        style: TextStyle(color: Colors.white.withOpacity(0.85)),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

/// Landing page shown when app opens (no user). User/Rider toggle, Sign in/Sign up.
class LandingPage extends StatelessWidget {
  const LandingPage({
    super.key,
    required this.isUserSelected,
    required this.onRoleChanged,
    required this.onSignIn,
    required this.onSignUp,
  });

  final bool isUserSelected;
  final ValueChanged<bool> onRoleChanged;
  final VoidCallback onSignIn;
  final VoidCallback onSignUp;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        width: double.infinity,
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.bottomCenter,
            end: Alignment.topCenter,
            colors: [
              Color(0xFF0C2F56),
              Color(0xFF1E5A8C),
              Color(0xFF73ADD2),
            ],
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              const SizedBox(height: 20),
              _UserRiderToggle(
                isUserSelected: isUserSelected,
                onChanged: onRoleChanged,
              ),
              const Spacer(),
              ClipRRect(
                borderRadius: BorderRadius.circular(999),
                child: Image.asset(
                  kAppLogoAsset,
                  width: 84,
                  height: 84,
                  fit: BoxFit.contain,
                ),
              ),
              const SizedBox(height: 16),
              Text(
                'DropPoint',
                style: GoogleFonts.poppins(
                  fontSize: 28,
                  fontWeight: FontWeight.w800,
                  color: Colors.white,
                ),
              ),
              const SizedBox(height: 6),
              Text(
                'Pure and near. Water made clear.',
                style: GoogleFonts.poppins(
                  fontSize: 14,
                  fontWeight: FontWeight.w500,
                  color: Colors.white.withOpacity(0.9),
                ),
              ),
              const Spacer(),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 24),
                child: RichText(
                  textAlign: TextAlign.center,
                  text: TextSpan(
                    style: GoogleFonts.poppins(
                      fontSize: 26,
                      color: Colors.white,
                      height: 1.3,
                    ),
                    children: [
                      TextSpan(
                        text: "You're in. ",
                        style: GoogleFonts.poppins(
                          fontSize: 26,
                          color: Colors.white,
                          height: 1.3,
                          fontWeight: FontWeight.w400,
                        ),
                      ),
                      TextSpan(
                        text: isUserSelected
                            ? 'Time to refill.'
                            : 'Time to Deliver.',
                        style: GoogleFonts.poppins(
                          fontSize: 26,
                          color: Colors.white,
                          height: 1.3,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              const SizedBox(height: 40),
              Padding(
                padding: const EdgeInsets.symmetric(horizontal: 32),
                child: Column(
                  children: [
                    SizedBox(
                      width: double.infinity,
                      child: OutlinedButton(
                        onPressed: onSignIn,
                        style: OutlinedButton.styleFrom(
                          foregroundColor: Colors.white,
                          side: BorderSide(
                            color: Colors.white.withOpacity(0.85),
                            width: 1.4,
                          ),
                          padding: const EdgeInsets.symmetric(vertical: 16),
                          shape: RoundedRectangleBorder(
                            borderRadius: BorderRadius.circular(16),
                          ),
                        ),
                        child: Text(
                          'Sign in',
                          style: GoogleFonts.poppins(
                            fontWeight: FontWeight.w700,
                            fontSize: 16,
                            color: Colors.white,
                          ),
                        ),
                      ),
                    ),
                    const SizedBox(height: 14),
                    SizedBox(
                      width: double.infinity,
                      child: DecoratedBox(
                        decoration: BoxDecoration(
                          borderRadius: BorderRadius.circular(16),
                          boxShadow: [
                            BoxShadow(
                              color: Colors.black.withOpacity(0.18),
                              blurRadius: 18,
                              offset: const Offset(0, 8),
                            ),
                          ],
                        ),
                        child: FilledButton(
                          onPressed: onSignUp,
                          style: FilledButton.styleFrom(
                            backgroundColor: Colors.white,
                            foregroundColor: const Color(0xFF0C2F56),
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(16),
                            ),
                          ),
                          child: Text(
                            isUserSelected ? 'Sign up' : 'Rider sign up',
                            style: GoogleFonts.poppins(
                              fontWeight: FontWeight.w700,
                              fontSize: 16,
                              color: const Color(0xFF0C2F56),
                            ),
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 40),
              Text(
                'socials',
                style: GoogleFonts.poppins(
                  fontSize: 12,
                  color: Colors.white.withOpacity(0.7),
                ),
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  IconButton(
                    onPressed: () {},
                    icon: Icon(Icons.facebook,
                        color: Colors.white.withOpacity(0.9), size: 28),
                  ),
                  IconButton(
                    onPressed: () {},
                    icon: Icon(Icons.camera_alt,
                        color: Colors.white.withOpacity(0.9), size: 28),
                  ),
                  IconButton(
                    onPressed: () {},
                    icon: Icon(Icons.alternate_email,
                        color: Colors.white.withOpacity(0.9), size: 28),
                  ),
                ],
              ),
              const SizedBox(height: 24),
            ],
          ),
        ),
      ),
    );
  }
}

class _UserRiderToggle extends StatefulWidget {
  const _UserRiderToggle({
    required this.isUserSelected,
    required this.onChanged,
  });

  final bool isUserSelected;
  final ValueChanged<bool> onChanged;

  @override
  State<_UserRiderToggle> createState() => _UserRiderToggleState();
}

class _UserRiderToggleState extends State<_UserRiderToggle> {
  @override
  Widget build(BuildContext context) {
    return Container(
      margin: const EdgeInsets.symmetric(horizontal: 32),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.18),
        borderRadius: BorderRadius.circular(999),
        border: Border.all(color: Colors.white.withOpacity(0.4), width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.15),
            blurRadius: 16,
            offset: const Offset(0, 6),
          ),
        ],
      ),
      child: Row(
        children: [
          Expanded(
            child: GestureDetector(
              onTap: () => widget.onChanged(true),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color:
                      widget.isUserSelected ? Colors.white : Colors.transparent,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: widget.isUserSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.12),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                alignment: Alignment.center,
                child: Text(
                  'User',
                  style: GoogleFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: widget.isUserSelected
                        ? const Color(0xFF0C2F56)
                        : Colors.white,
                  ),
                ),
              ),
            ),
          ),
          Expanded(
            child: GestureDetector(
              onTap: () => widget.onChanged(false),
              child: Container(
                padding: const EdgeInsets.symmetric(vertical: 12),
                decoration: BoxDecoration(
                  color:
                      widget.isUserSelected ? Colors.transparent : Colors.white,
                  borderRadius: BorderRadius.circular(999),
                  boxShadow: !widget.isUserSelected
                      ? [
                          BoxShadow(
                            color: Colors.black.withOpacity(0.12),
                            blurRadius: 8,
                            offset: const Offset(0, 2),
                          ),
                        ]
                      : null,
                ),
                alignment: Alignment.center,
                child: Text(
                  'Rider',
                  style: GoogleFonts.poppins(
                    fontWeight: FontWeight.w700,
                    fontSize: 14,
                    color: widget.isUserSelected
                        ? Colors.white
                        : const Color(0xFF0C2F56),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class UnauthenticatedFlow extends StatefulWidget {
  const UnauthenticatedFlow({super.key});

  @override
  State<UnauthenticatedFlow> createState() => _UnauthenticatedFlowState();
}

class _UnauthenticatedFlowState extends State<UnauthenticatedFlow> {
  bool _showAuth = false;
  bool _initialIsLogin = true;
  bool _isUserSelected = true;
  bool _showRiderAuth = false;
  bool _onboardingPrefsLoaded = false;
  bool _onboardingComplete = false;

  @override
  void initState() {
    super.initState();
    _loadOnboardingFlag();
  }

  Future<void> _loadOnboardingFlag() async {
    final done = await isOnboardingComplete();
    if (!mounted) return;
    setState(() {
      _onboardingComplete = done;
      _onboardingPrefsLoaded = true;
    });
  }

  void _onOnboardingFinished() {
    setState(() => _onboardingComplete = true);
  }

  @override
  Widget build(BuildContext context) {
    if (!_onboardingPrefsLoaded) {
      return const Scaffold(
        body: DecoratedBox(
          decoration: BoxDecoration(gradient: DPGradients.brandDiagonal),
          child: Center(
            child: CircularProgressIndicator(
              color: Colors.white70,
            ),
          ),
        ),
      );
    }
    if (!_onboardingComplete) {
      return DropPointOnboarding(onFinished: _onOnboardingFinished);
    }
    if (_showAuth) {
      if (_showRiderAuth) {
        return RiderAuthScreen(
          initialIsLogin: _initialIsLogin,
          showBackButton: true,
          onBack: () => setState(() => _showAuth = false),
        );
      }
      return AuthScreen(
        initialIsLogin: _initialIsLogin,
        showBackButton: true,
        onBack: () => setState(() => _showAuth = false),
      );
    }
    return LandingPage(
      isUserSelected: _isUserSelected,
      onRoleChanged: (isUser) => setState(() => _isUserSelected = isUser),
      onSignIn: () => setState(() {
        _showAuth = true;
        _initialIsLogin = true;
        _showRiderAuth = !_isUserSelected;
      }),
      onSignUp: () => setState(() {
        _showAuth = true;
        _initialIsLogin = false;
        _showRiderAuth = !_isUserSelected;
      }),
    );
  }
}

class RiderAuthScreen extends StatelessWidget {
  const RiderAuthScreen({
    super.key,
    this.initialIsLogin = true,
    this.showBackButton = false,
    this.onBack,
  });

  final bool initialIsLogin;
  final bool showBackButton;
  final VoidCallback? onBack;

  @override
  Widget build(BuildContext context) {
    return AuthScreen(
      initialIsLogin: initialIsLogin,
      showBackButton: showBackButton,
      onBack: onBack,
      isRiderAuth: true,
    );
  }
}

class AuthScreen extends StatefulWidget {
  const AuthScreen({
    super.key,
    this.initialIsLogin = true,
    this.showBackButton = false,
    this.isRiderAuth = false,
    this.onBack,
  });

  final bool initialIsLogin;
  final bool showBackButton;
  final bool isRiderAuth;
  final VoidCallback? onBack;

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _firstNameController = TextEditingController();
  final _lastNameController = TextEditingController();
  final _phoneNumberController = TextEditingController();
  final _emailController = TextEditingController();
  final _passwordController = TextEditingController();
  final _locationLabelController = TextEditingController();
  final _latitudeController = TextEditingController();
  final _longitudeController = TextEditingController();

  late bool _isLogin;
  bool _obscurePassword = true;
  bool _isBusy = false;
  bool _showRiderApprovalNotice = false;
  String? _accountType;
  String? _selectedStationId;
  String? _selectedStationName;
  String? _selectedStationAddress;

  @override
  void initState() {
    super.initState();
    _isLogin = widget.initialIsLogin;
  }

  bool get _hasLocationSet {
    final lat = double.tryParse(_latitudeController.text.trim());
    final lng = double.tryParse(_longitudeController.text.trim());
    return lat != null && lng != null;
  }

  @override
  void dispose() {
    _firstNameController.dispose();
    _lastNameController.dispose();
    _phoneNumberController.dispose();
    _emailController.dispose();
    _passwordController.dispose();
    _locationLabelController.dispose();
    _latitudeController.dispose();
    _longitudeController.dispose();
    super.dispose();
  }

  Future<void> _pickLocation() async {
    setState(() => _isBusy = true);
    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        throw Exception('Location service is disabled.');
      }

      LocationPermission permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.deniedForever ||
          permission == LocationPermission.denied) {
        throw Exception('Location permission is required for registration.');
      }

      final position = await Geolocator.getCurrentPosition();
      final placemarks = await placemarkFromCoordinates(
        position.latitude,
        position.longitude,
      );

      final place = placemarks.isNotEmpty ? placemarks.first : null;
      final area = [
        if (place?.street?.isNotEmpty == true) place!.street,
        if (place?.subLocality?.isNotEmpty == true) place!.subLocality,
        if (place?.locality?.isNotEmpty == true) place!.locality,
      ].join(', ');

      _locationLabelController.text = area.isEmpty
          ? '${position.latitude.toStringAsFixed(6)}, ${position.longitude.toStringAsFixed(6)}'
          : area;
      _latitudeController.text = position.latitude.toStringAsFixed(6);
      _longitudeController.text = position.longitude.toStringAsFixed(6);
    } catch (e) {
      _showError(e.toString());
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) {
      return;
    }

    setState(() => _isBusy = true);
    try {
      if (_isLogin) {
        final email = _emailController.text.trim();
        final password = _passwordController.text.trim();
        await FirebaseAuth.instance.signInWithEmailAndPassword(
          email: email,
          password: password,
        );
        if (widget.isRiderAuth) {
          final riderQuery = await FirebaseFirestore.instance
              .collection('riders')
              .where('email', isEqualTo: email)
              .limit(1)
              .get();
          if (riderQuery.docs.isEmpty) {
            await FirebaseAuth.instance.signOut();
            throw Exception('Invalid rider credentials.');
          }
          final riderData = riderQuery.docs.first.data();
          final storedPassword = riderData['password']?.toString() ?? '';
          if (storedPassword != password) {
            await FirebaseAuth.instance.signOut();
            throw Exception('Invalid rider credentials.');
          }
        }
      } else {
        if (widget.isRiderAuth) {
          if (_selectedStationId == null || _selectedStationId!.isEmpty) {
            throw Exception('Please select a refilling station.');
          }
          await FirebaseFirestore.instance
              .collection('rider_register_requests')
              .add({
            'fname': _firstNameController.text.trim(),
            'lname': _lastNameController.text.trim(),
            'phone_number': _phoneNumberController.text.trim(),
            'email': _emailController.text.trim(),
            'password': _passwordController.text.trim(),
            'station_id': _selectedStationId,
            'station_name': _selectedStationName,
            'station_address': _selectedStationAddress,
            'status': 'Pending approval',
            'createdAt': FieldValue.serverTimestamp(),
          });
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(
                content: Text(
                  'Rider sign up request submitted. Please wait for approval email.',
                ),
              ),
            );
            setState(() => _showRiderApprovalNotice = true);
          }
          return;
        }
        if (!_hasLocationSet) {
          throw Exception(
            'Tap “Use current location” before registering — location is required.',
          );
        }
        final latitude = double.tryParse(_latitudeController.text.trim());
        final longitude = double.tryParse(_longitudeController.text.trim());
        if (latitude == null || longitude == null) {
          throw Exception(
            'Location could not be read. Tap Use current location again.',
          );
        }
        if (_accountType == null || _accountType!.isEmpty) {
          throw Exception('Please select an account type.');
        }

        final cred = await FirebaseAuth.instance.createUserWithEmailAndPassword(
          email: _emailController.text.trim(),
          password: _passwordController.text.trim(),
        );
        try {
          await cred.user!
              .sendEmailVerification(kEmailVerificationActionSettings());
        } catch (e) {
          try {
            await cred.user!.delete();
          } catch (_) {
            // Ignore rollback failure; surface original error below.
          }
          rethrow;
        }

        final nextUserId = await _getNextUserId();

        await FirebaseFirestore.instance
            .collection('user')
            .doc(cred.user!.uid)
            .set({
          'user_id': nextUserId,
          'fname': _firstNameController.text.trim(),
          'lname': _lastNameController.text.trim(),
          'phone_number': _phoneNumberController.text.trim(),
          'email': _emailController.text.trim(),
          'password': _passwordController.text.trim(),
          'account_type': _accountType,
          'latitude': latitude,
          'longitude': longitude,
          'locationLabel': _locationLabelController.text.trim(),
          'verification_status': 'Pending email verification',
          'email_verified': false,
          'profile': null,
          'firebase_uid': cred.user!.uid,
          'createdAt': FieldValue.serverTimestamp(),
        });
      }
    } on FirebaseAuthException catch (e) {
      _showError(e.message ?? 'Authentication failed.');
    } catch (e) {
      _showError(e.toString());
    } finally {
      if (mounted) {
        setState(() => _isBusy = false);
      }
    }
  }

  void _showError(String message) {
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  Future<int> _getNextUserId() async {
    final counterRef =
        FirebaseFirestore.instance.collection('app_meta').doc('user_counters');

    return FirebaseFirestore.instance.runTransaction((transaction) async {
      final snapshot = await transaction.get(counterRef);
      final lastId = (snapshot.data()?['last_user_id'] as num?)?.toInt() ?? 0;
      final nextId = lastId + 1;

      transaction.set(
          counterRef, {'last_user_id': nextId}, SetOptions(merge: true));
      return nextId;
    });
  }

  InputDecoration _inputDecoration(String label) =>
      dpAuthInputDecoration(label: label);

  /// Slightly smaller fields on the registration form for a tighter layout.
  InputDecoration _compactInputDecoration(String label) =>
      dpAuthInputDecoration(label: label, dense: true);

  Widget _buildAuthCard() {
    return Container(
      constraints: const BoxConstraints(maxWidth: 440),
      padding: const EdgeInsets.all(24),
      decoration: BoxDecoration(
        color: Colors.white.withOpacity(0.10),
        borderRadius: BorderRadius.circular(28),
        border:
            Border.all(color: Colors.white.withOpacity(0.25), width: 1),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.18),
            blurRadius: 30,
            offset: const Offset(0, 12),
          ),
        ],
      ),
      child: Form(
        key: _formKey,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                ClipRRect(
                  borderRadius: BorderRadius.circular(999),
                  child: Image.asset(
                    kAppLogoAsset,
                    width: 36,
                    height: 36,
                    fit: BoxFit.contain,
                  ),
                ),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    'DropPoint',
                    style: DPText.h3(color: Colors.white),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 24),
            Text(
              _isLogin
                  ? (widget.isRiderAuth ? 'Rider Sign In' : 'Sign In')
                  : (widget.isRiderAuth ? 'Rider Sign Up' : 'Create Account'),
              style: DPText.h2(color: Colors.white),
            ),
            const SizedBox(height: 8),
            Text(
              _isLogin
                  ? (widget.isRiderAuth
                      ? 'Time to Deliver.'
                      : 'Pure and near. Water made clear.')
                  : (widget.isRiderAuth
                      ? 'Register your rider account to start delivering.'
                      : 'Register with your location to unlock ordering.'),
              style: DPText.body(color: Colors.white.withOpacity(0.92)),
            ),
            const SizedBox(height: 22),
            if (!_isLogin) ...[
              TextFormField(
                controller: _firstNameController,
                style: const TextStyle(color: Colors.black, fontSize: 14),
                decoration: _compactInputDecoration('First Name'),
                validator: (value) => (value == null || value.isEmpty)
                    ? 'First name is required'
                    : null,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _lastNameController,
                style: const TextStyle(color: Colors.black, fontSize: 14),
                decoration: _compactInputDecoration('Last Name'),
                validator: (value) => (value == null || value.isEmpty)
                    ? 'Last name is required'
                    : null,
              ),
              const SizedBox(height: 8),
              TextFormField(
                controller: _phoneNumberController,
                style: const TextStyle(color: Colors.black, fontSize: 14),
                keyboardType: TextInputType.phone,
                decoration: _compactInputDecoration('Phone Number'),
                validator: (value) =>
                    (value == null || value.trim().length < 10)
                        ? 'Phone number is required'
                        : null,
              ),
              const SizedBox(height: 8),
              if (!widget.isRiderAuth)
                DropdownButtonFormField<String>(
                  value: _accountType,
                  decoration: _compactInputDecoration('Account Type'),
                  dropdownColor: const Color(0xFFE7F3FF),
                  style: const TextStyle(color: Colors.black, fontSize: 14),
                  items: const [
                    DropdownMenuItem(
                      value: 'business',
                      child: Text('Business'),
                    ),
                    DropdownMenuItem(
                      value: 'household',
                      child: Text('Household'),
                    ),
                    DropdownMenuItem(
                      value: 'personal',
                      child: Text('Personal'),
                    ),
                  ],
                  onChanged: (value) {
                    setState(() => _accountType = value);
                  },
                  validator: (value) => (value == null || value.isEmpty)
                      ? 'Account type is required'
                      : null,
                ),
              if (widget.isRiderAuth)
                StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                  stream: FirebaseFirestore.instance
                      .collection('stations')
                      .snapshots(),
                  builder: (context, snapshot) {
                    final docs = snapshot.data?.docs ?? const [];
                    String stationMenuLabel(
                        QueryDocumentSnapshot<Map<String, dynamic>> doc) {
                      final d = doc.data();
                      return '${(d['name'] ?? 'Unnamed Station').toString()} - ${(d['address'] ?? '').toString()}';
                    }

                    const stationMenuStyle = TextStyle(
                      color: Colors.black,
                      fontSize: 14,
                    );
                    return DropdownButtonFormField<String>(
                      isExpanded: true,
                      value: _selectedStationId,
                      decoration: _compactInputDecoration('Refilling Station')
                          .copyWith(hintText: 'Refilling Station'),
                      dropdownColor: const Color(0xFFE7F3FF),
                      style: stationMenuStyle,
                      selectedItemBuilder: (context) {
                        return docs
                            .map(
                              (doc) => Align(
                                alignment:
                                    AlignmentDirectional.centerStart,
                                child: Text(
                                  stationMenuLabel(doc),
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: stationMenuStyle,
                                ),
                              ),
                            )
                            .toList();
                      },
                      items: docs
                          .map(
                            (doc) => DropdownMenuItem<String>(
                              value: doc.id,
                              child: Text(
                                stationMenuLabel(doc),
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                              ),
                            ),
                          )
                          .toList(),
                      onChanged: snapshot.hasData
                          ? (value) {
                              if (value == null) return;
                              final stationDoc =
                                  docs.firstWhere((d) => d.id == value);
                              final stationData = stationDoc.data();
                              setState(() {
                                _selectedStationId = value;
                                _selectedStationName =
                                    stationData['name']?.toString();
                                _selectedStationAddress =
                                    stationData['address']?.toString();
                              });
                            }
                          : null,
                      validator: (value) =>
                          (value == null || value.isEmpty)
                              ? 'Refilling Station is required'
                              : null,
                    );
                  },
                ),
              const SizedBox(height: 12),
            ],
            TextFormField(
              controller: _emailController,
              style: TextStyle(
                color: Colors.black,
                fontSize: _isLogin ? 16 : 14,
              ),
              keyboardType: TextInputType.emailAddress,
              decoration: (_isLogin
                      ? _inputDecoration('Email')
                      : _compactInputDecoration('Email'))
                  .copyWith(
                suffixIcon: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () {},
                    focusColor: Colors.transparent,
                    hoverColor: Colors.transparent,
                    highlightColor: Colors.transparent,
                    splashColor: Colors.transparent,
                    borderRadius: BorderRadius.circular(20),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Image.asset(
                        kEmailInputAsset,
                        width: 22,
                        height: 22,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
              ),
              validator: (value) =>
                  (value == null || !value.contains('@'))
                      ? 'Enter a valid email'
                      : null,
            ),
            const SizedBox(height: 14),
            TextFormField(
              controller: _passwordController,
              style: TextStyle(
                color: Colors.black,
                fontSize: _isLogin ? 16 : 14,
              ),
              obscureText: _obscurePassword,
              decoration: (_isLogin
                      ? _inputDecoration('Password')
                      : _compactInputDecoration('Password'))
                  .copyWith(
                suffixIcon: Material(
                  color: Colors.transparent,
                  child: InkWell(
                    onTap: () => setState(
                        () => _obscurePassword = !_obscurePassword),
                    borderRadius: BorderRadius.circular(20),
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Image.asset(
                        _obscurePassword
                            ? kPasswordVisibilityAsset
                            : kPasswordHiddenAsset,
                        width: 22,
                        height: 22,
                        fit: BoxFit.contain,
                      ),
                    ),
                  ),
                ),
                suffixIconConstraints: const BoxConstraints(
                  minWidth: 48,
                  minHeight: 48,
                ),
              ),
              validator: (value) =>
                  (value == null || value.length < 6)
                      ? 'Password must be at least 6 chars'
                      : null,
            ),
            const SizedBox(height: 14),
            if (!_isLogin && !widget.isRiderAuth) ...[
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(
                    _hasLocationSet
                        ? Icons.check_circle_outline
                        : Icons.location_off_outlined,
                    color: _hasLocationSet
                        ? const Color(0xFF81C784)
                        : Colors.white70,
                    size: 20,
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _hasLocationSet
                          ? 'Location saved — ordering will use this area.'
                          : 'Tap below to capture your location (required to register).',
                      style: TextStyle(
                        color: Colors.white.withOpacity(0.92),
                        fontSize: 12.5,
                        height: 1.35,
                      ),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              SizedBox(
                width: double.infinity,
                child: OutlinedButton.icon(
                  onPressed: _isBusy ? null : _pickLocation,
                  icon: const Icon(Icons.my_location,
                      color: Colors.white, size: 20),
                  label: const Text(
                    'Use current location',
                    style: TextStyle(
                      color: Colors.white,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  style: OutlinedButton.styleFrom(
                    foregroundColor: Colors.white,
                    side: BorderSide(
                        color: Colors.white.withOpacity(0.92),
                        width: 1.75),
                    padding: const EdgeInsets.symmetric(
                        vertical: 12, horizontal: 14),
                    shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14),
                    ),
                  ),
                ),
              ),
              const SizedBox(height: 16),
            ],
            SizedBox(
              width: double.infinity,
              child: FilledButton(
                onPressed: (_isBusy ||
                        (widget.isRiderAuth &&
                            !_isLogin &&
                            _showRiderApprovalNotice))
                    ? null
                    : _submit,
                style: dpPrimaryButtonStyle(
                  background: DPColors.navy,
                  foreground: Colors.white,
                  radius: 14,
                  padding: const EdgeInsets.symmetric(vertical: 15),
                ),
                child: _isBusy
                    ? const SizedBox(
                        width: 18,
                        height: 18,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Colors.white,
                        ),
                      )
                    : Text(_isLogin ? 'Log In' : 'Register'),
              ),
            ),
            if (!_isLogin &&
                widget.isRiderAuth &&
                _showRiderApprovalNotice) ...[
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.symmetric(
                    horizontal: 12, vertical: 10),
                decoration: BoxDecoration(
                  color: Colors.white.withOpacity(0.14),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(color: Colors.white24),
                ),
                child: Text(
                  "Your sign up request is undergoing approval. An email will be sent after successful approval.",
                  style: TextStyle(
                    color: Colors.white.withOpacity(0.95),
                    fontSize: 12.5,
                    height: 1.35,
                  ),
                ),
              ),
            ],
            const SizedBox(height: 12),
            Center(
              child: TextButton(
                onPressed: _isBusy
                    ? null
                    : () {
                        setState(() => _isLogin = !_isLogin);
                        if (_isLogin) {
                          _accountType = null;
                          _selectedStationId = null;
                          _selectedStationName = null;
                          _selectedStationAddress = null;
                          _showRiderApprovalNotice = false;
                        }
                      },
                style:
                    TextButton.styleFrom(foregroundColor: Colors.white),
                child: Text(
                  _isLogin
                      ? 'No account? Register'
                      : 'Already registered? Log in',
                  style:
                      GoogleFonts.poppins(fontWeight: FontWeight.w600),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: widget.showBackButton && widget.onBack != null
          ? AppBar(
              backgroundColor: Colors.transparent,
              elevation: 0,
              leading: IconButton(
                icon: const Icon(Icons.arrow_back_ios_new, color: Colors.white),
                onPressed: widget.onBack,
              ),
            )
          : null,
      extendBodyBehindAppBar: widget.showBackButton,
      body: Container(
        decoration: const BoxDecoration(
          gradient: DPGradients.brandDiagonal,
        ),
        child: SafeArea(
          child: _isLogin
              ? Padding(
                  padding: EdgeInsets.fromLTRB(
                    20,
                    20,
                    20,
                    20 + MediaQuery.of(context).viewInsets.bottom,
                  ),
                  child: Center(
                    child: _buildAuthCard(),
                  ),
                )
              : LayoutBuilder(
                  builder: (context, constraints) {
                    final bottomInset =
                        MediaQuery.of(context).viewInsets.bottom;
                    return SingleChildScrollView(
                      keyboardDismissBehavior:
                          ScrollViewKeyboardDismissBehavior.onDrag,
                      padding: EdgeInsets.fromLTRB(
                        20,
                        20,
                        20,
                        20 + bottomInset,
                      ),
                      child: ConstrainedBox(
                        constraints: BoxConstraints(
                          minHeight: constraints.maxHeight,
                        ),
                        child: Center(
                          child: _buildAuthCard(),
                        ),
                      ),
                    );
                  },
                ),
        ),
      ),
    );
  }
}

class StationMapScreen extends StatefulWidget {
  const StationMapScreen({
    super.key,
    this.riderTodayDeliveries,
    this.onRiderDummyStatusChanged,
    this.riderAssignedStationDocId,
  });

  /// When non-null (rider route tab), customer pins for today's confirmed stops.
  final List<Map<String, dynamic>>? riderTodayDeliveries;

  /// Sync dummy-order status overrides back to [RiderDashboardScreen].
  final void Function(String orderId, String newStatus)?
      onRiderDummyStatusChanged;

  /// Rider map: only this Firestore station document is shown; customers see all stations when null.
  final String? riderAssignedStationDocId;

  @override
  State<StationMapScreen> createState() => _StationMapScreenState();
}

class _StationMapScreenState extends State<StationMapScreen> {
  final MapController _mapController = MapController();
  final LatLng _panaboCenter = const LatLng(7.3096, 125.6846);
  List<LatLng>? _routePoints;
  bool _routeLoading = false;
  List<LatLng>? _riderDispatchRoutePoints;
  bool _riderDispatchRouteLoading = false;

  Future<void> _fetchRoute(
    double userLat,
    double userLng,
    double stationLat,
    double stationLng,
  ) async {
    if (_routeLoading) return;
    setState(() => _routeLoading = true);
    try {
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '${userLng.toStringAsFixed(6)},${userLat.toStringAsFixed(6)};'
        '${stationLng.toStringAsFixed(6)},${stationLat.toStringAsFixed(6)}'
        '?overview=full&geometries=geojson',
      );
      final response = await http.get(url).timeout(
            const Duration(seconds: 10),
            onTimeout: () => http.Response('', 408),
          );
      if (!mounted) return;
      if (response.statusCode == 200) {
        final json = jsonDecode(response.body) as Map<String, dynamic>?;
        final routes = json?['routes'] as List<dynamic>?;
        List<dynamic>? coords;
        if (routes != null && routes.isNotEmpty) {
          final firstRoute = routes.first as Map<String, dynamic>?;
          coords = firstRoute?['geometry']?['coordinates'] as List<dynamic>?;
        }
        if (coords != null && coords.isNotEmpty) {
          final points = coords
              .map((c) => LatLng(
                    (c[1] as num).toDouble(),
                    (c[0] as num).toDouble(),
                  ))
              .toList();
          setState(() {
            _routePoints = points;
            _riderDispatchRoutePoints = null;
            _routeLoading = false;
          });
          _fitCameraToLatLngs(points);
          return;
        }
      }
      setState(() {
        _routePoints = [
          LatLng(userLat, userLng),
          LatLng(stationLat, stationLng)
        ];
        _riderDispatchRoutePoints = null;
        _routeLoading = false;
      });
    } catch (_) {
      if (mounted) {
        setState(() {
          _routePoints = [
            LatLng(userLat, userLng),
            LatLng(stationLat, stationLng)
          ];
          _riderDispatchRoutePoints = null;
          _routeLoading = false;
        });
      }
    }
  }

  void _clearMapRoutes() {
    setState(() {
      _routePoints = null;
      _riderDispatchRoutePoints = null;
    });
  }

  List<LatLng> _dedupeConsecutiveGeo(List<LatLng> pts) {
    if (pts.length < 2) return pts;
    final out = <LatLng>[pts.first];
    for (var i = 1; i < pts.length; i++) {
      final p = pts[i];
      final q = out.last;
      final d = Geolocator.distanceBetween(
        q.latitude,
        q.longitude,
        p.latitude,
        p.longitude,
      );
      if (d > 6) out.add(p);
    }
    return out;
  }

  List<LatLng> _nearestNeighborOrdering(LatLng start, List<LatLng> stops) {
    final pending = List<LatLng>.from(stops);
    final ordered = <LatLng>[];
    var cur = start;
    while (pending.isNotEmpty) {
      var bestI = 0;
      var bestD = double.infinity;
      for (var i = 0; i < pending.length; i++) {
        final d = Geolocator.distanceBetween(
          cur.latitude,
          cur.longitude,
          pending[i].latitude,
          pending[i].longitude,
        );
        if (d < bestD) {
          bestD = d;
          bestI = i;
        }
      }
      final next = pending.removeAt(bestI);
      ordered.add(next);
      cur = next;
    }
    return ordered;
  }

  List<LatLng>? _latLngsFromOsrmBody(String body) {
    try {
      final parsed = jsonDecode(body) as Map<String, dynamic>?;
      final routes = parsed?['routes'] as List<dynamic>?;
      List<dynamic>? coords;
      if (routes != null && routes.isNotEmpty) {
        final firstRoute = routes.first as Map<String, dynamic>?;
        coords = firstRoute?['geometry']?['coordinates'] as List<dynamic>?;
      }
      if (coords == null || coords.isEmpty) return null;
      return coords
          .map((c) => LatLng(
                (c[1] as num).toDouble(),
                (c[0] as num).toDouble(),
              ))
          .toList();
    } catch (_) {
      return null;
    }
  }

  void _fitCameraToLatLngs(List<LatLng> pts) {
    if (pts.isEmpty || !mounted) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      try {
        final bounds = LatLngBounds.fromPoints(pts);
        _mapController.fitCamera(
          CameraFit.bounds(
            bounds: bounds,
            padding: const EdgeInsets.fromLTRB(40, 120, 40, 200),
            maxZoom: 16,
            minZoom: 10,
          ),
        );
      } catch (_) {/* bounds may fail for degenerate geometry */}
    });
  }

  Future<void> _planRiderDrivingRoute({
    required List<Map<String, dynamic>> orders,
    required double? stationLat,
    required double? stationLng,
    required double? riderLat,
    required double? riderLng,
    required String? focusOrderId,
  }) async {
    LatLng? start;
    if (riderLat != null && riderLng != null) {
      start = LatLng(riderLat, riderLng);
    } else if (stationLat != null && stationLng != null) {
      start = LatLng(stationLat, stationLng);
    }

    late List<LatLng> chain;
    if (focusOrderId != null && focusOrderId.isNotEmpty) {
      Map<String, dynamic>? pick;
      for (final o in orders) {
        if ((o['id'] ?? '').toString() == focusOrderId) {
          pick = o;
          break;
        }
      }
      final plat = pick == null ? null : _pinDeliveryLatitude(pick);
      final plng = pick == null ? null : _pinDeliveryLongitude(pick);
      if (start == null || plat == null || plng == null) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Missing rider or station GPS, or this order has no delivery coordinates.',
            ),
          ),
        );
        return;
      }
      chain = [start, LatLng(plat, plng)];
    } else {
      final stops = <LatLng>[];
      for (final o in orders) {
        final la = _pinDeliveryLatitude(o);
        final ln = _pinDeliveryLongitude(o);
        if (la != null && ln != null) stops.add(LatLng(la, ln));
      }
      if (start == null || stops.isEmpty) {
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Need your GPS or station location, plus pins with lat/lng for each stop.',
            ),
          ),
        );
        return;
      }
      final orderedStops = _nearestNeighborOrdering(start, stops);
      chain = [start, ...orderedStops];
    }

    final trimmed = _dedupeConsecutiveGeo(chain);
    if (trimmed.length < 2) return;

    setState(() {
      _riderDispatchRouteLoading = true;
      _riderDispatchRoutePoints = null;
      _routePoints = null;
    });

    try {
      final coordPath = trimmed
          .map((p) =>
              '${p.longitude.toStringAsFixed(6)},${p.latitude.toStringAsFixed(6)}')
          .join(';');
      final url = Uri.parse(
        'https://router.project-osrm.org/route/v1/driving/'
        '$coordPath?overview=full&geometries=geojson',
      );
      final response = await http.get(url).timeout(
            const Duration(seconds: 28),
            onTimeout: () => http.Response('', 408),
          );
      if (!mounted) return;
      if (response.statusCode == 200) {
        final pts = _latLngsFromOsrmBody(response.body);
        if (pts != null && pts.isNotEmpty) {
          setState(() {
            _riderDispatchRoutePoints = pts;
            _riderDispatchRouteLoading = false;
          });
          _fitCameraToLatLngs(pts);
          return;
        }
      }
      setState(() {
        _riderDispatchRoutePoints = trimmed;
        _riderDispatchRouteLoading = false;
      });
      _fitCameraToLatLngs(trimmed);
    } catch (_) {
      if (mounted) {
        setState(() {
          _riderDispatchRoutePoints = trimmed;
          _riderDispatchRouteLoading = false;
        });
        _fitCameraToLatLngs(trimmed);
      }
    }
  }

  double? _pinDeliveryLatitude(Map<String, dynamic> order) {
    const keys = [
      'delivery_latitude',
      'delivery_lat',
      'drop_latitude',
      'customer_latitude',
    ];
    for (final k in keys) {
      final v = order[k];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
    }
    return null;
  }

  double? _pinDeliveryLongitude(Map<String, dynamic> order) {
    const keys = [
      'delivery_longitude',
      'delivery_lng',
      'drop_longitude',
      'customer_longitude',
    ];
    for (final k in keys) {
      final v = order[k];
      if (v is num) return v.toDouble();
      if (v is String) return double.tryParse(v);
    }
    return null;
  }

  void _openRiderDeliveryOrder(Map<String, dynamic> order) {
    final orderId = (order['id'] ?? '').toString();
    final isDummyId = kRiderUseDummyOrders &&
        (orderId.startsWith('DRP-') || orderId.startsWith('rider-dummy'));
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => RiderOrderDetailScreen(
          order: order,
          onStatusUpdated: (newStatus) {
            if (isDummyId) {
              widget.onRiderDummyStatusChanged?.call(orderId, newStatus);
            } else if (orderId.isNotEmpty) {
              final authUser = FirebaseAuth.instance.currentUser;
              final updates = <String, dynamic>{
                'transit_status': _uiStatusToTransitStatus(newStatus),
              };
              if ((order['rider_uid'] ?? '').toString().trim().isEmpty &&
                  authUser != null) {
                updates['rider_uid'] = authUser.uid;
                updates['rider_email'] = authUser.email ?? '';
                updates['claimed_at'] = FieldValue.serverTimestamp();
              }
              FirebaseFirestore.instance
                  .collection('request_orders')
                  .doc(orderId)
                  .update(updates);
            }
          },
        ),
      ),
    );
  }

  List<Marker> _buildRiderDeliveryMarkers() {
    final list = widget.riderTodayDeliveries;
    if (list == null || list.isEmpty) return [];
    return list.map((order) {
      final lat = _pinDeliveryLatitude(order);
      final lng = _pinDeliveryLongitude(order);
      if (lat == null || lng == null) {
        return Marker(
          point: _panaboCenter,
          width: 1,
          height: 1,
          child: const SizedBox.shrink(),
        );
      }
      final profile = (order['recipient_profile'] ??
              order['customer_profile'] ??
              '')
          .toString()
          .trim();
      final due =
          dpOrderIsSchedulePastDue(Map<String, dynamic>.from(order));
      final borderColor = due ? Colors.red.shade700 : Colors.green.shade700;
      return Marker(
        width: 52,
        height: 52,
        point: LatLng(lat, lng),
        alignment: Alignment.center,
        child: GestureDetector(
          onTap: () => _openRiderDeliveryOrder(order),
          child: Container(
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              border: Border.all(color: borderColor, width: 3),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.28),
                  blurRadius: 8,
                  offset: const Offset(0, 2),
                ),
              ],
              color: Colors.white,
            ),
            child: ClipOval(
              child: profile.isNotEmpty && profile.startsWith('http')
                  ? Image.network(
                      profile,
                      fit: BoxFit.cover,
                      width: 52,
                      height: 52,
                      errorBuilder: (_, __, ___) => Icon(
                        Icons.person_rounded,
                        color: borderColor,
                        size: 26,
                      ),
                    )
                  : Icon(
                      Icons.person_rounded,
                      color: borderColor,
                      size: 26,
                    ),
            ),
          ),
        ),
      );
    }).toList();
  }

  @override
  void initState() {
    super.initState();
    _addSeedStationsIfEmpty();
  }

  Future<void> _addSeedStationsIfEmpty() async {
    await seedPanaboStations();
  }

  Future<void> _openChatWithStation(
    DocumentSnapshot<Map<String, dynamic>> stationDoc,
  ) async {
    final user = FirebaseAuth.instance.currentUser;
    if (user == null) return;

    final stationData = stationDoc.data() ?? {};
    final stationName = stationData['name']?.toString() ?? 'Water Station';
    final imageUrls = (stationData['imageUrls'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((u) => u.startsWith('http'))
        .toList();
    final stationImage = imageUrls.isNotEmpty ? imageUrls.first : '';

    final userDoc =
        await FirebaseFirestore.instance.collection('user').doc(user.uid).get();
    final userData = userDoc.data() ?? {};
    final fname = userData['fname']?.toString().trim() ?? '';
    final lname = userData['lname']?.toString().trim() ?? '';
    final userName = ('$fname $lname').trim().isNotEmpty
        ? '$fname $lname'.trim()
        : (user.displayName ?? user.email ?? 'User');
    final userProfile = userData['profile']?.toString() ??
        userData['profile_image_url']?.toString() ??
        '';

    await ChatService.openOrCreateChat(
      userId: user.uid,
      userName: userName,
      userProfile: userProfile,
      stationId: stationDoc.id,
      stationName: stationName,
      stationImage: stationImage,
    );

    if (!mounted) return;
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => ChatScreen(
          chatId: ChatService.chatIdFor(user.uid, stationDoc.id),
          stationName: stationName,
          stationImage: stationImage,
          role: 'user',
        ),
      ),
    );
  }

  void _showStationSheet(
    DocumentSnapshot<Map<String, dynamic>> doc, {
    double? userLat,
    double? userLng,
  }) {
    final station = doc.data() ?? {};
    final stationLat = (station['latitude'] as num?)?.toDouble();
    final stationLng = (station['longitude'] as num?)?.toDouble();
    final verified = station['verified'] == true;
    final rating = (station['rating'] as num?)?.toDouble() ?? 0;
    final quality = station['waterQuality']?.toString() ?? 'No data';
    final price = (station['pricePerGallon'] as num?)?.toDouble() ?? 0;
    final deliveryFee = (station['deliveryFee'] as num?)?.toDouble() ?? 0;
    final address = station['address']?.toString() ?? 'Panabo City';
    final openNow = dpStationIsOpenNow();
    final imageUrls = (station['imageUrls'] as List<dynamic>? ?? [])
        .map((e) => e.toString())
        .where((u) => u.startsWith('http'))
        .toList();
    final phoneRaw = station['phone']?.toString() ??
        station['phone_number']?.toString() ??
        station['contact']?.toString() ??
        '';
    final phoneDisplay =
        _formatStationPhoneDisplay(phoneRaw.isEmpty ? null : phoneRaw);
    final msg = station['contactMessage']?.toString() ?? kStationContactHint;
    final filledStars = rating.floor().clamp(0, 5);

    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (sheetContext) => DraggableScrollableSheet(
        initialChildSize: 0.58,
        minChildSize: 0.36,
        maxChildSize: 0.94,
        expand: false,
        builder: (context, scrollController) {
          return Container(
            decoration: BoxDecoration(
              color: Colors.white,
              borderRadius:
                  const BorderRadius.vertical(top: Radius.circular(22)),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.12),
                  blurRadius: 24,
                  offset: const Offset(0, -4),
                ),
              ],
            ),
            child: Column(
              children: [
                const SizedBox(height: 10),
                Container(
                  width: 40,
                  height: 4,
                  decoration: BoxDecoration(
                    color: Colors.black26,
                    borderRadius: BorderRadius.circular(999),
                  ),
                ),
                Expanded(
                  child: ListView(
                    controller: scrollController,
                    padding: const EdgeInsets.fromLTRB(20, 14, 20, 28),
                    children: [
                      ClipRRect(
                        borderRadius: BorderRadius.circular(16),
                        child: AspectRatio(
                          aspectRatio: 16 / 9,
                          child: imageUrls.isEmpty
                              ? ColoredBox(
                                  color: const Color(0xFFF0F4F8),
                                  child: Icon(
                                    Icons.water_drop_rounded,
                                    size: 56,
                                    color: kBrandBlue.withOpacity(0.45),
                                  ),
                                )
                              : Image.network(
                                  imageUrls.first,
                                  fit: BoxFit.cover,
                                  errorBuilder: (_, __, ___) => ColoredBox(
                                    color: const Color(0xFFF0F4F8),
                                    child: Icon(
                                      Icons.broken_image_outlined,
                                      color: Colors.black.withOpacity(0.35),
                                      size: 40,
                                    ),
                                  ),
                                ),
                        ),
                      ),
                      const SizedBox(height: 16),
                      Row(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Expanded(
                            child: Text(
                              station['name']?.toString() ?? 'Water Station',
                              style: const TextStyle(
                                fontSize: 21,
                                fontWeight: FontWeight.w800,
                                height: 1.2,
                                color: Colors.black87,
                              ),
                            ),
                          ),
                          if (verified)
                            Container(
                              padding: const EdgeInsets.symmetric(
                                  horizontal: 10, vertical: 5),
                              decoration: BoxDecoration(
                                color: const Color(0xFFE8F5E9),
                                borderRadius: BorderRadius.circular(999),
                              ),
                              child: Row(
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Icon(Icons.verified_rounded,
                                      size: 16, color: Colors.green.shade700),
                                  const SizedBox(width: 4),
                                  Text(
                                    'Verified',
                                    style: TextStyle(
                                      fontSize: 12,
                                      fontWeight: FontWeight.w700,
                                      color: Colors.green.shade800,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 6),
                      Text(
                        address,
                        style: TextStyle(
                          fontSize: 14,
                          color: Colors.black87.withOpacity(0.65),
                          height: 1.35,
                        ),
                      ),
                      const SizedBox(height: 10),
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                    horizontal: 10, vertical: 5),
                                decoration: BoxDecoration(
                                  color: openNow
                                      ? const Color(0xFFE8F5E9)
                                      : const Color(0xFFFFEBEE),
                                  borderRadius: BorderRadius.circular(8),
                                ),
                                child: Text(
                                  openNow ? 'Open now' : 'Closed',
                                  style: TextStyle(
                                    fontSize: 12,
                                    fontWeight: FontWeight.w700,
                                    color: openNow
                                        ? Colors.green.shade800
                                        : Colors.red.shade800,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 12),
                              Row(
                                children: [
                                  ...List.generate(
                                    5,
                                    (i) => Icon(
                                      Icons.star_rounded,
                                      size: 18,
                                      color: i < filledStars
                                          ? Colors.amber
                                          : Colors.black12,
                                    ),
                                  ),
                                  const SizedBox(width: 6),
                                  Text(
                                    rating.toStringAsFixed(1),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 14,
                                    ),
                                  ),
                                ],
                              ),
                            ],
                          ),
                          const SizedBox(height: 6),
                          Text(
                            'Hours: $kStationHoursDisplayLabel',
                            style: TextStyle(
                              fontSize: 12,
                              fontWeight: FontWeight.w600,
                              color: Colors.black.withOpacity(0.48),
                              height: 1.3,
                            ),
                          ),
                          if (!openNow)
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                'Schedule your delivery during these hours (at least $kStationScheduleMinLeadMinutes min from now).',
                                style: TextStyle(
                                  fontSize: 12,
                                  height: 1.35,
                                  color: Colors.black.withOpacity(0.62),
                                ),
                              ),
                            ),
                        ],
                      ),
                      const SizedBox(height: 18),
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(14),
                        decoration: BoxDecoration(
                          color: kBrandBlue.withOpacity(0.28),
                          borderRadius: BorderRadius.circular(14),
                          border:
                              Border.all(color: Colors.black.withOpacity(0.06)),
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Icon(Icons.sms_outlined,
                                size: 20,
                                color: Colors.black87.withOpacity(0.75)),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Text(
                                msg,
                                style: const TextStyle(
                                  fontSize: 13,
                                  height: 1.45,
                                  color: Colors.black87,
                                ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      const SizedBox(height: 18),
                      Text(
                        'PRICING',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                          color: Colors.black.withOpacity(0.4),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Row(
                        children: [
                          Expanded(
                            child: _mapSheetStatTile(
                              'Per gallon',
                              'PHP ${price.toStringAsFixed(2)}',
                              Icons.local_drink_outlined,
                            ),
                          ),
                          const SizedBox(width: 10),
                          Expanded(
                            child: _mapSheetStatTile(
                              'Delivery',
                              'PHP ${deliveryFee.toStringAsFixed(2)}',
                              Icons.delivery_dining_outlined,
                            ),
                          ),
                        ],
                      ),
                      const SizedBox(height: 10),
                      _mapSheetStatRow(
                        'Water quality',
                        quality,
                        Icons.science_outlined,
                      ),
                      const SizedBox(height: 22),
                      Text(
                        'CONTACT',
                        style: TextStyle(
                          fontSize: 11,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 0.5,
                          color: Colors.black.withOpacity(0.4),
                        ),
                      ),
                      const SizedBox(height: 10),
                      Material(
                        color: const Color(0xFFF5F7FA),
                        borderRadius: BorderRadius.circular(14),
                        child: InkWell(
                          onTap: phoneRaw.isEmpty
                              ? null
                              : () => _launchDialer(phoneRaw),
                          borderRadius: BorderRadius.circular(14),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 16, vertical: 14),
                            child: Row(
                              children: [
                                const Icon(Icons.phone_in_talk_rounded,
                                    color: Colors.black87),
                                const SizedBox(width: 12),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        phoneRaw.isEmpty
                                            ? 'No number on file'
                                            : phoneDisplay,
                                        style: const TextStyle(
                                          fontSize: 17,
                                          fontWeight: FontWeight.w800,
                                          letterSpacing: 0.2,
                                        ),
                                      ),
                                      if (phoneRaw.isNotEmpty)
                                        Text(
                                          'Tap to call',
                                          style: TextStyle(
                                            fontSize: 12,
                                            color:
                                                Colors.black.withOpacity(0.45),
                                          ),
                                        ),
                                    ],
                                  ),
                                ),
                                Icon(Icons.chevron_right_rounded,
                                    color: Colors.black.withOpacity(0.35)),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 20),
                      if (userLat != null &&
                          userLng != null &&
                          stationLat != null &&
                          stationLng != null)
                        Padding(
                          padding: const EdgeInsets.only(bottom: 12),
                          child: SizedBox(
                            width: double.infinity,
                            child: OutlinedButton.icon(
                              style: OutlinedButton.styleFrom(
                                foregroundColor: kBrandBlue,
                                side: const BorderSide(color: kBrandBlue),
                                padding:
                                    const EdgeInsets.symmetric(vertical: 14),
                                shape: RoundedRectangleBorder(
                                  borderRadius: BorderRadius.circular(14),
                                ),
                              ),
                              onPressed: () {
                                Navigator.of(sheetContext).pop();
                                _fetchRoute(
                                    userLat, userLng, stationLat, stationLng);
                              },
                              icon: const Icon(Icons.directions, size: 20),
                              label: const Text(
                                'Show route',
                                style: TextStyle(fontWeight: FontWeight.w700),
                              ),
                            ),
                          ),
                        ),
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: SizedBox(
                          width: double.infinity,
                          child: OutlinedButton.icon(
                            style: OutlinedButton.styleFrom(
                              foregroundColor: const Color(0xFF0C2F56),
                              side: const BorderSide(color: Color(0xFF0C2F56)),
                              padding: const EdgeInsets.symmetric(vertical: 14),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ),
                            onPressed: () async {
                              Navigator.of(sheetContext).pop();
                              await _openChatWithStation(doc);
                            },
                            icon: const Icon(Icons.chat_bubble_outline_rounded,
                                size: 20),
                            label: const Text(
                              'Message station',
                              style: TextStyle(fontWeight: FontWeight.w700),
                            ),
                          ),
                        ),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          style: FilledButton.styleFrom(
                            backgroundColor: openNow
                                ? kBrandBlue
                                : kDpPreOrderAccentColor,
                            foregroundColor:
                                openNow ? Colors.black87 : Colors.white,
                            padding: const EdgeInsets.symmetric(vertical: 16),
                            shape: RoundedRectangleBorder(
                              borderRadius: BorderRadius.circular(14),
                            ),
                          ),
                          onPressed: () {
                            final stationForShop =
                                Map<String, dynamic>.from(station);
                            stationForShop['id'] = doc.id;
                            Navigator.of(sheetContext).pop();
                            Future.microtask(() {
                              if (!mounted) return;
                              Navigator.of(context).push<void>(
                                MaterialPageRoute<void>(
                                  builder: (_) => StationShopScreen(
                                    station: stationForShop,
                                    stationDocId: doc.id,
                                  ),
                                ),
                              );
                            });
                          },
                          icon: const Icon(Icons.shopping_bag_rounded),
                          label: Text(
                            openNow
                                ? 'Order from this station'
                                : 'Pre-order for later',
                            style: const TextStyle(fontWeight: FontWeight.w800),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  Widget _mapSheetStatTile(String label, String value, IconData icon) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F7FA),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Colors.black54),
          const SizedBox(height: 8),
          Text(
            label,
            style:
                TextStyle(fontSize: 11, color: Colors.black.withOpacity(0.45)),
          ),
          const SizedBox(height: 4),
          Text(
            value,
            style: const TextStyle(
              fontSize: 15,
              fontWeight: FontWeight.w800,
              color: Colors.black87,
            ),
          ),
        ],
      ),
    );
  }

  Widget _mapSheetStatRow(String label, String value, IconData icon) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFFF5F7FA),
        borderRadius: BorderRadius.circular(14),
      ),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 20, color: Colors.black54),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  label,
                  style: TextStyle(
                      fontSize: 11, color: Colors.black.withOpacity(0.45)),
                ),
                const SizedBox(height: 2),
                Text(
                  value,
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w700,
                    color: Colors.black87,
                    height: 1.25,
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final topInset = MediaQuery.paddingOf(context).top;
    final currentUser = FirebaseAuth.instance.currentUser;
    return Scaffold(
      body: Stack(
        children: [
          StreamBuilder<DocumentSnapshot<Map<String, dynamic>>?>(
            stream: currentUser != null
                ? FirebaseFirestore.instance
                    .collection('user')
                    .doc(currentUser.uid)
                    .snapshots()
                : Stream<DocumentSnapshot<Map<String, dynamic>>?>.value(null),
            builder: (context, userSnapshot) {
              final userData = userSnapshot.data?.data() ?? {};
              final userLat = (userData['latitude'] as num?)?.toDouble();
              final userLng = (userData['longitude'] as num?)?.toDouble();
              final profileUrl =
                  (userData['profile']?.toString().trim().isNotEmpty ?? false)
                      ? userData['profile'].toString().trim()
                      : (userData['profile_image_url']
                                  ?.toString()
                                  .trim()
                                  .isNotEmpty ??
                              false)
                          ? userData['profile_image_url'].toString().trim()
                          : null;

              return StreamBuilder<QuerySnapshot<Map<String, dynamic>>>(
                stream: FirebaseFirestore.instance
                    .collection('stations')
                    .snapshots(),
                builder: (context, snapshot) {
                  final allDocs = snapshot.data?.docs ?? [];
                  final assignedId =
                      widget.riderAssignedStationDocId?.trim() ?? '';
                  final docs = assignedId.isNotEmpty
                      ? allDocs
                          .where((d) => d.id == assignedId)
                          .toList()
                      : allDocs;

                  final isRiderRouteMap =
                      widget.riderTodayDeliveries != null;
                  double? hubStationLat;
                  double? hubStationLng;
                  if (docs.isNotEmpty) {
                    final hub = docs.first.data();
                    hubStationLat =
                        (hub['latitude'] as num?)?.toDouble();
                    hubStationLng =
                        (hub['longitude'] as num?)?.toDouble();
                  }

                  final stationMarkers = docs.map((doc) {
                    final data = doc.data();
                    final lat = (data['latitude'] as num?)?.toDouble();
                    final lng = (data['longitude'] as num?)?.toDouble();

                    if (lat == null || lng == null) {
                      return Marker(
                        point: _panaboCenter,
                        width: 1,
                        height: 1,
                        child: const SizedBox.shrink(),
                      );
                    }

                    final verified = data['verified'] == true;
                    final imageRef =
                        ((data['imageUrls'] as List<dynamic>?)?.isNotEmpty ??
                                false)
                            ? data['imageUrls'][0].toString()
                            : null;

                    return Marker(
                      width: 60,
                      height: 76,
                      point: LatLng(lat, lng),
                      alignment: Alignment.bottomCenter,
                      child: GestureDetector(
                        onTap: () {
                          _showStationSheet(
                            doc,
                            userLat: userLat,
                            userLng: userLng,
                          );
                          if (!isRiderRouteMap &&
                              userLat != null &&
                              userLng != null) {
                            _fetchRoute(userLat, userLng, lat, lng);
                          }
                        },
                        child: _buildStationLocationPin(
                          imageRef: imageRef,
                          verified: verified,
                        ),
                      ),
                    );
                  }).toList();

                  final userMarkers = <Marker>[];
                  if (userLat != null && userLng != null) {
                    userMarkers.add(
                      Marker(
                        width: 52,
                        height: 52,
                        point: LatLng(userLat, userLng),
                        child: Container(
                          decoration: BoxDecoration(
                            shape: BoxShape.circle,
                            border: Border.all(
                              color: kBrandBlue,
                              width: 3,
                            ),
                            boxShadow: [
                              BoxShadow(
                                color: Colors.black.withOpacity(0.25),
                                blurRadius: 8,
                                offset: const Offset(0, 2),
                              ),
                            ],
                            color: Colors.white,
                          ),
                          child: ClipOval(
                            child: profileUrl != null &&
                                    profileUrl.startsWith('http')
                                ? Image.network(
                                    profileUrl,
                                    fit: BoxFit.cover,
                                    errorBuilder: (_, __, ___) => const Icon(
                                        Icons.person,
                                        color: kBrandBlue,
                                        size: 28),
                                  )
                                : const Icon(
                                    Icons.person,
                                    color: kBrandBlue,
                                    size: 28,
                                  ),
                          ),
                        ),
                      ),
                    );
                  }

                  final riderDeliveryMarkers = _buildRiderDeliveryMarkers();
                  final riderStopCount =
                      widget.riderTodayDeliveries?.length ?? 0;

                  return Stack(
                    children: [
                      Positioned.fill(
                        child: FlutterMap(
                          mapController: _mapController,
                          options: const MapOptions(
                            initialCenter: LatLng(7.3096, 125.6846),
                            initialZoom: 14,
                          ),
                          children: [
                            TileLayer(
                              urlTemplate:
                                  'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                              userAgentPackageName: 'com.example.droppoint',
                            ),
                            MarkerLayer(markers: stationMarkers),
                            if (riderDeliveryMarkers.isNotEmpty)
                              MarkerLayer(markers: riderDeliveryMarkers),
                            if (userMarkers.isNotEmpty)
                              MarkerLayer(markers: userMarkers),
                            if ((_riderDispatchRoutePoints != null &&
                                    _riderDispatchRoutePoints!.isNotEmpty) ||
                                (_routePoints != null &&
                                    _routePoints!.isNotEmpty)) ...[
                              PolylineLayer(
                                polylines: [
                                  if (_riderDispatchRoutePoints != null &&
                                      _riderDispatchRoutePoints!.isNotEmpty)
                                    Polyline(
                                      points: _riderDispatchRoutePoints!,
                                      strokeWidth: 5.5,
                                      color: const Color(0xFFE65100),
                                    ),
                                  if (_routePoints != null &&
                                      _routePoints!.isNotEmpty)
                                    Polyline(
                                      points: _routePoints!,
                                      strokeWidth: 5,
                                      color: kBrandBlue,
                                    ),
                                ],
                              ),
                              MarkerLayer(
                                markers: [
                                  if (_routePoints != null &&
                                      _routePoints!.length >= 2) ...[
                                    Marker(
                                      width: 36,
                                      height: 48,
                                      point: _routePoints!.first,
                                      child: const Icon(Icons.location_on,
                                          color: kBrandBlue, size: 48),
                                    ),
                                    Marker(
                                      width: 36,
                                      height: 48,
                                      point: _routePoints!.last,
                                      child: const Icon(Icons.location_on,
                                          color: Color(0xFF0D2F52), size: 48),
                                    ),
                                  ] else if (_riderDispatchRoutePoints !=
                                          null &&
                                      _riderDispatchRoutePoints!.length >=
                                          2) ...[
                                    Marker(
                                      width: 36,
                                      height: 48,
                                      point:
                                          _riderDispatchRoutePoints!.first,
                                      child: const Icon(Icons.my_location,
                                          color: Color(0xFFE65100),
                                          size: 44),
                                    ),
                                    Marker(
                                      width: 36,
                                      height: 48,
                                      point: _riderDispatchRoutePoints!.last,
                                      child: const Icon(Icons.flag_rounded,
                                          color: Color(0xFF2E7D32),
                                          size: 44),
                                    ),
                                  ],
                                ],
                              ),
                            ],
                          ],
                        ),
                      ),
                      Positioned(
                        top: topInset + 8,
                        left: 12,
                        right: 12,
                        child: Material(
                          elevation: 4,
                          shadowColor: Colors.black26,
                          borderRadius: BorderRadius.circular(14),
                          color: Colors.white,
                          child: Padding(
                            padding: const EdgeInsets.symmetric(
                                horizontal: 14, vertical: 12),
                            child: Row(
                              children: [
                                ClipRRect(
                                  borderRadius: BorderRadius.circular(999),
                                  child: Image.asset(
                                    kAppLogoAsset,
                                    width: 26,
                                    height: 26,
                                    fit: BoxFit.contain,
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Column(
                                    crossAxisAlignment:
                                        CrossAxisAlignment.start,
                                    children: [
                                      Text(
                                        isRiderRouteMap
                                            ? 'Today\'s delivery map'
                                            : 'Panabo Water Refilling Stations',
                                        style: GoogleFonts.poppins(
                                          fontWeight: FontWeight.w800,
                                          fontSize: 15,
                                          color: Colors.black87,
                                          height: 1.2,
                                        ),
                                      ),
                                      const SizedBox(height: 2),
                                      Text(
                                        isRiderRouteMap
                                            ? (riderStopCount > 0
                                                ? '$riderStopCount stop${riderStopCount == 1 ? '' : 's'} today — pins show schedule status · use route buttons below'
                                                : 'No pins: need customer lat/lng on profile or delivery fields on order')
                                            : 'Tap a marker for details, call, or order',
                                        style: GoogleFonts.poppins(
                                          fontSize: 11,
                                          fontWeight: FontWeight.w500,
                                          color: Colors.black54,
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                                if (_routePoints != null ||
                                    _riderDispatchRoutePoints != null)
                                  IconButton(
                                    onPressed: (_routeLoading ||
                                            _riderDispatchRouteLoading)
                                        ? null
                                        : _clearMapRoutes,
                                    icon: const Icon(Icons.close,
                                        color: Colors.black87),
                                    tooltip: 'Clear route',
                                  )
                                else if (!isRiderRouteMap &&
                                    userLat != null &&
                                    userLng != null &&
                                    docs.isNotEmpty &&
                                    !_routeLoading)
                                  IconButton(
                                    onPressed: () {
                                      final withDistance = docs.map((d) {
                                        final data = d.data();
                                        final slat = (data['latitude'] as num?)
                                            ?.toDouble();
                                        final slng = (data['longitude'] as num?)
                                            ?.toDouble();
                                        final dist =
                                            (slat != null && slng != null)
                                                ? Geolocator.distanceBetween(
                                                        userLat,
                                                        userLng,
                                                        slat,
                                                        slng) /
                                                    1000
                                                : double.infinity;
                                        return <String, dynamic>{
                                          'doc': d,
                                          'distKm': dist
                                        };
                                      }).toList();
                                      withDistance.sort((a, b) => (a['distKm']
                                              as double)
                                          .compareTo(b['distKm'] as double));
                                      final nearest = withDistance.first;
                                      final nearestDoc = nearest['doc']
                                          as DocumentSnapshot<
                                              Map<String, dynamic>>?;
                                      final data = nearestDoc?.data();
                                      final slat = (data?['latitude'] as num?)
                                          ?.toDouble();
                                      final slng = (data?['longitude'] as num?)
                                          ?.toDouble();
                                      if (slat != null && slng != null) {
                                        _fetchRoute(
                                            userLat, userLng, slat, slng);
                                      }
                                    },
                                    icon: const Icon(Icons.near_me,
                                        color: Colors.black87),
                                    tooltip: 'Route to nearest station',
                                  ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      if (isRiderRouteMap &&
                          widget.riderTodayDeliveries != null &&
                          widget.riderTodayDeliveries!.isNotEmpty)
                        Positioned(
                          left: 12,
                          right: 12,
                          bottom: MediaQuery.paddingOf(context).bottom + 14,
                          child: Material(
                            elevation: 6,
                            shadowColor: Colors.black26,
                            borderRadius: BorderRadius.circular(16),
                            color: Colors.white,
                            child: Padding(
                              padding:
                                  const EdgeInsets.fromLTRB(14, 12, 14, 12),
                              child: Column(
                                mainAxisSize: MainAxisSize.min,
                                crossAxisAlignment:
                                    CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    'Driving routes (shortest road path)',
                                    style: GoogleFonts.poppins(
                                      fontWeight: FontWeight.w700,
                                      fontSize: 13,
                                      color: Colors.black87,
                                    ),
                                  ),
                                  const SizedBox(height: 6),
                                  Text(
                                    'OSRM roads from your GPS or hub station. '
                                    '"All stops" visits every pin using a greedy shortest segment order.',
                                    style: GoogleFonts.poppins(
                                      fontSize: 11,
                                      color: Colors.black54,
                                      height: 1.25,
                                    ),
                                  ),
                                  const SizedBox(height: 10),
                                  Row(
                                    children: [
                                      Expanded(
                                        child: FilledButton.tonal(
                                          onPressed:
                                              _riderDispatchRouteLoading
                                                  ? null
                                                  : () =>
                                                      _planRiderDrivingRoute(
                                                        orders: widget
                                                            .riderTodayDeliveries!,
                                                        stationLat:
                                                            hubStationLat,
                                                        stationLng:
                                                            hubStationLng,
                                                        riderLat: userLat,
                                                        riderLng: userLng,
                                                        focusOrderId: null,
                                                      ),
                                          style: FilledButton.styleFrom(
                                            padding:
                                                const EdgeInsets.symmetric(
                                                    vertical: 12),
                                          ),
                                          child: Text(
                                            'All stops',
                                            style: GoogleFonts.poppins(
                                              fontWeight: FontWeight.w700,
                                              fontSize: 13,
                                            ),
                                          ),
                                        ),
                                      ),
                                      const SizedBox(width: 8),
                                      Expanded(
                                        child: PopupMenuButton<String>(
                                          enabled:
                                              !_riderDispatchRouteLoading,
                                          onSelected: (id) {
                                            if (_riderDispatchRouteLoading) {
                                              return;
                                            }
                                            _planRiderDrivingRoute(
                                              orders: widget
                                                  .riderTodayDeliveries!,
                                              stationLat: hubStationLat,
                                              stationLng: hubStationLng,
                                              riderLat: userLat,
                                              riderLng: userLng,
                                              focusOrderId: id,
                                            );
                                          },
                                          itemBuilder: (ctx) => widget
                                              .riderTodayDeliveries!
                                              .map((o) {
                                            final id =
                                                (o['id'] ?? '').toString();
                                            final label = (o[
                                                            'customer_name'] ??
                                                        o['recipient_name'] ??
                                                        'Delivery stop')
                                                    .toString();
                                            return PopupMenuItem<String>(
                                              value: id,
                                              enabled: id.isNotEmpty,
                                              child: Text(
                                                label,
                                                overflow:
                                                    TextOverflow.ellipsis,
                                              ),
                                            );
                                          }).toList(),
                                          child: Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      vertical: 12),
                                              decoration: BoxDecoration(
                                                borderRadius:
                                                    BorderRadius.circular(
                                                        12),
                                                border: Border.all(
                                                  color:
                                                      const Color(0xFF1565C0),
                                                  width: 1.5,
                                                ),
                                              ),
                                              child: Row(
                                                mainAxisAlignment:
                                                    MainAxisAlignment.center,
                                                children: [
                                                  const Icon(
                                                    Icons
                                                        .person_pin_circle_rounded,
                                                    size: 18,
                                                    color: Color(0xFF1565C0),
                                                  ),
                                                  const SizedBox(width: 6),
                                                  Text(
                                                    'One stop',
                                                    style:
                                                        GoogleFonts.poppins(
                                                      fontWeight:
                                                          FontWeight.w700,
                                                      fontSize: 13,
                                                      color: const Color(
                                                          0xFF1565C0),
                                                    ),
                                                  ),
                                                  const Icon(
                                                    Icons.arrow_drop_down,
                                                    color: Color(0xFF1565C0),
                                                  ),
                                                ],
                                              ),
                                            ),
                                        ),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                    ],
                  );
                },
              );
            },
          ),
          if (_routeLoading || _riderDispatchRouteLoading)
            Positioned.fill(
              child: Container(
                color: Colors.black26,
                alignment: Alignment.center,
                child: const Card(
                  child: Padding(
                    padding: EdgeInsets.all(20),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        CircularProgressIndicator(),
                        SizedBox(height: 12),
                        Text('Getting route...'),
                      ],
                    ),
                  ),
                ),
              ),
            ),
        ],
      ),
    );
  }

  Widget _buildStationLocationPin({
    required String? imageRef,
    required bool verified,
  }) {
    final borderColor = verified ? Colors.lightGreenAccent : Colors.white;
    const Color fallbackFill = Color(0xFF0D2F52);
    const double headSize = 48.0;

    Widget headContent = imageRef != null && imageRef.startsWith('http')
        ? Image.network(
            imageRef,
            fit: BoxFit.cover,
            width: headSize,
            height: headSize,
            errorBuilder: (_, __, ___) => const Icon(
              Icons.water_drop,
              color: Colors.white,
              size: 26,
            ),
          )
        : const Icon(
            Icons.water_drop,
            color: Colors.white,
            size: 26,
          );

    return SizedBox(
      width: 60,
      height: 76,
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          Container(
            width: headSize + 6,
            height: headSize + 6,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: fallbackFill,
              border: Border.all(color: borderColor, width: 3),
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withOpacity(0.32),
                  blurRadius: 10,
                  offset: const Offset(0, 3),
                ),
              ],
            ),
            child: ClipOval(child: headContent),
          ),
          Transform.translate(
            offset: const Offset(0, -5),
            child: CustomPaint(
              size: const Size(28, 18),
              painter: _StationPinTailPainter(
                fillColor: fallbackFill,
                borderColor: borderColor,
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// Teardrop tail under the circular station head (map-pin silhouette).
class _StationPinTailPainter extends CustomPainter {
  _StationPinTailPainter({
    required this.fillColor,
    required this.borderColor,
  });

  final Color fillColor;
  final Color borderColor;

  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width;
    final h = size.height;
    final stemW = w * 0.38;
    final stemLeft = (w - stemW) / 2;

    final stem = RRect.fromRectAndRadius(
      Rect.fromLTWH(stemLeft, 0, stemW, h * 0.42),
      const Radius.circular(3),
    );
    final stemPaint = Paint()
      ..color = fillColor
      ..style = PaintingStyle.fill;
    final borderPaint = Paint()
      ..color = borderColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2.5;

    canvas.drawRRect(stem, stemPaint);
    canvas.drawRRect(stem, borderPaint);

    final tipPath = ui.Path()
      ..moveTo(w / 2, h)
      ..lineTo(stemLeft + 1.5, h * 0.38)
      ..lineTo(stemLeft + stemW - 1.5, h * 0.38)
      ..close();

    canvas.drawPath(tipPath, stemPaint);
    canvas.drawPath(tipPath, borderPaint);
  }

  @override
  bool shouldRepaint(covariant _StationPinTailPainter oldDelegate) {
    return oldDelegate.fillColor != fillColor ||
        oldDelegate.borderColor != borderColor;
  }
}

// ─────────────────────────────────────────────────────────────
// RIDER ORDER DETAIL SCREEN
// ─────────────────────────────────────────────────────────────

class RiderOrderDetailScreen extends StatefulWidget {
  const RiderOrderDetailScreen({
    super.key,
    required this.order,
    required this.onStatusUpdated,
  });

  final Map<String, dynamic> order;
  final void Function(String newStatus) onStatusUpdated;

  @override
  State<RiderOrderDetailScreen> createState() => _RiderOrderDetailScreenState();
}

class _RiderOrderDetailScreenState extends State<RiderOrderDetailScreen> {
  late Map<String, dynamic> _order;
  bool _updatingStatus = false;

  /// Gallons the customer keeps (not returned at this drop-off), 0…[_gallons]. Required before marking delivered when [_gallons] > 0.
  int? _unreturnedGallonsEntry;

  final TextEditingController _unreturnedGallonsController =
      TextEditingController();

  /// Snapshot from `user.unreturned_gallons_balance` before completing delivery (informational).
  int _priorCustomerUnreturned = 0;

  @override
  void initState() {
    super.initState();
    _order = Map<String, dynamic>.from(widget.order);
    _hydrateCustomerInfoIfMissing();
  }

  @override
  void dispose() {
    _unreturnedGallonsController.dispose();
    super.dispose();
  }

  /// If the order doesn't already have customer name/contact/profile baked
  /// in (e.g. arrived directly from a notification or the dashboard hadn't
  /// finished its lookup yet), fetch it from the `user` collection and
  /// merge the values into `_order`.
  Future<void> _hydrateCustomerInfoIfMissing() async {
    final uid = (_order['customer_uid'] ??
            _order['userId'] ??
            _order['firebase_uid'] ??
            '')
        .toString()
        .trim();
    if (uid.isEmpty) return;

    final hasName = (_order['customer_name'] ?? _order['recipient_name'] ?? '')
        .toString()
        .trim()
        .isNotEmpty;
    final hasPhone = (_order['customer_phone'] ??
            _order['customer_contact'] ??
            _order['phone'] ??
            '')
        .toString()
        .trim()
        .isNotEmpty;
    final hasProfile =
        (_order['customer_profile'] ?? _order['recipient_profile'] ?? '')
            .toString()
            .trim()
            .isNotEmpty;

    try {
      final snap =
          await FirebaseFirestore.instance.collection('user').doc(uid).get();
      if (!snap.exists || !mounted) return;
      final d = snap.data() ?? const <String, dynamic>{};
      final fn = (d['fname'] ?? '').toString().trim();
      final ln = (d['lname'] ?? '').toString().trim();
      final fullName = (ln.isEmpty ? fn : '$fn $ln').trim();
      final profile = (d['profile'] ??
              d['profile_image_url'] ??
              d['profile_picture'] ??
              d['photoUrl'] ??
              '')
          .toString()
          .trim();
      final phone = (d['phone_number'] ??
              d['phoneNumber'] ??
              d['contact_number'] ??
              d['phone'] ??
              '')
          .toString()
          .trim();
      final email = (d['email'] ?? '').toString().trim();

      final priorUr =
          (d['unreturned_gallons_balance'] as num?)?.toInt() ?? 0;

      setState(() {
        _priorCustomerUnreturned = priorUr;
        if (!hasName && fullName.isNotEmpty) {
          _order['customer_name'] = fullName;
          _order['recipient_name'] = fullName;
        }
        if (!hasProfile && profile.isNotEmpty) {
          _order['customer_profile'] = profile;
          _order['recipient_profile'] = profile;
        }
        if (!hasPhone && phone.isNotEmpty) {
          _order['customer_phone'] = phone;
          _order['customer_contact'] = phone;
          _order['phone'] = phone;
        }
        if (email.isNotEmpty) _order['customer_email'] = email;
      });
    } catch (_) {/* best effort */}
  }

  bool get _needsGallonDepositCapture =>
      _currentStatus == 'on_the_way' && _gallons > 0;

  /// Mark-as-delivered stays disabled until the rider records returns when this order includes refill gallons.
  bool get _canMarkDeliveredPrimary =>
      !_needsGallonDepositCapture || _unreturnedGallonsEntry != null;

  int get _returnedForThisDelivery {
    if (_gallons <= 0 || _unreturnedGallonsEntry == null) return 0;
    return (_gallons - _unreturnedGallonsEntry!)
        .clamp(0, _gallons);
  }

  int get _unreturnedFromThisDelivery {
    if (_gallons <= 0 || _unreturnedGallonsEntry == null) return 0;
    return _unreturnedGallonsEntry!;
  }

  String? get _unreturnedInputError {
    final t = _unreturnedGallonsController.text.trim();
    if (t.isEmpty) return null;
    final v = int.tryParse(t);
    if (v == null || v < 0 || v > _gallons) {
      return 'Enter a number from 0 to $_gallons';
    }
    return null;
  }

  void _onUnreturnedGallonsChanged(String raw) {
    final t = raw.trim();
    if (t.isEmpty) {
      setState(() => _unreturnedGallonsEntry = null);
      return;
    }
    final v = int.tryParse(t);
    if (v == null || v < 0 || v > _gallons) {
      setState(() => _unreturnedGallonsEntry = null);
      return;
    }
    setState(() => _unreturnedGallonsEntry = v);
  }

  String get _currentStatus =>
      (_order['status'] ?? 'assigned').toString().trim().toLowerCase();

  // ── Status helpers ─────────────────────────────────────────

  String? get _nextStatus {
    switch (_currentStatus) {
      case 'assigned':
        return 'active';
      case 'active':
        return 'picked_up';
      case 'picked_up':
        return 'on_the_way';
      case 'on_the_way':
        return 'delivered';
      default:
        return null;
    }
  }

  String get _nextActionLabel {
    switch (_currentStatus) {
      case 'assigned':
        return 'Accept Order';
      case 'active':
        return 'Mark as Picked Up';
      case 'picked_up':
        return 'On the Way';
      case 'on_the_way':
        return 'Mark as Delivered';
      case 'returned':
        return 'Order Returned';
      case 'failed':
        return 'Delivery Failed';
      default:
        return 'Order Delivered';
    }
  }

  IconData get _nextActionIcon {
    switch (_currentStatus) {
      case 'assigned':
        return Icons.check_circle_outline_rounded;
      case 'active':
        return Icons.inventory_2_rounded;
      case 'picked_up':
        return Icons.local_shipping_rounded;
      case 'on_the_way':
        return Icons.home_rounded;
      case 'returned':
        return Icons.assignment_return_rounded;
      case 'failed':
        return Icons.cancel_rounded;
      default:
        return Icons.verified_rounded;
    }
  }

  int get _statusStep {
    switch (_currentStatus) {
      case 'active':
        return 1;
      case 'picked_up':
        return 2;
      case 'on_the_way':
        return 3;
      case 'delivered':
      case 'completed':
        return 4;
      default:
        return 0;
    }
  }

  Future<void> _advanceStatus() async {
    final next = _nextStatus;
    if (next == null) return;

    if (next == 'delivered') {
      await _confirmDeliveryWithProof();
      return;
    }

    setState(() => _updatingStatus = true);
    await Future.delayed(const Duration(milliseconds: 350));
    widget.onStatusUpdated(next);
    setState(() {
      _order = {..._order, 'status': next};
      _updatingStatus = false;
    });
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF1565C0),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text(
          'Status updated to ${_statusDisplayLabel(next)}',
          style:
              const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  /// Asks the rider to capture a photo (camera) or pick from gallery as proof
  /// of delivery, uploads it to Cloudinary, stores the secure URL on the order
  /// document under `delivery_proof_url`, and then advances to 'delivered'.
  Future<void> _confirmDeliveryWithProof() async {
    final source = await showModalBottomSheet<ImageSource>(
      context: context,
      backgroundColor: Colors.white,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(22)),
      ),
      builder: (sheetCtx) {
        return SafeArea(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(20, 12, 20, 24),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Center(
                  child: Container(
                    width: 40,
                    height: 4,
                    decoration: BoxDecoration(
                      color: Colors.black26,
                      borderRadius: BorderRadius.circular(999),
                    ),
                  ),
                ),
                const SizedBox(height: 18),
                const Text(
                  'Proof of Delivery',
                  style: TextStyle(
                    fontSize: 18,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0C2F56),
                  ),
                ),
                const SizedBox(height: 6),
                Text(
                  'Take a photo or upload one from your gallery to confirm the delivery was completed properly.',
                  style: TextStyle(
                    fontSize: 13,
                    color: Colors.black.withOpacity(0.6),
                    height: 1.4,
                  ),
                ),
                const SizedBox(height: 18),
                _proofOption(
                  icon: Icons.photo_camera_rounded,
                  label: 'Take a photo',
                  subtitle: 'Use your phone\'s camera',
                  onTap: () => Navigator.pop(sheetCtx, ImageSource.camera),
                ),
                const SizedBox(height: 10),
                _proofOption(
                  icon: Icons.photo_library_rounded,
                  label: 'Upload from gallery',
                  subtitle: 'Pick an existing photo',
                  onTap: () => Navigator.pop(sheetCtx, ImageSource.gallery),
                ),
                const SizedBox(height: 6),
                SizedBox(
                  width: double.infinity,
                  child: TextButton(
                    onPressed: () => Navigator.pop(sheetCtx),
                    child: Text(
                      'Cancel',
                      style: TextStyle(
                        color: Colors.black.withOpacity(0.55),
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );

    if (source == null || !mounted) return;

    final picker = ImagePicker();
    final picked = await picker.pickImage(
      source: source,
      maxWidth: 1600,
      maxHeight: 1600,
      imageQuality: 85,
    );
    if (picked == null || !mounted) return;

    setState(() => _updatingStatus = true);

    String? proofUrl;
    try {
      proofUrl = await _uploadDeliveryProof(picked.path);
    } catch (e) {
      if (!mounted) return;
      setState(() => _updatingStatus = false);
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          backgroundColor: const Color(0xFFD32F2F),
          behavior: SnackBarBehavior.floating,
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
          content: Text(
            'Failed to upload proof: $e',
            style: const TextStyle(
                color: Colors.white, fontWeight: FontWeight.w600),
          ),
        ),
      );
      return;
    }

    final orderId = (_order['id'] ?? '').toString();
    final userUid = (_order['userId'] ??
            _order['user_uid'] ??
            _order['firebase_uid'] ??
            _order['customer_uid'] ??
            '')
        .toString()
        .trim();

    final isRealOrder = orderId.isNotEmpty &&
        !orderId.startsWith('DRP-') &&
        !orderId.startsWith('rider-dummy');
    double? recordedDeliveryMeters;
    if (isRealOrder) {
      final authUser = FirebaseAuth.instance.currentUser;
      try {
        recordedDeliveryMeters =
            await _measureStationToRiderDeliveryMeters(_order);
        await FirebaseFirestore.instance
            .collection('request_orders')
            .doc(orderId)
            .update({
          'status': 'delivered',
          'transit_status': 'delivered',
          'delivery_proof_url': proofUrl,
          'delivered_at': FieldValue.serverTimestamp(),
          if ((_order['rider_uid'] ?? '').toString().trim().isEmpty &&
              authUser != null)
            'rider_uid': authUser.uid,
          if (recordedDeliveryMeters != null)
            'delivery_route_meters': recordedDeliveryMeters.round(),
          if (_gallons > 0) ...{
            'delivery_gallons_returned': _returnedForThisDelivery,
            'delivery_gallons_unreturned': _unreturnedFromThisDelivery,
            'customer_prior_unreturned_snapshot':
                _priorCustomerUnreturned,
          },
        });
        if (userUid.isNotEmpty && _gallons > 0) {
          final ret = _returnedForThisDelivery;
          final unret = _unreturnedFromThisDelivery;
          await FirebaseFirestore.instance
              .collection('user')
              .doc(userUid)
              .update({
            'unreturned_gallons_balance':
                FieldValue.increment(unret - ret),
          });
        }
      } catch (e) {
        if (!mounted) return;
        setState(() => _updatingStatus = false);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            backgroundColor: const Color(0xFFD32F2F),
            behavior: SnackBarBehavior.floating,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            content: Text(
              'Failed to save delivery: $e',
              style: const TextStyle(
                  color: Colors.white, fontWeight: FontWeight.w600),
            ),
          ),
        );
        return;
      }

      // Push a "delivered" notification to the user that owns this order.
      if (userUid.isNotEmpty) {
        final now = DateTime.now();
        const months = [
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
        int hh12 = now.hour % 12;
        if (hh12 == 0) hh12 = 12;
        final mm = now.minute.toString().padLeft(2, '0');
        final ampm = now.hour >= 12 ? 'PM' : 'AM';
        final dateStr =
            '${months[now.month - 1]} ${now.day}, ${now.year} • $hh12:$mm $ampm';

        final orderLabel =
            (_order['req_id'] ?? _order['order_id'] ?? '').toString();
        final shortOrder = orderLabel.isNotEmpty ? '#$orderLabel' : '';
        try {
          await NotificationService.add(
            recipientId: userUid,
            recipientRole: 'user',
            type: 'order_delivered',
            title: 'Your order has been delivered',
            message: shortOrder.isNotEmpty
                ? 'Order $shortOrder was delivered on $dateStr. Tap here to view the delivery photo.'
                : 'Your order was delivered on $dateStr. Tap here to view the delivery photo.',
            orderId: orderId,
            deliveryRiderUid: authUser?.uid,
            deliveryProofUrl: proofUrl,
          );
        } catch (_) {
          // Notifications are best-effort; ignore failures.
        }
      }
    }

    widget.onStatusUpdated('delivered');

    if (!mounted) return;
    setState(() {
      _order = {
        ..._order,
        'status': 'delivered',
        'delivery_proof_url': proofUrl,
        if (_gallons > 0) ...{
          'delivery_gallons_returned': _returnedForThisDelivery,
          'delivery_gallons_unreturned': _unreturnedFromThisDelivery,
          'customer_prior_unreturned_snapshot':
              _priorCustomerUnreturned,
        },
        if (recordedDeliveryMeters != null)
          'delivery_route_meters': recordedDeliveryMeters.round(),
      };
      _updatingStatus = false;
    });

    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: const Color(0xFF2E7D32),
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: const Text(
          'Order marked as Delivered with proof.',
          style: TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _buildGallonDepositCard() {
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        border: Border.all(
          color: const Color(0xFF1565C0).withOpacity(0.35),
        ),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              const Icon(Icons.local_drink_rounded,
                  color: Color(0xFF1565C0), size: 22),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  'Container returns',
                  style: GoogleFonts.poppins(
                    fontWeight: FontWeight.w800,
                    fontSize: 14,
                    color: const Color(0xFF0C2F56),
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 10),
          if (_priorCustomerUnreturned > 0)
            Padding(
              padding: const EdgeInsets.only(bottom: 10),
              child: Container(
                width: double.infinity,
                padding: const EdgeInsets.all(12),
                decoration: BoxDecoration(
                  color: const Color(0xFFFFF3E0),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                      color: const Color(0xFFE65100).withOpacity(0.35)),
                ),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Icon(Icons.info_outline_rounded,
                        color: Colors.deepOrange.shade800, size: 22),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        'Customer record shows $_priorCustomerUnreturned prior '
                        'container balance (non-returned / refill gallons) before this delivery.',
                        style: TextStyle(
                          fontSize: 12.5,
                          height: 1.35,
                          fontWeight: FontWeight.w600,
                          color: Colors.brown.shade800,
                        ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          Text(
            'This order includes $_gallons refill gallon${_gallons == 1 ? '' : 's'}. '
            'Enter how many gallons the customer is not returning now (keeps / no branded empties to hand back). '
            'Returned empties for this drop-off are calculated as $_gallons minus that number.',
            style: TextStyle(
              fontSize: 13,
              color: Colors.black.withOpacity(0.72),
              height: 1.35,
            ),
          ),
          const SizedBox(height: 14),
          TextField(
            controller: _unreturnedGallonsController,
            keyboardType: TextInputType.number,
            inputFormatters: <TextInputFormatter>[
              TextInputFormatter.withFunction(
                (oldValue, newValue) {
                  final t = newValue.text;
                  if (t.isEmpty) return newValue;
                  if (RegExp(r'^\d*$').hasMatch(t)) return newValue;
                  return oldValue;
                },
              ),
            ],
            onChanged: _onUnreturnedGallonsChanged,
            style: const TextStyle(
              fontSize: 16,
              fontWeight: FontWeight.w600,
              color: Colors.black87,
            ),
            decoration: InputDecoration(
              labelText: 'Unreturned gallons (this drop-off)',
              hintText: '0 – $_gallons (digits only)',
              helperText: 'Numeric keypad — letters are blocked.',
              errorText: _unreturnedInputError,
              filled: true,
              fillColor: const Color(0xFFF5F7FA),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(12),
              ),
            ),
          ),
          const SizedBox(height: 12),
          Container(
            width: double.infinity,
            padding: const EdgeInsets.all(12),
            decoration: BoxDecoration(
              color: const Color(0xFFE8F5E9),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Icon(Icons.inventory_2_outlined,
                    color: Colors.green.shade800, size: 20),
                const SizedBox(width: 10),
                Expanded(
                  child: Text(
                    _unreturnedGallonsEntry == null
                        ? 'Enter a valid unreturned count above (0–$_gallons) — Mark as Delivered unlocks after that.'
                        : 'Unreturned with customer: $_unreturnedFromThisDelivery • '
                            'Returned empties this drop: $_returnedForThisDelivery '
                            '(station balance updates when delivery completes).',
                    style: TextStyle(
                      fontSize: 12.5,
                      fontWeight: FontWeight.w600,
                      color: Colors.green.shade900,
                      height: 1.35,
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

  Widget _proofOption({
    required IconData icon,
    required String label,
    required String subtitle,
    required VoidCallback onTap,
  }) {
    return Material(
      color: const Color(0xFFF3F7FB),
      borderRadius: BorderRadius.circular(14),
      child: InkWell(
        borderRadius: BorderRadius.circular(14),
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          child: Row(
            children: [
              Container(
                width: 44,
                height: 44,
                decoration: BoxDecoration(
                  color: const Color(0xFF0C2F56).withOpacity(0.10),
                  borderRadius: BorderRadius.circular(12),
                ),
                child: Icon(icon, color: const Color(0xFF0C2F56), size: 22),
              ),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      label,
                      style: const TextStyle(
                        fontWeight: FontWeight.w800,
                        fontSize: 14,
                        color: Color(0xFF0C2F56),
                      ),
                    ),
                    const SizedBox(height: 2),
                    Text(
                      subtitle,
                      style: TextStyle(
                        color: Colors.black.withOpacity(0.55),
                        fontSize: 12,
                      ),
                    ),
                  ],
                ),
              ),
              Icon(Icons.chevron_right_rounded,
                  color: Colors.black.withOpacity(0.4)),
            ],
          ),
        ),
      ),
    );
  }

  Future<String> _uploadDeliveryProof(String path) async {
    if (kCloudinaryUploadPreset.isEmpty) {
      throw Exception('Cloudinary upload preset is not set');
    }
    final uri = Uri.parse(
      'https://api.cloudinary.com/v1_1/$kCloudinaryCloudName/image/upload',
    );
    final request = http.MultipartRequest('POST', uri)
      ..fields['upload_preset'] = kCloudinaryUploadPreset
      ..fields['folder'] = 'droppoint/delivery_proofs';
    request.files.add(await http.MultipartFile.fromPath('file', path));

    final streamed = await request.send().timeout(const Duration(seconds: 60));
    final res = await http.Response.fromStream(streamed);
    if (res.statusCode >= 400) {
      String message = 'Cloudinary upload failed';
      try {
        final m = jsonDecode(res.body);
        if (m is Map && m['error'] is Map) {
          message = (m['error'] as Map)['message']?.toString() ?? message;
        }
      } catch (_) {}
      throw Exception(message);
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

  Future<void> _reportIssue() async {
    String selectedType = 'returned';
    final reasonController = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          shape:
              RoundedRectangleBorder(borderRadius: BorderRadius.circular(20)),
          title: const Text(
            'Report Delivery Issue',
            style: TextStyle(fontWeight: FontWeight.w800, fontSize: 16),
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text(
                'Issue type:',
                style: TextStyle(
                    fontWeight: FontWeight.w600,
                    fontSize: 13,
                    color: Colors.black87),
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  _issueTypeChip(
                    'returned',
                    'Returned',
                    selectedType,
                    (v) => setDialogState(() => selectedType = v),
                  ),
                  const SizedBox(width: 8),
                  _issueTypeChip(
                    'failed',
                    'Failed',
                    selectedType,
                    (v) => setDialogState(() => selectedType = v),
                  ),
                ],
              ),
              const SizedBox(height: 16),
              TextField(
                controller: reasonController,
                maxLines: 3,
                decoration: InputDecoration(
                  hintText: 'Reason (optional)',
                  hintStyle:
                      const TextStyle(color: Colors.black38, fontSize: 13),
                  border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12)),
                  contentPadding: const EdgeInsets.all(12),
                  isDense: true,
                ),
                style: const TextStyle(fontSize: 13),
              ),
            ],
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: selectedType == 'failed'
                    ? const Color(0xFFD32F2F)
                    : const Color(0xFFE65100),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10)),
              ),
              onPressed: () => Navigator.pop(ctx, true),
              child: Text(
                selectedType == 'failed'
                    ? 'Mark as Failed'
                    : 'Mark as Returned',
                style: const TextStyle(fontWeight: FontWeight.w700),
              ),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true || !mounted) return;

    setState(() => _updatingStatus = true);
    await Future.delayed(const Duration(milliseconds: 350));

    final reason = reasonController.text.trim();
    final orderId = (_order['id'] ?? '').toString();
    final isRealOrder = orderId.isNotEmpty &&
        !orderId.startsWith('DRP-') &&
        !orderId.startsWith('rider-dummy');

    widget.onStatusUpdated(selectedType);

    if (isRealOrder) {
      final authUser = FirebaseAuth.instance.currentUser;
      await FirebaseFirestore.instance
          .collection('request_orders')
          .doc(orderId)
          .update({
        'status': selectedType,
        'transit_status': selectedType,
        'return_reason': reason.isNotEmpty ? reason : null,
        'returned_at': FieldValue.serverTimestamp(),
        if ((_order['rider_uid'] ?? '').toString().trim().isEmpty &&
            authUser != null)
          'rider_uid': authUser.uid,
      });
    }

    setState(() {
      _order = {
        ..._order,
        'status': selectedType,
        if (reason.isNotEmpty) 'return_reason': reason,
      };
      _updatingStatus = false;
    });

    if (!mounted) return;
    final color = selectedType == 'failed'
        ? const Color(0xFFD32F2F)
        : const Color(0xFFE65100);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        backgroundColor: color,
        behavior: SnackBarBehavior.floating,
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
        content: Text(
          'Order marked as ${selectedType == 'failed' ? 'Failed' : 'Returned'}',
          style:
              const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
        ),
      ),
    );
  }

  Widget _issueTypeChip(
    String value,
    String label,
    String selected,
    void Function(String) onSelect,
  ) {
    final isSelected = value == selected;
    final color =
        value == 'failed' ? const Color(0xFFD32F2F) : const Color(0xFFE65100);
    return GestureDetector(
      onTap: () => onSelect(value),
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
        decoration: BoxDecoration(
          color: isSelected ? color.withOpacity(0.12) : Colors.grey.shade100,
          borderRadius: BorderRadius.circular(999),
          border: Border.all(
            color: isSelected ? color : Colors.grey.shade300,
            width: 1.5,
          ),
        ),
        child: Text(
          label,
          style: TextStyle(
            color: isSelected ? color : Colors.black54,
            fontWeight: FontWeight.w700,
            fontSize: 13,
          ),
        ),
      ),
    );
  }

  String _statusDisplayLabel(String raw) {
    switch (raw.trim().toLowerCase()) {
      case 'active':
        return 'Accepted';
      case 'picked_up':
        return 'Picked Up';
      case 'on_the_way':
        return 'On the Way';
      case 'delivered':
      case 'completed':
        return 'Delivered';
      case 'returned':
        return 'Returned';
      case 'failed':
        return 'Failed';
      default:
        return 'Assigned';
    }
  }

  // ── Field helpers ──────────────────────────────────────────

  String get _recipientName => (_order['recipient_name'] ??
          _order['recipientName'] ??
          _order['customer_name'] ??
          _order['customerName'] ??
          'Recipient')
      .toString();

  String get _recipientPhone => (_order['recipient_phone'] ??
          _order['recipientPhone'] ??
          _order['customer_phone'] ??
          _order['customerPhone'] ??
          _order['customer_contact'] ??
          _order['customerContact'] ??
          _order['phone'] ??
          '')
      .toString()
      .trim();

  String get _recipientProfileUrl => (_order['recipient_profile'] ??
          _order['recipientProfile'] ??
          _order['customer_profile'] ??
          _order['customerProfile'] ??
          '')
      .toString()
      .trim();

  String get _stationName =>
      (_order['station_name'] ?? _order['stationName'] ?? 'DropPoint Station')
          .toString();

  String get _address => (_order['delivery_address'] ??
          _order['deliveryAddress'] ??
          _order['address'] ??
          'No address')
      .toString();

  String get _notes => (_order['notes'] ??
          _order['instructions'] ??
          _order['delivery_notes'] ??
          _order['deliveryNotes'] ??
          _order['special_instructions'] ??
          '')
      .toString()
      .trim();

  int get _gallons => (_order['gallons'] as num?)?.toInt() ?? 0;

  String get _paymentMethod {
    final raw = (_order['payment_method'] ?? _order['paymentMethod'] ?? 'COD')
        .toString()
        .toUpperCase();
    if (raw.contains('GCASH') || raw.contains('ONLINE')) return 'GCash';
    return 'COD';
  }

  double get _totalFee =>
      (_order['totalAmount'] as num?)?.toDouble() ??
      (_order['total_fee'] as num?)?.toDouble() ??
      (_order['totalFee'] as num?)?.toDouble() ??
      0.0;

  String get _orderNumber => (_order['order_number'] ??
          _order['orderNumber'] ??
          _order['order_id'] ??
          _order['orderId'] ??
          _order['id'] ??
          'N/A')
      .toString();

  String get _deliveryDate => dpFormatOrderScheduleDate(_order);

  String get _deliveryTime => dpFormatOrderScheduleTime(_order);

  List<Map<String, dynamic>> get _products {
    final raw = _order['products'] ?? _order['items'] ?? _order['order_items'];
    if (raw is List) {
      return raw.map((e) {
        if (e is Map<String, dynamic>) return e;
        return <String, dynamic>{'name': e.toString(), 'qty': 1};
      }).toList();
    }
    return [];
  }

  // ── Build ─────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    final bool isDelivered =
        _currentStatus == 'delivered' || _currentStatus == 'completed';
    final bool isTerminal = isDelivered ||
        _currentStatus == 'returned' ||
        _currentStatus == 'failed';

    return Scaffold(
      backgroundColor: const Color(0xFFF3F7FB),
      body: Column(
        children: [
          // Gradient header
          Container(
            decoration: const BoxDecoration(
              gradient: DPGradients.heroCard,
              borderRadius: BorderRadius.vertical(bottom: Radius.circular(32)),
            ),
            child: SafeArea(
              bottom: false,
              child: Padding(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    // Back + order number row
                    Row(
                      children: [
                        IconButton(
                          onPressed: () => Navigator.of(context).pop(),
                          icon: const Icon(Icons.arrow_back_rounded,
                              color: Colors.white),
                          padding: EdgeInsets.zero,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: Text(
                            'Order Details',
                            style: DPText.h3(color: Colors.white),
                          ),
                        ),
                        Container(
                          padding: const EdgeInsets.symmetric(
                              horizontal: 12, vertical: 5),
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(0.18),
                            borderRadius: BorderRadius.circular(999),
                          ),
                          child: Text(
                            '#$_orderNumber',
                            style: GoogleFonts.poppins(
                              color: Colors.white,
                              fontSize: 12,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 16),
                    // Customer avatar + name + status chip
                    Row(
                      children: [
                        CircleAvatar(
                          radius: 32,
                          backgroundColor: Colors.white.withOpacity(0.2),
                          backgroundImage: _recipientProfileUrl.isNotEmpty &&
                                  _recipientProfileUrl.startsWith('http')
                              ? NetworkImage(_recipientProfileUrl)
                              : null,
                          child: _recipientProfileUrl.isEmpty ||
                                  !_recipientProfileUrl.startsWith('http')
                              ? const Icon(Icons.person_rounded,
                                  color: Colors.white, size: 32)
                              : null,
                        ),
                        const SizedBox(width: 14),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _recipientName,
                                style: DPText.h2(color: Colors.white),
                              ),
                              const SizedBox(height: 4),
                              Text(
                                _stationName,
                                style: DPText.small(
                                  color: Colors.white.withOpacity(0.78),
                                ),
                              ),
                            ],
                          ),
                        ),
                        _statusBadge(_currentStatus),
                      ],
                    ),
                    const SizedBox(height: 18),
                    _buildStatusStepper(),
                  ],
                ),
              ),
            ),
          ),

          // Scrollable detail sections
          Expanded(
            child: ListView(
              padding: const EdgeInsets.fromLTRB(16, 20, 16, 24),
              children: [
                _sectionCard(
                  title: 'Customer',
                  icon: Icons.person_outline_rounded,
                  trailing: _recipientPhone.isNotEmpty
                      ? _actionChip(
                          label: 'Call',
                          icon: Icons.call_rounded,
                          onTap: () =>
                              ScaffoldMessenger.of(context).showSnackBar(
                            SnackBar(
                              content: Text('Calling $_recipientPhone…'),
                              behavior: SnackBarBehavior.floating,
                            ),
                          ),
                        )
                      : null,
                  children: [
                    _infoRow(Icons.person_rounded, _recipientName),
                    if (_recipientPhone.isNotEmpty)
                      _infoRow(Icons.phone_rounded, _recipientPhone),
                  ],
                ),
                const SizedBox(height: 12),
                _sectionCard(
                  title: 'Delivery Details',
                  icon: Icons.local_shipping_rounded,
                  children: [
                    _infoRow(Icons.calendar_today_rounded, _deliveryDate),
                    _infoRow(Icons.access_time_rounded, _deliveryTime),
                    _infoRow(Icons.location_on_rounded, _address),
                  ],
                ),
                if (!isTerminal && dpOrderIsSchedulePastDue(_order)) ...[
                  const SizedBox(height: 12),
                  Container(
                    width: double.infinity,
                    padding: const EdgeInsets.all(14),
                    decoration: BoxDecoration(
                      color: const Color(0xFFE65100).withOpacity(0.12),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: const Color(0xFFE65100).withOpacity(0.35),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(Icons.schedule_rounded,
                            color: Colors.deepOrange.shade800, size: 22),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Text(
                            'Due: scheduled delivery time has already passed. Please prioritize this order.',
                            style: TextStyle(
                              fontSize: 13.5,
                              fontWeight: FontWeight.w600,
                              height: 1.4,
                              color: Colors.black.withOpacity(0.86),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 12),
                if (!isTerminal &&
                    _currentStatus == 'on_the_way' &&
                    _gallons > 0) ...[
                  _buildGallonDepositCard(),
                  const SizedBox(height: 12),
                ],
                _buildProductsCard(),
                const SizedBox(height: 12),
                _buildPaymentCard(),
                if (_notes.isNotEmpty) ...[
                  const SizedBox(height: 12),
                  _sectionCard(
                    title: 'Customer Instructions',
                    icon: Icons.notes_rounded,
                    children: [
                      Container(
                        width: double.infinity,
                        padding: const EdgeInsets.all(12),
                        decoration: BoxDecoration(
                          color: const Color(0xFFF0F6FF),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: Text(
                          _notes,
                          style: const TextStyle(
                            fontSize: 13.5,
                            color: Colors.black87,
                            height: 1.5,
                          ),
                        ),
                      ),
                    ],
                  ),
                  const SizedBox(height: 12),
                ],
                if (isDelivered)
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: const Color(0xFF2E7D32).withOpacity(0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                          color: const Color(0xFF2E7D32).withOpacity(0.3)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Row(
                          children: [
                            Icon(Icons.check_circle_rounded,
                                color: Color(0xFF2E7D32)),
                            SizedBox(width: 12),
                            Expanded(
                              child: Text(
                                'This order has been delivered successfully.',
                                style: TextStyle(
                                  color: Color(0xFF2E7D32),
                                  fontWeight: FontWeight.w600,
                                  fontSize: 14,
                                ),
                              ),
                            ),
                          ],
                        ),
                        if ((_order['delivery_proof_url']?.toString() ?? '')
                            .isNotEmpty) ...[
                          const SizedBox(height: 12),
                          const Text(
                            'Proof of delivery',
                            style: TextStyle(
                              fontSize: 12,
                              color: Color(0xFF2E7D32),
                              fontWeight: FontWeight.w800,
                              letterSpacing: 0.4,
                            ),
                          ),
                          const SizedBox(height: 8),
                          ClipRRect(
                            borderRadius: BorderRadius.circular(12),
                            child: Image.network(
                              _order['delivery_proof_url'].toString(),
                              fit: BoxFit.cover,
                              width: double.infinity,
                              height: 160,
                              errorBuilder: (_, __, ___) => Container(
                                height: 160,
                                color: Colors.black12,
                                alignment: Alignment.center,
                                child: const Icon(Icons.broken_image_outlined,
                                    color: Colors.black45),
                              ),
                            ),
                          ),
                        ],
                        if (_order.containsKey('delivery_gallons_returned') ||
                            _order.containsKey(
                                'delivery_gallons_unreturned')) ...[
                          const SizedBox(height: 12),
                          Text(
                            'Containers from this delivery: '
                            '${_order['delivery_gallons_returned'] ?? 0} returned • '
                            '${_order['delivery_gallons_unreturned'] ?? 0} kept / unreturned',
                            style: TextStyle(
                              fontSize: 12.5,
                              fontWeight: FontWeight.w600,
                              color: Colors.green.shade900,
                              height: 1.35,
                            ),
                          ),
                          if (_order.containsKey(
                              'customer_prior_unreturned_snapshot'))
                            Padding(
                              padding: const EdgeInsets.only(top: 6),
                              child: Text(
                                'Prior customer balance snapshot (before delivery): '
                                '${_order['customer_prior_unreturned_snapshot']}',
                                style: const TextStyle(
                                  fontSize: 11.5,
                                  color: Colors.black54,
                                  height: 1.35,
                                ),
                              ),
                            ),
                        ],
                      ],
                    ),
                  ),
                if (_currentStatus == 'returned' ||
                    _currentStatus == 'failed') ...[
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      color: (_currentStatus == 'failed'
                              ? const Color(0xFFD32F2F)
                              : const Color(0xFFE65100))
                          .withOpacity(0.10),
                      borderRadius: BorderRadius.circular(14),
                      border: Border.all(
                        color: (_currentStatus == 'failed'
                                ? const Color(0xFFD32F2F)
                                : const Color(0xFFE65100))
                            .withOpacity(0.3),
                      ),
                    ),
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Icon(
                          _currentStatus == 'failed'
                              ? Icons.cancel_rounded
                              : Icons.assignment_return_rounded,
                          color: _currentStatus == 'failed'
                              ? const Color(0xFFD32F2F)
                              : const Color(0xFFE65100),
                        ),
                        const SizedBox(width: 12),
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                _currentStatus == 'failed'
                                    ? 'Delivery marked as Failed'
                                    : 'Order marked as Returned',
                                style: TextStyle(
                                  color: _currentStatus == 'failed'
                                      ? const Color(0xFFD32F2F)
                                      : const Color(0xFFE65100),
                                  fontWeight: FontWeight.w700,
                                  fontSize: 14,
                                ),
                              ),
                              if ((_order['return_reason'] ?? '')
                                  .toString()
                                  .isNotEmpty) ...[
                                const SizedBox(height: 4),
                                Text(
                                  'Reason: ${_order['return_reason']}',
                                  style: TextStyle(
                                    color: (_currentStatus == 'failed'
                                            ? const Color(0xFFD32F2F)
                                            : const Color(0xFFE65100))
                                        .withOpacity(0.8),
                                    fontSize: 12.5,
                                  ),
                                ),
                              ],
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ],
            ),
          ),
        ],
      ),
      bottomNavigationBar: _buildBottomBar(isDelivered, isTerminal),
    );
  }

  // ── Widgets ────────────────────────────────────────────────

  Widget _statusBadge(String status) {
    final label = _statusDisplayLabel(status);
    final Color bg;
    final Color fg;
    switch (status) {
      case 'delivered':
      case 'completed':
        bg = const Color(0xFF2E7D32);
        fg = Colors.white;
        break;
      case 'on_the_way':
        bg = const Color(0xFF0288D1);
        fg = Colors.white;
        break;
      case 'picked_up':
        bg = const Color(0xFFF57C00);
        fg = Colors.white;
        break;
      case 'active':
        bg = const Color(0xFF388E3C);
        fg = Colors.white;
        break;
      case 'returned':
        bg = const Color(0xFFE65100);
        fg = Colors.white;
        break;
      case 'failed':
        bg = const Color(0xFFD32F2F);
        fg = Colors.white;
        break;
      default:
        bg = Colors.white.withOpacity(0.22);
        fg = Colors.white;
    }
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
      decoration:
          BoxDecoration(color: bg, borderRadius: BorderRadius.circular(999)),
      child: Text(label,
          style:
              TextStyle(color: fg, fontSize: 11, fontWeight: FontWeight.w700)),
    );
  }

  Widget _buildStatusStepper() {
    const steps = [
      'Assigned',
      'Accepted',
      'Picked Up',
      'On the Way',
      'Delivered'
    ];
    final step = _statusStep;
    return Row(
      children: List.generate(steps.length * 2 - 1, (i) {
        if (i.isOdd) {
          final lineIdx = i ~/ 2;
          return Expanded(
            child: Container(
              height: 2,
              color:
                  lineIdx < step ? Colors.white : Colors.white.withOpacity(0.3),
            ),
          );
        }
        final dotIdx = i ~/ 2;
        final done = dotIdx < step;
        final active = dotIdx == step;
        return Column(
          children: [
            Container(
              width: 20,
              height: 20,
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: done
                    ? Colors.white
                    : active
                        ? const Color(0xFF64B5F6)
                        : Colors.white.withOpacity(0.25),
                border: Border.all(
                  color: active ? Colors.white : Colors.transparent,
                  width: 2,
                ),
              ),
              child: done
                  ? const Icon(Icons.check, size: 12, color: Color(0xFF0C2F56))
                  : null,
            ),
            const SizedBox(height: 4),
            Text(
              steps[dotIdx],
              style: TextStyle(
                color: done || active
                    ? Colors.white
                    : Colors.white.withOpacity(0.45),
                fontSize: 9,
                fontWeight: FontWeight.w600,
              ),
            ),
          ],
        );
      }),
    );
  }

  Widget _sectionCard({
    required String title,
    required IconData icon,
    required List<Widget> children,
    Widget? trailing,
  }) {
    return DPCard(
      padding: const EdgeInsets.all(18),
      radius: 20,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Container(
                width: 32,
                height: 32,
                decoration: BoxDecoration(
                  color: DPColors.infoSoft,
                  borderRadius: BorderRadius.circular(10),
                ),
                child: Icon(icon, size: 18, color: DPColors.blueAccent2),
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  title,
                  style: DPText.h4(color: DPColors.navy),
                ),
              ),
              if (trailing != null) trailing,
            ],
          ),
          const SizedBox(height: 14),
          ...children,
        ],
      ),
    );
  }

  Widget _infoRow(IconData icon, String text) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 8),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Icon(icon, size: 16, color: Colors.black45),
          const SizedBox(width: 10),
          Expanded(
            child: Text(
              text,
              style: const TextStyle(
                  fontSize: 14, color: Colors.black87, height: 1.35),
            ),
          ),
        ],
      ),
    );
  }

  Widget _actionChip({
    required String label,
    required IconData icon,
    required VoidCallback onTap,
  }) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
        decoration: BoxDecoration(
          color: const Color(0xFFE3F2FD),
          borderRadius: BorderRadius.circular(999),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icon, size: 14, color: const Color(0xFF1565C0)),
            const SizedBox(width: 4),
            Text(
              label,
              style: const TextStyle(
                color: Color(0xFF1565C0),
                fontSize: 12,
                fontWeight: FontWeight.w700,
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildProductsCard() {
    final products = _products;
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.water_drop_rounded,
                  size: 18, color: Color(0xFF1565C0)),
              SizedBox(width: 8),
              Text(
                'Products Ordered',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0C2F56),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            decoration: BoxDecoration(
              gradient: const LinearGradient(
                colors: [Color(0xFFE3F2FD), Color(0xFFBBDEFB)],
              ),
              borderRadius: BorderRadius.circular(12),
            ),
            child: Row(
              children: [
                const Icon(Icons.opacity_rounded,
                    color: Color(0xFF1565C0), size: 20),
                const SizedBox(width: 10),
                Text(
                  '$_gallons Gallon${_gallons != 1 ? "s" : ""}',
                  style: const TextStyle(
                    fontSize: 15,
                    fontWeight: FontWeight.w800,
                    color: Color(0xFF0C2F56),
                  ),
                ),
              ],
            ),
          ),
          if (products.isNotEmpty) ...[
            const SizedBox(height: 10),
            ...products.map((p) {
              final name = (p['name'] ??
                      p['product_name'] ??
                      p['productName'] ??
                      'Product')
                  .toString();
              final qty = (p['qty'] as num?)?.toInt() ??
                  (p['quantity'] as num?)?.toInt() ??
                  1;
              final price = (p['price'] as num?)?.toDouble() ??
                  (p['unit_price'] as num?)?.toDouble() ??
                  0.0;
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  children: [
                    Container(
                      width: 6,
                      height: 6,
                      decoration: const BoxDecoration(
                        shape: BoxShape.circle,
                        color: Color(0xFF1565C0),
                      ),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        name,
                        style: const TextStyle(
                            fontSize: 13.5, color: Colors.black87),
                      ),
                    ),
                    Text(
                      'x$qty',
                      style: const TextStyle(
                        fontSize: 13,
                        fontWeight: FontWeight.w700,
                        color: Colors.black54,
                      ),
                    ),
                    if (price > 0) ...[
                      const SizedBox(width: 8),
                      Text(
                        'PHP ${price.toStringAsFixed(2)}',
                        style: const TextStyle(
                          fontSize: 13,
                          color: Color(0xFF0C2F56),
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              );
            }),
          ],
        ],
      ),
    );
  }

  Widget _buildPaymentCard() {
    final isCod = _paymentMethod == 'COD';
    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(18),
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.05),
            blurRadius: 10,
            offset: const Offset(0, 3),
          ),
        ],
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          const Row(
            children: [
              Icon(Icons.payments_rounded, size: 18, color: Color(0xFF1565C0)),
              SizedBox(width: 8),
              Text(
                'Payment',
                style: TextStyle(
                  fontSize: 14,
                  fontWeight: FontWeight.w800,
                  color: Color(0xFF0C2F56),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Container(
                padding:
                    const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                decoration: BoxDecoration(
                  color:
                      isCod ? const Color(0xFFFFF3E0) : const Color(0xFFE8F5E9),
                  borderRadius: BorderRadius.circular(999),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      isCod ? Icons.money_rounded : Icons.phone_android_rounded,
                      size: 14,
                      color: isCod
                          ? const Color(0xFFE65100)
                          : const Color(0xFF2E7D32),
                    ),
                    const SizedBox(width: 6),
                    Text(
                      _paymentMethod,
                      style: TextStyle(
                        color: isCod
                            ? const Color(0xFFE65100)
                            : const Color(0xFF2E7D32),
                        fontSize: 12,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ],
                ),
              ),
              const Spacer(),
              Column(
                crossAxisAlignment: CrossAxisAlignment.end,
                children: [
                  const Text(
                    'Order Total',
                    style: TextStyle(fontSize: 11, color: Colors.black45),
                  ),
                  Text(
                    'PHP ${_totalFee.toStringAsFixed(2)}',
                    style: const TextStyle(
                      fontSize: 18,
                      fontWeight: FontWeight.w900,
                      color: Color(0xFF0C2F56),
                    ),
                  ),
                ],
              ),
            ],
          ),
        ],
      ),
    );
  }

  Widget _buildBottomBar(bool isDelivered, [bool isTerminal = false]) {
    return Container(
      decoration: BoxDecoration(
        color: Colors.white,
        boxShadow: [
          BoxShadow(
            color: Colors.black.withOpacity(0.08),
            blurRadius: 16,
            offset: const Offset(0, -4),
          ),
        ],
      ),
      padding: EdgeInsets.fromLTRB(
        16,
        12,
        16,
        MediaQuery.of(context).padding.bottom + 12,
      ),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!isTerminal) ...[
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: () => Navigator.of(context).pop(),
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFF1565C0),
                  side: const BorderSide(color: Color(0xFF1565C0)),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.map_rounded, size: 18),
                label: const Text(
                  'Open Route / Navigate',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const SizedBox(height: 8),
            SizedBox(
              width: double.infinity,
              child: OutlinedButton.icon(
                onPressed: _updatingStatus ? null : _reportIssue,
                style: OutlinedButton.styleFrom(
                  foregroundColor: const Color(0xFFE65100),
                  side: const BorderSide(color: Color(0xFFE65100)),
                  padding: const EdgeInsets.symmetric(vertical: 13),
                  shape: RoundedRectangleBorder(
                      borderRadius: BorderRadius.circular(14)),
                ),
                icon: const Icon(Icons.report_problem_rounded, size: 18),
                label: const Text(
                  'Report Issue',
                  style: TextStyle(fontWeight: FontWeight.w700),
                ),
              ),
            ),
            const SizedBox(height: 8),
          ],
          if (!isTerminal &&
              !_canMarkDeliveredPrimary &&
              _currentStatus == 'on_the_way') ...[
            Container(
              width: double.infinity,
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 10),
              decoration: BoxDecoration(
                color: Colors.grey.shade200,
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text(
                'Enter unreturned gallons above (numbers only) — Mark as Delivered stays disabled until the value is valid.',
                textAlign: TextAlign.center,
                style: TextStyle(
                  fontSize: 12,
                  fontWeight: FontWeight.w600,
                  color: Colors.grey.shade700,
                  height: 1.35,
                ),
              ),
            ),
            const SizedBox(height: 10),
          ],
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              onPressed: isTerminal ||
                      _updatingStatus ||
                      !_canMarkDeliveredPrimary
                  ? null
                  : _advanceStatus,
              style: FilledButton.styleFrom(
                backgroundColor:
                    isTerminal ? Colors.grey.shade400 : const Color(0xFF1565C0),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 15),
                shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(14)),
                disabledBackgroundColor: Colors.grey.shade400,
              ),
              icon: _updatingStatus
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(
                        color: Colors.white,
                        strokeWidth: 2.5,
                      ),
                    )
                  : Icon(_nextActionIcon, size: 20),
              label: Text(
                _updatingStatus ? 'Updating…' : _nextActionLabel,
                style:
                    const TextStyle(fontSize: 16, fontWeight: FontWeight.w700),
              ),
            ),
          ),
        ],
      ),
    );
  }
}
