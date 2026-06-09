// Writes two assets from one master:
//   • assets/branding/app_icon.png — white 1024² (launcher / iOS via flutter_launcher_icons)
//   • assets/branding/app_logo_ui.png — same mark, transparent backdrop (splash, auth, in-app)
//
// Input (first arg), or assets/branding/app_logo_source.png if present, else Cloudinary master
// (keep URL in sync with kAppLogoUrl in lib/main.dart).
//
// Run from package root:
//   dart run tool/rebuild_app_icon.dart [<input.png>]

import 'dart:io';
import 'dart:typed_data';

import 'package:http/http.dart' as http;
import 'package:image/image.dart' as img;

const _canvas = 1024;

/// Launcher / store icon: fraction of canvas for the mark (lower = slightly smaller glyph on desktop).
const _launcherContentFrac = 0.59;

/// In-app PNG (splash, landing, chrome): unchanged scale vs launcher if desired.
const _uiContentFrac = 0.64;

/// Fallback when no local file is provided (sync with [kAppLogoUrl] in lib/main.dart).
const _fallbackMasterUrl =
    'https://res.cloudinary.com/dziqaj90l/image/upload/v1774117165/logodrop_qqtg5p.png';

Future<void> main(List<String> args) async {
  final root = Directory.current.path;
  final outLauncher = '$root/assets/branding/app_icon.png';
  final outUi = '$root/assets/branding/app_logo_ui.png';
  final localMaster = File('$root/assets/branding/app_logo_source.png');

  final Uint8List bytes;
  final String sourceDesc;
  if (args.isNotEmpty) {
    final p = args.first.replaceAll('\\', '/');
    bytes = File(p).readAsBytesSync();
    sourceDesc = p;
  } else if (localMaster.existsSync()) {
    bytes = localMaster.readAsBytesSync();
    sourceDesc = localMaster.path;
  } else {
    stderr.writeln(
        'No local master; fetching from Cloudinary ($_fallbackMasterUrl)...',
    );
    final res = await http.get(Uri.parse(_fallbackMasterUrl));
    if (res.statusCode != 200) {
      stderr.writeln(
        'HTTP ${res.statusCode}: place a PNG at assets/branding/app_logo_source.png '
        'or pass a path: dart run tool/rebuild_app_icon.dart <file.png>',
      );
      exit(1);
    }
    bytes = res.bodyBytes;
    sourceDesc = _fallbackMasterUrl;
  }

  final decoded = img.decodeImage(bytes);
  if (decoded == null) {
    stderr.writeln('Could not decode image: $sourceDesc');
    exit(1);
  }

  void writeOutput(String path, double frac, bool whiteBackdrop) {
    var src = decoded.convert(numChannels: 4);

    const bgThreshold = 36;
    for (final p in src) {
      if (p.r <= bgThreshold && p.g <= bgThreshold && p.b <= bgThreshold) {
        p.a = 0;
      }
    }

    src = img.trim(src, mode: img.TrimMode.transparent);

    final maxSide = (_canvas * frac).round();
    final w = src.width;
    final h = src.height;
    final scale = maxSide / (w > h ? w : h);
    final nw = (w * scale).round().clamp(1, 1 << 15);
    final nh = (h * scale).round().clamp(1, 1 << 15);

    final resized = img.copyResize(
      src,
      width: nw,
      height: nh,
      interpolation: img.Interpolation.average,
    );

    final canvas = img.Image(width: _canvas, height: _canvas, numChannels: 4);
    if (whiteBackdrop) {
      img.fill(canvas, color: img.ColorRgba8(255, 255, 255, 255));
    } else {
      img.fill(canvas, color: img.ColorRgba8(0, 0, 0, 0));
    }
    img.compositeImage(canvas, resized, center: true);

    File(path).writeAsBytesSync(img.encodePng(canvas));
    stdout.writeln('Wrote $path');
  }

  writeOutput(outLauncher, _launcherContentFrac, true);
  writeOutput(outUi, _uiContentFrac, false);
  stdout.writeln('Source: $sourceDesc');
}
