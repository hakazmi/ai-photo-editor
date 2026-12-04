// Local filter test screen: on-device filters applied to a picked photo.
// Pipeline (all on the phone, no network, no AI):
//   colour matrix -> sharpen (high-pass overlay) -> centre light -> bloom (blur + screen)
//   -> sun haze (corner glow) -> grain (tiled noise, overlay) -> vignette
// The same painter draws the preview AND the full-resolution export,
// so you can check "preview matches export" from the report.

import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path_provider/path_provider.dart';

void main() => runApp(const FilterTestApp());

class FilterTestApp extends StatelessWidget {
  const FilterTestApp({super.key});
  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Local Filter Test',
        debugShowCheckedModeBanner: false,
        theme: ThemeData(useMaterial3: true, colorSchemeSeed: const Color(0xFF1B3A4B)),
        home: const FilterTestScreen(),
      );
}

// ---------------------------------------------------------------------------
// Colour matrix helpers. Flutter's ColorFilter.matrix is 4x5, row-major,
// and the last column (offset) is in 0..255 units, not 0..1.
// ---------------------------------------------------------------------------
class CM {
  static const List<double> identity = [
    1, 0, 0, 0, 0, //
    0, 1, 0, 0, 0,
    0, 0, 1, 0, 0,
    0, 0, 0, 1, 0,
  ];

  static List<double> saturation(double s) {
    const lr = 0.2126, lg = 0.7152, lb = 0.0722;
    return [
      lr * (1 - s) + s, lg * (1 - s), lb * (1 - s), 0, 0, //
      lr * (1 - s), lg * (1 - s) + s, lb * (1 - s), 0, 0,
      lr * (1 - s), lg * (1 - s), lb * (1 - s) + s, 0, 0,
      0, 0, 0, 1, 0,
    ];
  }

  static List<double> gain(double r, double g, double b) => [
        r, 0, 0, 0, 0, //
        0, g, 0, 0, 0,
        0, 0, b, 0, 0,
        0, 0, 0, 1, 0,
      ];

  /// Contrast around mid-grey (128).
  static List<double> contrast(double c) {
    final o = 128 * (1 - c);
    return [
      c, 0, 0, 0, o, //
      0, c, 0, 0, o,
      0, 0, c, 0, o,
      0, 0, 0, 1, 0,
    ];
  }

  /// Adds a constant (0..255 units). Positive values lift the blacks (fade).
  static List<double> offset(double r, double g, double b) => [
        1, 0, 0, 0, r, //
        0, 1, 0, 0, g,
        0, 0, 1, 0, b,
        0, 0, 0, 1, 0,
      ];

  /// Keeps only highlights: out = (in - t) * k, clamped. t in 0..1.
  static List<double> highlights(double t, double k) {
    final o = -t * 255 * k;
    return [
      k, 0, 0, 0, o, //
      0, k, 0, 0, o,
      0, 0, k, 0, o,
      0, 0, 0, 1, 0,
    ];
  }

  /// Negative image (used to build the high-pass layer for sharpening).
  static const List<double> invert = [
    -1, 0, 0, 0, 255, //
    0, -1, 0, 0, 255,
    0, 0, -1, 0, 255,
    0, 0, 0, 1, 0,
  ];

  /// Apply [a] first, then [b].
  static List<double> then(List<double> a, List<double> b) {
    final out = List<double>.filled(20, 0);
    for (var row = 0; row < 4; row++) {
      for (var col = 0; col < 5; col++) {
        var v = 0.0;
        for (var k = 0; k < 4; k++) {
          v += b[row * 5 + k] * a[k * 5 + col];
        }
        if (col == 4) v += b[row * 5 + 4];
        out[row * 5 + col] = v;
      }
    }
    return out;
  }

  static List<double> chain(List<List<double>> ms) => ms.reduce(then);

  /// Blend between identity (t = 0) and [m] (t = 1). This is the "strength" slider.
  static List<double> lerp(List<double> m, double t) =>
      List<double>.generate(20, (i) => identity[i] + (m[i] - identity[i]) * t);
}

// ---------------------------------------------------------------------------
// The 3 test filters
// ---------------------------------------------------------------------------
class FilterSpec {
  const FilterSpec({
    required this.name,
    required this.matrix,
    this.grain = 0,
    this.vignette = 0,
    this.bloom = 0,
    this.bloomThreshold = 0.55,
    this.bloomTint = const [1.0, 1.0, 1.0],
    this.sharpen = 0,
    this.centerLight = 0,
    this.centerTint = const [255, 255, 255],
    this.haze = 0,
    this.hazeTint = const [255, 201, 138],
    this.hazeAt = const Alignment(0.95, -1.0),
    this.isOriginal = false,
  });
  final String name;
  final List<double> matrix;
  final double grain; // 0..1 overlay strength
  final double vignette; // 0..1 corner darkness
  final double bloom; // 0..1 glow strength
  final double bloomThreshold; // 0..1, lower = more of the image glows
  final List<double> bloomTint; // RGB gain applied to the glow
  final double sharpen; // 0..1 digicam-style edge sharpening
  final double centerLight; // 0..1 soft "flash" brightening of the centre of the frame
  final List<int> centerTint; // RGB 0..255
  final double haze; // 0..1 warm sun glow from a corner
  final List<int> hazeTint; // RGB 0..255
  final Alignment hazeAt; // where the haze comes from (default: top-right)
  final bool isOriginal;
}

final List<FilterSpec> kFilters = [
  const FilterSpec(name: 'Original', matrix: CM.identity, isOriginal: true),

  // 1) Warm Film: colour transform + faded blacks + grain + vignette
  FilterSpec(
    name: 'Warm Film',
    matrix: CM.chain([
      CM.saturation(0.88),
      CM.gain(1.07, 1.0, 0.90), // warm white balance
      CM.contrast(1.08),
      CM.offset(14, 10, 4), // lifted, slightly warm blacks (fade)
    ]),
    grain: 0.35,
    vignette: 0.35,
  ),

  // 2) Mono Grain: desaturate + contrast curve + strong grain
  FilterSpec(
    name: 'Mono Grain',
    matrix: CM.chain([
      CM.saturation(0),
      CM.contrast(1.22),
      CM.offset(8, 8, 8),
    ]),
    grain: 0.70,
    vignette: 0.25,
  ),

  // 3) Dream Glow: soft colour + bloom (threshold -> blur -> screen blend)
  FilterSpec(
    name: 'Dream Glow',
    matrix: CM.chain([
      CM.saturation(1.10),
      CM.contrast(0.96),
      CM.offset(10, 8, 6),
    ]),
    bloom: 0.60,
    vignette: 0.15,
  ),

  // 4) Lumicam: warm golden film tone, slightly dimmed muted background,
  //    soft warm "flash" on the centre of the frame, warm bloom, vignette, grain.
  FilterSpec(
    name: 'Lumicam',
    matrix: CM.chain([
      CM.saturation(0.85), // muted background colour
      CM.gain(1.04, 0.97, 0.86), // warm golden tone, ~0.3 stop darker overall
      CM.contrast(0.94), // gentle contrast
      CM.offset(12, 8, 2), // faded warm blacks
    ]),
    centerLight: 0.32,
    centerTint: const [255, 214, 168],
    bloom: 0.45,
    bloomThreshold: 0.60,
    bloomTint: const [1.0, 0.86, 0.68], // golden glow
    vignette: 0.50,
    grain: 0.30,
  ),

  // 5) Day Flash: brighter (~+0.5 stop), lifted shadows, low contrast, warm cream tone,
  //    strong creamy bloom, warm sun haze from the top-right corner, soft centre flash.
  FilterSpec(
    name: 'Day Flash',
    matrix: CM.chain([
      CM.gain(1.20, 1.15, 1.04), // brighter + warm
      CM.contrast(0.86), // soft, low contrast
      CM.offset(20, 15, 8), // lifted, creamy shadows
      CM.saturation(1.05),
    ]),
    bloom: 0.70,
    bloomThreshold: 0.50,
    bloomTint: const [1.0, 0.95, 0.84], // creamy white glow
    haze: 0.55,
    hazeTint: const [255, 201, 138],
    hazeAt: const Alignment(0.95, -1.0),
    centerLight: 0.22,
    centerTint: const [255, 241, 224],
    vignette: 0.10,
    grain: 0.15,
  ),

  // 6) Digi Cam (Nikon Coolpix): punchy contrast, saturated CCD colour, warm highlights,
  //    cool shadows, in-camera sharpening, strong vignette, fine noise.
  //    To match Boothie exactly, replace this matrix with the 20 numbers printed by fit_filter.py.
  FilterSpec(
    name: 'Coolpix',
    matrix: CM.chain([
      CM.saturation(1.30), // vivid CCD colour
      CM.contrast(1.22), // punchy, deeper shadows
      CM.gain(1.05, 1.00, 0.95), // warm sunlit highlights
      CM.offset(-8, -2, 6), // cool blue-teal in the shadows
    ]),
    sharpen: 0.60,
    vignette: 0.55,
    grain: 0.18,
  ),
];

// ---------------------------------------------------------------------------
// Painter: one pipeline used for preview and export
// ---------------------------------------------------------------------------
class FilterPainter extends CustomPainter {
  FilterPainter({
    required this.image,
    required this.noise,
    required this.spec,
    required this.strength,
    required this.showOriginal,
  });

  final ui.Image image;
  final ui.Image? noise;
  final FilterSpec spec;
  final double strength;
  final bool showOriginal;

  static Rect _contain(Size inner, Size outer) {
    final scale = math.min(outer.width / inner.width, outer.height / inner.height);
    final w = inner.width * scale, h = inner.height * scale;
    return Rect.fromLTWH((outer.width - w) / 2, (outer.height - h) / 2, w, h);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final src = Rect.fromLTWH(0, 0, image.width.toDouble(), image.height.toDouble());
    final dst = _contain(src.size, size);
    final t = strength.clamp(0.0, 1.0).toDouble();

    canvas.save();
    canvas.clipRect(dst);

    if (showOriginal || spec.isOriginal) {
      canvas.drawImageRect(image, src, dst, Paint()..filterQuality = FilterQuality.medium);
      canvas.restore();
      return;
    }

    // 1) Colour transform (our stand-in for LUT / curves / white balance / fade)
    final m = CM.lerp(spec.matrix, t);
    canvas.drawImageRect(
      image,
      src,
      dst,
      Paint()
        ..filterQuality = FilterQuality.medium
        ..colorFilter = ColorFilter.matrix(m),
    );

    // 1b) Sharpen (digicam in-camera sharpening): build a grey-centred high-pass layer
    //     = 0.5 * image + 0.5 * inverted blur, then overlay-blend it onto the image.
    if (spec.sharpen > 0) {
      final a = (spec.sharpen * t).clamp(0.0, 1.0).toDouble();
      final sig = math.max(1.0, dst.shortestSide * 0.002);
      canvas.saveLayer(
        dst,
        Paint()
          ..blendMode = BlendMode.overlay
          ..color = Color.fromRGBO(255, 255, 255, a),
      );
      canvas.drawImageRect(
        image,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..colorFilter = ColorFilter.matrix(m),
      );
      canvas.saveLayer(
        dst,
        Paint()
          ..color = const Color.fromRGBO(255, 255, 255, 0.5)
          ..imageFilter = ui.ImageFilter.blur(sigmaX: sig, sigmaY: sig),
      );
      canvas.drawImageRect(
        image,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..colorFilter = ColorFilter.matrix(CM.then(m, CM.invert)),
      );
      canvas.restore();
      canvas.restore();
    }

    // 1c) Centre light: soft warm brightening where the person usually is (stand-in for
    //     a flash on the subject; no person detection in this test app).
    if (spec.centerLight > 0) {
      final c = spec.centerTint;
      final a = (spec.centerLight * t).clamp(0.0, 1.0).toDouble();
      canvas.drawRect(
        dst,
        Paint()
          ..blendMode = BlendMode.screen
          ..shader = RadialGradient(
            center: const Alignment(0, -0.15),
            radius: 0.75,
            colors: [Color.fromRGBO(c[0], c[1], c[2], a), Color.fromRGBO(c[0], c[1], c[2], 0)],
            stops: const [0.0, 1.0],
          ).createShader(dst),
      );
    }

    // 2) Bloom: keep highlights, blur them, screen-blend back
    if (spec.bloom > 0) {
      final sigma = dst.shortestSide * 0.012;
      canvas.saveLayer(
        dst,
        Paint()
          ..blendMode = BlendMode.screen
          ..color = Color.fromRGBO(255, 255, 255, (spec.bloom * t).clamp(0.0, 1.0))
          ..imageFilter = ui.ImageFilter.blur(sigmaX: sigma, sigmaY: sigma),
      );
      canvas.drawImageRect(
        image,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.medium
          ..colorFilter = ColorFilter.matrix(CM.chain([
            m,
            CM.highlights(spec.bloomThreshold, 2.5),
            CM.gain(spec.bloomTint[0], spec.bloomTint[1], spec.bloomTint[2]),
          ])),
      );
      canvas.restore();
    }

    // 2b) Sun haze: warm glow washing in from one corner (screen blend).
    if (spec.haze > 0) {
      final c = spec.hazeTint;
      final a = (spec.haze * t).clamp(0.0, 1.0).toDouble();
      canvas.drawRect(
        dst,
        Paint()
          ..blendMode = BlendMode.screen
          ..shader = RadialGradient(
            center: spec.hazeAt,
            radius: 1.1,
            colors: [
              Color.fromRGBO(c[0], c[1], c[2], a),
              Color.fromRGBO(c[0], c[1], c[2], a * 0.35),
              Color.fromRGBO(c[0], c[1], c[2], 0),
            ],
            stops: const [0.0, 0.35, 1.0],
          ).createShader(dst),
      );
    }

    // 3) Grain: tiled mid-grey noise, overlay blend. Tile scales with image size
    //    so preview and full-resolution export look the same.
    final n = noise;
    if (spec.grain > 0 && n != null) {
      final s = (dst.width / 800).clamp(1.0, 6.0).toDouble();
      final a = (spec.grain * t).clamp(0.0, 1.0).toDouble();
      final shader = ImageShader(
        n,
        TileMode.repeated,
        TileMode.repeated,
        Float64List.fromList([s, 0, 0, 0, 0, s, 0, 0, 0, 0, 1, 0, 0, 0, 0, 1]),
      );
      canvas.drawRect(
        dst,
        Paint()
          ..shader = shader
          ..blendMode = BlendMode.overlay
          ..colorFilter = ColorFilter.matrix([
            1, 0, 0, 0, 0, //
            0, 1, 0, 0, 0,
            0, 0, 1, 0, 0,
            0, 0, 0, a, 0,
          ]),
      );
    }

    // 4) Vignette: radial darkening toward the corners
    if (spec.vignette > 0) {
      final v = (spec.vignette * t).clamp(0.0, 1.0).toDouble();
      canvas.drawRect(
        dst,
        Paint()
          ..shader = RadialGradient(
            radius: 0.95,
            colors: [const Color(0x00000000), Color.fromRGBO(0, 0, 0, v)],
            stops: const [0.55, 1.0],
          ).createShader(dst),
      );
    }

    canvas.restore();
  }

  @override
  bool shouldRepaint(FilterPainter old) =>
      old.image != image ||
      old.noise != noise ||
      old.spec != spec ||
      old.strength != strength ||
      old.showOriginal != showOriginal;
}

// ---------------------------------------------------------------------------
// Screen
// ---------------------------------------------------------------------------
class FilterTestScreen extends StatefulWidget {
  const FilterTestScreen({super.key});
  @override
  State<FilterTestScreen> createState() => _FilterTestScreenState();
}

class _FilterTestScreenState extends State<FilterTestScreen> {
  ui.Image? _image;
  ui.Image? _noise;
  FilterSpec _spec = kFilters[1];
  double _strength = 1.0;
  bool _showOriginal = false;
  bool _busy = false;

  @override
  void initState() {
    super.initState();
    _buildNoise().then((n) {
      if (mounted) setState(() => _noise = n);
    });
  }

  @override
  void dispose() {
    _image?.dispose();
    _noise?.dispose();
    super.dispose();
  }

  /// 256x256 grey noise centred on 128, so the overlay blend leaves midtones unchanged.
  Future<ui.Image> _buildNoise() {
    const size = 256;
    final rnd = math.Random(7);
    final px = Uint8List(size * size * 4);
    for (var i = 0; i < size * size; i++) {
      final v = (128 + (rnd.nextInt(61) - 30) + (rnd.nextInt(61) - 30)).clamp(0, 255);
      px[i * 4] = v;
      px[i * 4 + 1] = v;
      px[i * 4 + 2] = v;
      px[i * 4 + 3] = 255;
    }
    final c = Completer<ui.Image>();
    ui.decodeImageFromPixels(px, size, size, ui.PixelFormat.rgba8888, c.complete);
    return c.future;
  }

  Future<void> _pick() async {
    final x = await ImagePicker().pickImage(
      source: ImageSource.gallery,
      maxWidth: 4096,
      maxHeight: 4096,
    );
    if (x == null) return;
    final bytes = await x.readAsBytes();
    final codec = await ui.instantiateImageCodec(bytes);
    final frame = await codec.getNextFrame();
    final old = _image;
    setState(() => _image = frame.image);
    old?.dispose();
  }

  Future<void> _export() async {
    final img = _image;
    if (img == null || _busy) return;
    setState(() => _busy = true);
    final sw = Stopwatch()..start();
    try {
      final w = img.width, h = img.height;
      final rec = ui.PictureRecorder();
      final canvas = Canvas(rec);
      FilterPainter(
        image: img,
        noise: _noise,
        spec: _spec,
        strength: _strength,
        showOriginal: false,
      ).paint(canvas, Size(w.toDouble(), h.toDouble()));
      final out = await rec.endRecording().toImage(w, h);
      final data = await out.toByteData(format: ui.ImageByteFormat.png);
      out.dispose();
      final dir = await getTemporaryDirectory();
      final file = File('${dir.path}/filtered_${_spec.name.replaceAll(' ', '_')}.png');
      await file.writeAsBytes(data!.buffer.asUint8List());
      sw.stop();
      if (!mounted) return;
      await showDialog<void>(
        context: context,
        builder: (_) => AlertDialog(
          title: Text('Exported ${w}x$h in ${sw.elapsedMilliseconds} ms'),
          content: SingleChildScrollView(child: Image.file(file)),
          actions: [TextButton(onPressed: () => Navigator.pop(context), child: const Text('Close'))],
        ),
      );
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text('Export failed: $e')));
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final img = _image;
    return Scaffold(
      appBar: AppBar(title: const Text('Local Filter Test')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: Container(
                color: Colors.black,
                width: double.infinity,
                child: img == null
                    ? const Center(
                        child: Text('Pick a photo to test', style: TextStyle(color: Colors.white70)),
                      )
                    : GestureDetector(
                        onLongPressStart: (_) => setState(() => _showOriginal = true),
                        onLongPressEnd: (_) => setState(() => _showOriginal = false),
                        child: CustomPaint(
                          size: Size.infinite,
                          painter: FilterPainter(
                            image: img,
                            noise: _noise,
                            spec: _spec,
                            strength: _strength,
                            showOriginal: _showOriginal,
                          ),
                        ),
                      ),
              ),
            ),
            const Padding(
              padding: EdgeInsets.only(top: 6),
              child: Text('Long-press the photo to see the original',
                  style: TextStyle(fontSize: 12, color: Colors.grey)),
            ),
            SingleChildScrollView(
              scrollDirection: Axis.horizontal,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              child: Row(
                children: [
                  for (final f in kFilters)
                    Padding(
                      padding: const EdgeInsets.only(right: 8),
                      child: ChoiceChip(
                        label: Text(f.name),
                        selected: _spec == f,
                        onSelected: (_) => setState(() => _spec = f),
                      ),
                    ),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16),
              child: Row(
                children: [
                  const Text('Strength'),
                  Expanded(
                    child: Slider(
                      value: _strength,
                      onChanged: (v) => setState(() => _strength = v),
                    ),
                  ),
                  Text('${(_strength * 100).round()}%'),
                ],
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
              child: Row(
                children: [
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: _pick,
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Pick photo'),
                    ),
                  ),
                  const SizedBox(width: 12),
                  Expanded(
                    child: FilledButton.icon(
                      onPressed: img == null || _busy ? null : _export,
                      icon: _busy
                          ? const SizedBox(width: 16, height: 16, child: CircularProgressIndicator(strokeWidth: 2))
                          : const Icon(Icons.save_alt),
                      label: const Text('Export full-res'),
                    ),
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
