import 'dart:async';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import '../core/codigos.dart';
import '../core/formato.dart';
import '../core/plataforma/plataforma.dart';
import 'responsive.dart';
import 'ui.dart';

/// Resultado de leer un código: contenido y formato (null si se escribió a mano
/// o el escáner no lo identifica).
class LecturaCodigo {
  const LecturaCodigo(this.contenido, this.formato);

  final String contenido;
  final String? formato;

  String get nombreFormato => formato == null ? 'Desconocido' : formatosCodigo[formato] ?? formato!;
}

/// Abre el escáner, lee un único código y lo devuelve: a pantalla completa en
/// el móvil y en una ventana centrada en tablet y ordenador.
/// `formatos` limita los formatos buscados (códigos de la BD); null = todos.
Future<LecturaCodigo?> leerCodigo(
  BuildContext context, {
  String titulo = 'Escanear código',
  List<String>? formatos,
}) {
  final pantalla = _PantallaLecturaUnica(titulo: titulo, formatos: formatos);
  if (context.esPantallaMovil) {
    return Navigator.of(context)
        .push<LecturaCodigo>(MaterialPageRoute(fullscreenDialog: true, builder: (_) => pantalla));
  }
  return showDialog<LecturaCodigo>(
    context: context,
    builder: (_) => Dialog(
      clipBehavior: Clip.antiAlias,
      child: SizedBox(width: 720, height: 600, child: pantalla),
    ),
  );
}

class _PantallaLecturaUnica extends StatefulWidget {
  const _PantallaLecturaUnica({required this.titulo, this.formatos});

  final String titulo;
  final List<String>? formatos;

  @override
  State<_PantallaLecturaUnica> createState() => _PantallaLecturaUnicaState();
}

class _PantallaLecturaUnicaState extends State<_PantallaLecturaUnica> {
  bool _terminado = false;

  void _devolver(LecturaCodigo lectura) {
    if (_terminado) return;
    _terminado = true;
    vibrar();
    Navigator.of(context).pop(lectura);
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      appBar: AppBar(
        title: Text(widget.titulo),
        backgroundColor: Colors.black,
        foregroundColor: Colors.white,
      ),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: VistaEscaner(formatos: widget.formatos, alLeer: _devolver),
            ),
            LeerDeFoto(formatos: widget.formatos, alLeer: _devolver),
            EntradaManual(alEnviar: (texto) => _devolver(LecturaCodigo(texto, null))),
          ],
        ),
      ),
    );
  }
}

/// Cámara con recuadro de lectura, linterna y cambio de cámara. Lee en
/// continuo y llama a `alLeer` con cada etiqueta nueva.
///
/// La cámara ve la misma etiqueta muchas veces por segundo: mientras siga a la
/// vista no se vuelve a leer. Solo cuenta otra vez si deja de verse durante
/// `pausaMismoCodigo` o si entre medias se lee otra etiqueta. Así no salta el
/// aviso de duplicado por dejar la cámara quieta sobre un bulto.
/// Decide si una lectura de la cámara es una etiqueta nueva o la misma que
/// sigue a la vista. La cámara ve la etiqueta muchas veces por segundo; solo
/// vuelve a contar si deja de verse durante `pausa` o si se lee otra antes.
class FiltroLecturas {
  FiltroLecturas({this.pausa = const Duration(seconds: 3)});

  final Duration pausa;
  String? _ultimo;
  DateTime _ultimoVisto = DateTime(2000);

  bool esNueva(String valor, DateTime ahora) {
    if (valor == _ultimo) {
      final sigueALaVista = ahora.difference(_ultimoVisto) < pausa;
      _ultimoVisto = ahora;
      if (sigueALaVista) return false;
    }
    _ultimo = valor;
    _ultimoVisto = ahora;
    return true;
  }
}

class VistaEscaner extends StatefulWidget {
  const VistaEscaner({
    super.key,
    required this.alLeer,
    this.formatos,
    this.pausaMismoCodigo = const Duration(seconds: 3),
    this.aceptar,
  });

  final void Function(LecturaCodigo lectura) alLeer;
  final List<String>? formatos;
  final Duration pausaMismoCodigo;

  /// Filtro de códigos válidos (p. ej. las reglas de los clientes). Las
  /// etiquetas suelen llevar varios códigos de barras: los que no valen se
  /// ignoran y el lector sigue buscando el del bulto, sin dar error.
  final bool Function(String valor)? aceptar;

  @override
  State<VistaEscaner> createState() => _VistaEscanerState();
}

class _VistaEscanerState extends State<VistaEscaner> {
  late final MobileScannerController _controlador = MobileScannerController(
    detectionSpeed: DetectionSpeed.normal,
    formats: [for (final f in widget.formatos ?? formatosEscaner.keys) ?formatosEscaner[f]],
    // Resolución alta: los códigos lineales largos (Code 39, 128) necesitan
    // muchos píxeles para distinguir barras finas.
    cameraResolution: const Size(1920, 1080),
  );

  late final _filtro = FiltroLecturas(pausa: widget.pausaMismoCodigo);
  bool _destello = false;
  Timer? _temporizadorDestello;

  /// La cámara está viendo un código que no es el del bulto (aviso temporal).
  bool _otroCodigo = false;
  String _otroValor = '';
  Timer? _temporizadorOtro;

  void _avisarOtroCodigo(String valor) {
    final texto = valor.length > 24 ? '${valor.substring(0, 24)}…' : valor;
    _temporizadorOtro?.cancel();
    _temporizadorOtro = Timer(const Duration(seconds: 2), () {
      if (mounted) setState(() => _otroCodigo = false);
    });
    if (!_otroCodigo || texto != _otroValor) {
      setState(() {
        _otroCodigo = true;
        _otroValor = texto;
      });
    }
  }

  @override
  void dispose() {
    _temporizadorDestello?.cancel();
    _temporizadorOtro?.cancel();
    _controlador.dispose();
    super.dispose();
  }

  void _alDetectar(BarcodeCapture captura) {
    for (final codigo in captura.barcodes) {
      final valor = codigo.rawValue?.trim();
      if (valor == null || valor.isEmpty) continue;
      if (widget.aceptar case final aceptar? when !aceptar(valor)) {
        _avisarOtroCodigo(valor);
        continue;
      }

      // La misma etiqueta que sigue delante de la cámara no se repite
      if (!_filtro.esNueva(valor, DateTime.now())) return;

      setState(() => _destello = true);
      _temporizadorDestello?.cancel();
      _temporizadorDestello = Timer(const Duration(milliseconds: 350), () {
        if (mounted) setState(() => _destello = false);
      });

      widget.alLeer(LecturaCodigo(valor, formatoDesdeEscaner(codigo.format)));
      return;
    }
  }

  @override
  Widget build(BuildContext context) {
    if (!contextoSeguro) {
      return const _MensajeCamara(
        icono: Icons.lock_open,
        texto:
            'El navegador no permite usar la cámara en esta dirección. '
            'Abre la app con https:// (o desde localhost).',
      );
    }

    // En el móvil girado la cámara del navegador deja de funcionar: se apaga
    // (sin MobileScanner en pantalla la cámara se detiene) hasta volver a vertical.
    if (context.esTelefonoEnHorizontal) {
      return const _MensajeCamara(
        icono: Icons.screen_rotation,
        texto: 'Pon el móvil en vertical para escanear.\nEl lector se activará solo.',
      );
    }

    return Stack(
      fit: StackFit.expand,
      children: [
        MobileScanner(
          controller: _controlador,
          fit: BoxFit.cover,
          onDetect: _alDetectar,
          errorBuilder: (context, error) => _ErrorCamara(error),
          placeholderBuilder: (context) => const _MensajeCamara(
            icono: Icons.photo_camera_outlined,
            texto: 'Abriendo la cámara…\nSi el navegador lo pide, permite el acceso.',
          ),
        ),
        IgnorePointer(
          child: CustomPaint(painter: _MarcoLectura(destello: _destello)),
        ),
        Positioned(
          top: 16,
          left: 16,
          right: 16,
          child: Text(
            _otroCodigo
                ? 'Leído «$_otroValor»: no es el código del bulto. Apunta al código del ID'
                : 'Coloca el código completo dentro del recuadro o en horizontal',
            textAlign: TextAlign.center,
            style: const TextStyle(
              color: Colors.white,
              fontSize: 15,
              shadows: [Shadow(blurRadius: 4)],
            ),
          ),
        ),
        Positioned(left: 8, right: 8, bottom: 8, child: _Controles(controlador: _controlador)),
      ],
    );
  }
}

/// Oscurece todo menos un recuadro horizontal (para códigos lineales).
class _MarcoLectura extends CustomPainter {
  const _MarcoLectura({required this.destello});

  final bool destello;

  static Rect recuadro(Size tamano) {
    final ancho = tamano.width * 0.9;
    final alto = (tamano.height * 0.3).clamp(120.0, 260.0);
    return Rect.fromCenter(center: tamano.center(Offset.zero), width: ancho, height: alto);
  }

  @override
  void paint(Canvas canvas, Size size) {
    final hueco = RRect.fromRectAndRadius(recuadro(size), const Radius.circular(12));
    final mascara = Path()
      ..addRect(Offset.zero & size)
      ..addRRect(hueco)
      ..fillType = PathFillType.evenOdd;
    canvas.drawPath(mascara, Paint()..color = Colors.black54);
    canvas.drawRRect(
      hueco,
      Paint()
        ..style = PaintingStyle.stroke
        ..strokeWidth = destello ? 6 : 3
        ..color = destello ? Colors.greenAccent : Colors.white,
    );
  }

  @override
  bool shouldRepaint(_MarcoLectura anterior) => anterior.destello != destello;
}

class _Controles extends StatelessWidget {
  const _Controles({required this.controlador});

  final MobileScannerController controlador;

  @override
  Widget build(BuildContext context) {
    return ValueListenableBuilder(
      valueListenable: controlador,
      builder: (context, estado, _) {
        if (!estado.isRunning) return const SizedBox.shrink();
        final linterna = estado.torchState;
        return Row(
          children: [
            if (linterna != TorchState.unavailable)
              IconButton.filledTonal(
                tooltip: 'Linterna',
                icon: Icon(linterna == TorchState.on ? Icons.flash_on : Icons.flash_off),
                onPressed: controlador.toggleTorch,
              ),
            // Sin zoom: en el navegador del móvil no funcionaba
            const Spacer(),
            if ((estado.availableCameras ?? 2) > 1)
              IconButton.filledTonal(
                tooltip: 'Cambiar de cámara',
                icon: const Icon(Icons.cameraswitch_outlined),
                onPressed: controlador.switchCamera,
              ),
          ],
        );
      },
    );
  }
}

/// Botones para leer el código desde una foto: la cámara del móvil enfoca y
/// usa toda su resolución, así que lee códigos que en vídeo cuestan.
/// Hace (o elige) una foto, busca los códigos de barras y devuelve el del
/// bulto. Con `aceptar` se descartan los códigos que no son el del bulto (la
/// etiqueta suele llevar varios); si quedan varios, se pregunta cuál.
/// `alAnalizar` avisa de cuándo empieza y termina el análisis (para la rueda).
Future<LecturaCodigo?> leerCodigoDeFoto(
  BuildContext context, {
  ImageSource origen = ImageSource.camera,
  List<String>? formatos,
  bool Function(String valor)? aceptar,
  void Function(bool analizando)? alAnalizar,
}) async {
  final mensajero = ScaffoldMessenger.of(context);
  void avisar(String texto) => mensajero
    ..hideCurrentSnackBar()
    ..showSnackBar(SnackBar(content: Text(texto), behavior: SnackBarBehavior.floating));

  final XFile? foto;
  try {
    foto = await ImagePicker().pickImage(source: origen, maxWidth: 2400, imageQuality: 95);
  } catch (_) {
    avisar('No se pudo abrir la cámara o la galería.');
    return null;
  }
  if (foto == null || !context.mounted) return null;

  alAnalizar?.call(true);
  try {
    var codigos = await leerCodigosDeFoto(foto, formatos: formatos);
    if (!context.mounted) return null;
    if (aceptar != null) {
      final validos = [
        for (final c in codigos)
          if (aceptar(c.contenido)) c,
      ];
      if (codigos.isNotEmpty && validos.isEmpty) {
        vibrar(larga: true);
        avisar(
          'La foto tiene ${codigos.length == 1 ? 'un código' : 'códigos'}, pero ninguno es el del '
          'bulto (${codigos.first.contenido}). Haz la foto al código de barras del ID.',
        );
        return null;
      }
      codigos = validos;
    }
    if (codigos.isEmpty) {
      vibrar(larga: true);
      avisar(
        'No se encontró ningún código en la foto. Haz la foto más cerca, '
        'enfocada y con el código entero.',
      );
      return null;
    }
    final elegido = codigos.length == 1 ? codigos.first : await _elegirCodigo(context, codigos);
    return elegido == null ? null : LecturaCodigo(elegido.contenido, elegido.formato);
  } catch (e) {
    avisar(e is StateError ? e.message : 'No se pudo analizar la foto.');
    return null;
  } finally {
    alAnalizar?.call(false);
  }
}

/// Si la foto tiene varios códigos (p. ej. una etiqueta con dos), se elige uno.
Future<({String contenido, String? formato})?> _elegirCodigo(
  BuildContext context,
  List<({String contenido, String? formato})> codigos,
) => mostrarPanel(
  context,
  builder: (hoja) => SafeArea(
    child: ListView(
      shrinkWrap: true,
      children: [
        const ListTile(title: Text('La foto tiene varios códigos. ¿Cuál es el del bulto?')),
        for (final c in codigos)
          ListTile(
            leading: const Icon(Icons.qr_code_2),
            title: Text(c.contenido),
            subtitle: Text(
              c.formato == null ? 'Formato desconocido' : formatosCodigo[c.formato] ?? c.formato!,
            ),
            onTap: () => Navigator.pop(hoja, c),
          ),
      ],
    ),
  ),
);

class LeerDeFoto extends StatefulWidget {
  const LeerDeFoto({super.key, required this.alLeer, this.formatos});

  final void Function(LecturaCodigo lectura) alLeer;
  final List<String>? formatos;

  @override
  State<LeerDeFoto> createState() => _LeerDeFotoState();
}

class _LeerDeFotoState extends State<LeerDeFoto> {
  bool _analizando = false;

  Future<void> _leer(ImageSource origen) async {
    final lectura = await leerCodigoDeFoto(
      context,
      origen: origen,
      formatos: widget.formatos,
      alAnalizar: (v) {
        if (mounted) setState(() => _analizando = v);
      },
    );
    if (lectura != null) widget.alLeer(lectura);
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 12, 12, 0),
        child: _analizando
            ? const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  SizedBox.square(dimension: 20, child: CircularProgressIndicator(strokeWidth: 2)),
                  SizedBox(width: 12),
                  Text('Analizando la foto…'),
                ],
              )
            : Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: () => _leer(ImageSource.camera),
                      icon: const Icon(Icons.photo_camera_outlined),
                      label: const Text('Hacer foto'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: OutlinedButton.icon(
                      onPressed: () => _leer(ImageSource.gallery),
                      icon: const Icon(Icons.photo_library_outlined),
                      label: const Text('Elegir imagen'),
                    ),
                  ),
                ],
              ),
      ),
    );
  }
}

/// Campo para escribir el código a mano o con un lector de pistola (que
/// funciona como un teclado: escribe el código y pulsa Intro).
class EntradaManual extends StatefulWidget {
  const EntradaManual({
    super.key,
    required this.alEnviar,
    this.alLeerFoto,
    this.alFotoEntrega,
    this.subiendoFoto = false,
    this.formatos,
    this.aceptar,
  });

  /// Se muestra la animación de carga hasta que termina (si devuelve un Future).
  final FutureOr<void> Function(String codigo) alEnviar;

  /// Si se da, aparece un botón de cámara para leer el código desde una foto
  /// (la foto enfoca mejor que el vídeo: lee etiquetas que en vivo cuestan).
  final void Function(LecturaCodigo lectura)? alLeerFoto;

  /// Si se da (entrega en tienda), el botón de cámara abre un menú para elegir
  /// entre leer el código desde una foto o hacer la foto de entrega.
  final VoidCallback? alFotoEntrega;

  /// Se está subiendo la foto de entrega: el botón de cámara muestra la rueda.
  final bool subiendoFoto;
  final List<String>? formatos;
  final bool Function(String valor)? aceptar;

  @override
  State<EntradaManual> createState() => _EntradaManualState();
}

class _EntradaManualState extends State<EntradaManual> {
  final _texto = TextEditingController();
  final _foco = FocusNode();
  bool _analizando = false;
  bool _enviando = false;

  @override
  void initState() {
    super.initState();
    // El botón de enviar solo se activa con algo escrito
    _texto.addListener(() => setState(() {}));
  }

  Future<void> _foto() async {
    final lectura = await leerCodigoDeFoto(
      context,
      formatos: widget.formatos,
      aceptar: widget.aceptar,
      alAnalizar: (v) {
        if (mounted) setState(() => _analizando = v);
      },
    );
    if (lectura != null) widget.alLeerFoto!(lectura);
  }

  @override
  void dispose() {
    _texto.dispose();
    _foco.dispose();
    super.dispose();
  }

  Future<void> _enviar() async {
    final valor = _texto.text.trim();
    if (valor.isEmpty || _enviando) return;
    _texto.clear();
    // Mantener el foco: con un lector de pistola se escanea un bulto tras otro
    _foco.requestFocus();
    // La animación dura lo que tarda en procesarse, ni más ni menos
    setState(() => _enviando = true);
    try {
      await widget.alEnviar(valor);
    } finally {
      if (mounted) setState(() => _enviando = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Material(
      color: Theme.of(context).colorScheme.surface,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Row(
          children: [
            if (widget.alLeerFoto != null) ...[
              if (_analizando || widget.subiendoFoto)
                const SizedBox.square(
                  dimension: 40,
                  child: Padding(
                    padding: EdgeInsets.all(10),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  ),
                )
              else if (widget.alFotoEntrega == null)
                IconButton.filledTonal(
                  tooltip: 'Leer desde foto',
                  onPressed: _foto,
                  icon: const Icon(Icons.add_a_photo_outlined),
                )
              else
                MenuAnchor(
                  menuChildren: [
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.qr_code_scanner),
                      onPressed: _foto,
                      child: const Text('Leer código desde foto'),
                    ),
                    MenuItemButton(
                      leadingIcon: const Icon(Icons.photo_camera_outlined),
                      onPressed: widget.alFotoEntrega,
                      child: const Text('Foto de entrega'),
                    ),
                  ],
                  builder: (context, menu, _) => IconButton.filledTonal(
                    tooltip: 'Fotos',
                    onPressed: () => menu.isOpen ? menu.close() : menu.open(),
                    icon: const Icon(Icons.add_a_photo_outlined),
                  ),
                ),
              const SizedBox(width: 8),
            ],
            Expanded(
              child: TextField(
                controller: _texto,
                focusNode: _foco,
                decoration: const InputDecoration(
                  hintText: 'O escribe el código',
                  prefixIcon: Icon(Icons.keyboard_outlined),
                  isDense: true,
                ),
                textInputAction: TextInputAction.done,
                // Sin esto, Intro quita el foco y el siguiente escaneo se pierde
                onEditingComplete: () {},
                onSubmitted: (_) => _enviar(),
              ),
            ),
            const SizedBox(width: 8),
            _enviando
                ? const SizedBox.square(
                    dimension: 40,
                    child: Padding(
                      padding: EdgeInsets.all(10),
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                  )
                : IconButton.filled(
                    tooltip: 'Enviar código',
                    onPressed: _texto.text.trim().isEmpty ? null : _enviar,
                    icon: const Icon(Icons.send),
                  ),
          ],
        ),
      ),
    );
  }
}

class _ErrorCamara extends StatelessWidget {
  const _ErrorCamara(this.error);

  final MobileScannerException error;

  @override
  Widget build(BuildContext context) {
    final texto = switch (error.errorCode) {
      MobileScannerErrorCode.permissionDenied =>
        'No hay permiso para usar la cámara.\nActívalo en los ajustes del navegador '
            '(icono del candado junto a la dirección) y vuelve a abrir el escáner.',
      MobileScannerErrorCode.unsupported =>
        'Este dispositivo o navegador no permite usar la cámara.',
      _ => 'No se pudo abrir la cámara.',
    };
    final detalle = error.errorDetails?.message;
    return _MensajeCamara(
      icono: Icons.no_photography_outlined,
      texto: detalle == null ? texto : '$texto\n\nDetalle: $detalle',
    );
  }
}

class _MensajeCamara extends StatelessWidget {
  const _MensajeCamara({required this.icono, required this.texto});

  final IconData icono;
  final String texto;

  @override
  Widget build(BuildContext context) => ColoredBox(
    color: Colors.black,
    child: Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(icono, color: Colors.white70, size: 40),
            const SizedBox(height: 12),
            Text(
              texto,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white),
            ),
          ],
        ),
      ),
    ),
  );
}
