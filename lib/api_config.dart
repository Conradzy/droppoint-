/// Backend URL for email verification (and optional profile upload fallback).
///
/// - Android **emulator**: `http://10.0.2.2:8000` reaches the host machine.
/// - **Physical phone** (USB/Wi‑Fi): must be your PC’s LAN IP, e.g.
///   `http://192.168.1.5:8000` — **not** 10.0.2.2.
///
/// `flutter run --dart-define=API_BASE_URL=http://192.168.x.x:8000`
const String kApiBaseUrl = String.fromEnvironment(
  'API_BASE_URL',
  defaultValue: 'http://10.0.2.2:8000',
);

/// Cloudinary cloud name (same as your image URLs: …/v1_1/**dziqaj90l**/…).
const String kCloudinaryCloudName = String.fromEnvironment(
  'CLOUDINARY_CLOUD_NAME',
  defaultValue: 'dziqaj90l',
);

/// **Unsigned** upload preset in Cloudinary (Settings → Upload → Upload presets).
/// Name it exactly this, signing mode **Unsigned**. It does **not** need to be the
/// account “default” preset — the app sends `upload_preset` on every upload.
///
/// In the preset editor, set **Folder** to `droppoint profile` (or allow that folder).
/// Avoid blocking “incoming” uploads; do not require signed uploads for this preset.
///
/// Override: `--dart-define=CLOUDINARY_UPLOAD_PRESET=your_preset_name`
const String kCloudinaryUploadPreset = String.fromEnvironment(
  'CLOUDINARY_UPLOAD_PRESET',
  defaultValue: 'droppoint_profile',
);
