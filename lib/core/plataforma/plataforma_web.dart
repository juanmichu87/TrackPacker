import 'dart:async';
import 'dart:js_interop';
import 'dart:math';
import 'dart:typed_data';

import 'package:image_picker/image_picker.dart';
import 'package:web/web.dart' as web;

/// Quita la pantalla de carga de index.html (la app ya se ve).
void quitarPantallaCarga() {
  try {
    web.document.getElementById('carga')?.remove();
  } catch (_) {}
}

/// Que la app recupere su tamaño al cerrar el teclado del móvil.
void prepararTeclado() {
  try {
    // Chrome en Android: el teclado encoge la página (como en una app) en vez de
    // taparla y desplazarla. La etiqueta la crea Flutter al arrancar.
    final meta = web.document.querySelector('meta[name="viewport"]');
    final contenido = meta?.getAttribute('content') ?? '';
    if (meta != null && !contenido.contains('interactive-widget')) {
      meta.setAttribute('content', '$contenido, interactive-widget=resizes-content');
    }
    // Safari en iPhone desplaza la página al abrir el teclado y a veces no la
    // devuelve al cerrarlo: al crecer la vista, se vuelve arriba del todo
    final vista = web.window.visualViewport;
    var alto = vista?.height ?? 0;
    vista?.addEventListener(
      'resize',
      ((web.Event _) {
        final nuevo = vista.height;
        if (nuevo > alto && (web.window.scrollY != 0 || web.window.scrollX != 0)) {
          web.window.scrollTo(0.toJS, 0);
        }
        alto = nuevo;
      }).toJS,
    );
  } catch (_) {}
}

/// Convierte a JPEG cualquier imagen que el navegador sepa abrir (PNG, WebP,
/// HEIC en Safari…), con el lado mayor como mucho de `ladoMaximo` px. El
/// almacén de fotos solo admite JPEG y WebP.
Future<Uint8List> convertirAJpeg(
  Uint8List bytes, {
  int ladoMaximo = 1280,
  double calidad = 0.6,
}) async {
  final imagen = await web.window.createImageBitmap(web.Blob([bytes.toJS].toJS)).toDart;
  final escala = min(1.0, ladoMaximo / max(imagen.width, imagen.height));
  final ancho = max(1, (imagen.width * escala).round());
  final alto = max(1, (imagen.height * escala).round());
  final lienzo = web.HTMLCanvasElement()
    ..width = ancho
    ..height = alto;
  final dibujo = lienzo.getContext('2d')! as web.CanvasRenderingContext2D;
  // Fondo blanco: las zonas transparentes de un PNG saldrían negras en JPEG
  dibujo
    ..fillStyle = 'white'.toJS
    ..fillRect(0, 0, ancho, alto)
    ..drawImage(imagen, 0, 0, ancho, alto);
  imagen.close();

  final listo = Completer<web.Blob?>();
  lienzo.toBlob(((web.Blob? b) => listo.complete(b)).toJS, 'image/jpeg', calidad.toJS);
  final jpeg = await listo.future;
  if (jpeg == null) throw StateError('No se pudo convertir la imagen');
  return (await jpeg.arrayBuffer().toDart).toDart.asUint8List();
}

/// Vibración corta (lectura correcta) o larga (error o duplicado). Los
/// navegadores que no la admiten (p. ej. Safari en iPhone) la ignoran.
void vibrar({bool larga = false}) {
  try {
    web.window.navigator.vibrate((larga ? 400 : 80).toJS);
  } catch (_) {}
}

/// El navegador solo permite usar la cámara en páginas seguras (HTTPS o localhost).
bool get contextoSeguro => web.window.isSecureContext;

// --- Lectura de códigos en fotos con ZXing (zxing-wasm) -----------------------
// Es la misma librería que usa el escáner en directo cuando el navegador no
// trae lector propio, en la versión fijada por mobile_scanner.

const _urlZxing = 'https://cdn.jsdelivr.net/npm/zxing-wasm@3.1.3/dist/iife/reader/index.js';

/// Formato de la base de datos → nombres de zxing-wasm.
const _formatosZxing = {
  'code128': ['Code128'],
  'code39': ['Code39'],
  'code93': ['Code93'],
  'codabar': ['Codabar'],
  'ean8': ['EAN8'],
  'ean13': ['EAN13'],
  'upca': ['UPCA'],
  'upce': ['UPCE'],
  'itf': ['ITF', 'ITF14'],
  'qr': ['QRCode'],
  'datamatrix': ['DataMatrix'],
  'pdf417': ['PDF417'],
  'aztec': ['Aztec'],
};

String? _formatoDesdeZxing(String nombre) {
  for (final MapEntry(:key, :value) in _formatosZxing.entries) {
    if (value.any(nombre.startsWith)) return key;
  }
  return null;
}

@JS('ZXingWASM')
external _ZXing? get _zxing;

extension type _ZXing(JSObject _) implements JSObject {
  external JSPromise<JSArray<_Resultado>> readBarcodes(JSAny imagen, _Opciones opciones);
}

extension type _Opciones._(JSObject _) implements JSObject {
  external factory _Opciones({
    JSArray<JSString> formats,
    bool tryHarder,
    bool tryRotate,
    bool tryInvert,
    bool tryDownscale,
  });
}

extension type _Resultado(JSObject _) implements JSObject {
  external String? get text;
  external String get format;
  external bool get isValid;
}

Future<void>? _cargando;

Future<void> _cargarZxing() {
  if (_zxing != null) return Future.value();
  return _cargando ??= () {
    final listo = Completer<void>();
    final script = web.HTMLScriptElement()
      ..src = _urlZxing
      ..crossOrigin = 'anonymous'
      ..async = true;
    script.onload = ((web.Event _) => listo.complete()).toJS;
    script.onerror = ((web.Event _) {
      _cargando = null;
      listo.completeError(
        StateError('No se pudo cargar el lector de códigos. Revisa la conexión a internet.'),
      );
    }).toJS;
    web.document.head!.append(script);
    return listo.future.timeout(const Duration(seconds: 30));
  }();
}

/// Busca códigos de barras en una foto. Devuelve los encontrados (puede haber
/// varios en una misma etiqueta) con su formato de la base de datos.
Future<List<({String contenido, String? formato})>> leerCodigosDeFoto(
  XFile foto, {
  List<String>? formatos,
}) async {
  await _cargarZxing();
  final zxing = _zxing!;
  final bytes = await foto.readAsBytes();
  final imagen = web.Blob(
    [bytes.toJS].toJS,
    web.BlobPropertyBag(type: foto.mimeType ?? 'image/jpeg'),
  );
  final nombres = [for (final f in formatos ?? _formatosZxing.keys) ...?_formatosZxing[f]];
  final resultados = await zxing
      .readBarcodes(
        imagen,
        _Opciones(
          formats: [for (final n in nombres) n.toJS].toJS,
          tryHarder: true,
          tryRotate: true,
          tryInvert: true,
          tryDownscale: true,
        ),
      )
      .toDart;
  return [
    for (final r in resultados.toDart)
      if (r.isValid && (r.text?.trim().isNotEmpty ?? false))
        (contenido: r.text!.trim(), formato: _formatoDesdeZxing(r.format)),
  ];
}
