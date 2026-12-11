import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();

  await Supabase.initialize(
    url: 'https://gppnycatprwqkjyfwwfh.supabase.co',
    anonKey: 'sb_publishable_4dPhVK_PLkB4rHoCsd7TDg_2PyVIM2b',
  );

  runApp(const InventarioRutaApp());
}

class InventarioRutaApp extends StatelessWidget {
  const InventarioRutaApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Inventario Móvil',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const HomeInventarioPage(),
    );
  }
}

class HomeInventarioPage extends StatefulWidget {
  const HomeInventarioPage({super.key});

  @override
  State<HomeInventarioPage> createState() => _HomeInventarioPageState();
}

class _HomeInventarioPageState extends State<HomeInventarioPage> {
  final _supabase = Supabase.instance.client;
  final _picker = ImagePicker();
  final _busquedaController = TextEditingController();

  static const String _bucketName = 'evidencias_inventario';
  static const String _prefsResponsablesKey = 'lista_responsables_inventario';
  static const String _prefsUnidadesKey = 'lista_unidades_inventario';
  static const String _prefsCatalogoCacheKey = 'cache_catalogo_inventario';
  static const String _prefsMovimientosCacheKey = 'cache_movimientos_inventario';
  static const String _prefsPendientesKey = 'cola_pendientes_inventario';

  int _indiceTab = 0;
  bool _cargando = true;
  bool _sincronizando = false;
  bool _modoOffline = false;
  String? _error;
  String _filtroTexto = '';

  var _catalogo = [];
  var _movimientos = [];
  var _pendientesSync = [];

  List<String> _responsables = ['Jaiver'];
  List<String> _unidades = [
    'und',
    'litros',
    'tambor',
    'cuña',
    'kg',
    'pieza',
  ];

  @override
  void initState() {
    super.initState();
    _inicializar();
    _busquedaController.addListener(() {
      setState(() {
        _filtroTexto = _busquedaController.text.trim().toLowerCase();
      });
    });
  }

  @override
  void dispose() {
    _busquedaController.dispose();
    super.dispose();
  }

  Future<void> _inicializar() async {
    await _cargarPreferenciasLocales();
    await _cargarPendientes();
    await _cargarTodo();
  }

  Future<void> _cargarPreferenciasLocales() async {
    final prefs = await SharedPreferences.getInstance();
    final guardadosResp = prefs.getStringList(_prefsResponsablesKey);
    final guardadasUnd = prefs.getStringList(_prefsUnidadesKey);

    if (!mounted) return;
    setState(() {
      if (guardadosResp != null && guardadosResp.isNotEmpty) {
        _responsables = List<String>.from(guardadosResp);
      }
      if (guardadasUnd != null && guardadasUnd.isNotEmpty) {
        for (final u in guardadasUnd) {
          if (!_unidades.contains(u)) {
            _unidades.add(u);
          }
        }
      }
    });
  }

  Future<void> _guardarResponsables() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsResponsablesKey, _responsables);
  }

  Future<void> _guardarUnidades() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setStringList(_prefsUnidadesKey, _unidades);
  }

  Future<void> _guardarCacheLocal({
    required var catalogo,
    required var movimientos,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsCatalogoCacheKey, jsonEncode(catalogo));
    await prefs.setString(_prefsMovimientosCacheKey, jsonEncode(movimientos));
  }

  Future<List> _leerListaCache(String clave) async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(clave);
    if (raw == null || raw.isEmpty) return [];
    final decoded = jsonDecode(raw) as List;
    return decoded.map((e) => Map<String, dynamic>.from(e as Map)).toList();
  }

  Future<void> _guardarPendientes() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_prefsPendientesKey, jsonEncode(_pendientesSync));
  }

  Future<void> _cargarPendientes() async {
    final lista = await _leerListaCache(_prefsPendientesKey);
    if (!mounted) return;
    setState(() {
      _pendientesSync = lista;
    });
  }

  Future<void> _cargarTodo() async {
    setState(() {
      _cargando = true;
      _error = null;
    });

    try {
      if (_pendientesSync.isNotEmpty) {
        await _sincronizarPendientes(silencioso: true, recargarAlFinal: false);
      }

      final resCatalogoRaw = await _supabase
          .from('catalogo_materiales')
          .select()
          .order('material', ascending: true);

      final resMovimientosRaw = await _supabase
          .from('movimientos_inventario')
          .select()
          .order('id', ascending: false)
          .limit(50);

      final catalogoOnline = List.from(resCatalogoRaw);
      final movimientosOnline = List.from(resMovimientosRaw);

      await _guardarCacheLocal(
        catalogo: catalogoOnline,
        movimientos: movimientosOnline,
      );

      if (!mounted) return;
      setState(() {
        _catalogo = catalogoOnline;
        _movimientos = movimientosOnline;
        _modoOffline = false;
        _cargando = false;
      });
    } catch (e) {
      final cacheCat = await _leerListaCache(_prefsCatalogoCacheKey);
      final cacheMov = await _leerListaCache(_prefsMovimientosCacheKey);

      if (!mounted) return;
      setState(() {
        _catalogo = cacheCat;
        _movimientos = cacheMov;
        _modoOffline = true;
        _cargando = false;
        if (cacheCat.isEmpty && cacheMov.isEmpty && _pendientesSync.isEmpty) {
          _error = 'Sin conexión y sin datos guardados en el teléfono: $e';
        }
      });
    }
  }

  Future<String?> _subirImagenStorage({
    required XFile archivo,
    required String carpeta,
  }) async {
    final bytes = await archivo.readAsBytes();
    final partes = archivo.name.split('.');
    final ext = partes.length > 1 ? partes.last.toLowerCase() : 'jpg';
    final nombreArchivo =
        '$carpeta/${DateTime.now().millisecondsSinceEpoch}.$ext';

    await _supabase.storage.from(_bucketName).uploadBinary(
          nombreArchivo,
          bytes,
          fileOptions: FileOptions(
            upsert: true,
            contentType: ext == 'png' ? 'image/png' : 'image/jpeg',
          ),
        );

    return _supabase.storage.from(_bucketName).getPublicUrl(nombreArchivo);
  }

  Future<void> _encolarMovimientoOffline({
    required String material,
    required String tipo,
    required double cantidad,
    required String unidad,
    String? rutaDestino,
    String? responsable,
    String? observacion,
    String? fotoRegistroPath,
    String? fotoMaterialPath,
    String? imagenMaterialActual,
  }) async {
    final pendiente = <String, dynamic>{
      'id_local': DateTime.now().millisecondsSinceEpoch.toString(),
      'creado_en': DateTime.now().toIso8601String(),
      'material': material,
      'tipo': tipo,
      'cantidad': cantidad,
      'unidad': unidad,
      'ruta_destino': rutaDestino,
      'responsable': responsable,
      'observacion': observacion,
      'foto_registro_path': fotoRegistroPath,
      'foto_material_path': fotoMaterialPath,
      'imagen_material_actual': imagenMaterialActual,
    };

    setState(() {
      _pendientesSync.add(pendiente);
      _modoOffline = true;
      _cargando = false;
      _error = null;
    });
    await _guardarPendientes();
  }

  Future<void> _sincronizarPendientes({
    bool silencioso = false,
    bool recargarAlFinal = true,
  }) async {
    if (_sincronizando || _pendientesSync.isEmpty) return;

    setState(() => _sincronizando = true);
    final restantes = [];
    var enviados = 0;

    for (final item in List.from(_pendientesSync)) {
      try {
        String? urlRegistro;
        final rutaFotoReg = item['foto_registro_path']?.toString();
        if (rutaFotoReg != null && rutaFotoReg.isNotEmpty) {
          final file = File(rutaFotoReg);
          if (await file.exists()) {
            urlRegistro = await _subirImagenStorage(
              archivo: XFile(rutaFotoReg),
              carpeta: 'movimientos',
            );
          }
        }

        String? urlMaterial = item['imagen_material_actual']?.toString();
        final rutaFotoMat = item['foto_material_path']?.toString();
        if (rutaFotoMat != null && rutaFotoMat.isNotEmpty) {
          final file = File(rutaFotoMat);
          if (await file.exists()) {
            urlMaterial = await _subirImagenStorage(
              archivo: XFile(rutaFotoMat),
              carpeta: 'materiales',
            );
          }
        }

        await _supabase.from('movimientos_inventario').insert({
          'material': item['material'],
          'tipo': item['tipo'],
          'cantidad': item['cantidad'],
          'unidad': item['unidad'],
          'ruta_destino': item['ruta_destino'],
          'responsable': item['responsable'],
          'observacion': item['observacion'],
          'imagen_url': urlRegistro,
        });

        final materialNombre = item['material']?.toString() ?? '';
        if (materialNombre.isNotEmpty &&
            urlMaterial != null &&
            urlMaterial.isNotEmpty) {
          await _supabase
              .from('catalogo_materiales')
              .update({'imagen_url': urlMaterial})
              .eq('material', materialNombre);
        }

        enviados++;
      } catch (_) {
        restantes.add(item);
      }
    }

    if (!mounted) return;
    setState(() {
      _pendientesSync = restantes;
      _sincronizando = false;
      if (restantes.isEmpty) {
        _modoOffline = false;
      }
    });
    await _guardarPendientes();

    if (enviados > 0 && recargarAlFinal) {
      await _cargarTodo();
    }

    if (!silencioso && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            restantes.isEmpty
                ? 'Sincronización completa ($enviados enviados).'
                : 'Enviados: $enviados. Pendientes sin conexión: ${restantes.length}.',
          ),
        ),
      );
    }
  }

  Future<void> _editarImagenMaterial({
    required String material,
    String? imagenActual,
  }) async {
    final seleccion = await _picker.pickImage(
      source: ImageSource.gallery,
      imageQuality: 80,
    );
    if (seleccion == null) return;

    try {
      final url = await _subirImagenStorage(
        archivo: seleccion,
        carpeta: 'materiales',
      );
      if (url == null) return;

      await _supabase
          .from('catalogo_materiales')
          .update({
            'imagen_url': url,
            'actualizado_en': DateTime.now().toIso8601String(),
          })
          .eq('material', material);

      await _cargarTodo();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Imagen actualizada para "$material".')),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Sin conexión para actualizar imagen del catálogo: $e',
            ),
          ),
        );
      }
    }
  }

  void _verImagenAmpliada(String titulo, String url) {
    final esLocal = !url.startsWith('http://') && !url.startsWith('https://');
    showDialog(
      context: context,
      builder: (ctx) {
        return Dialog(
          child: Padding(
            padding: const EdgeInsets.all(12),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                Text(
                  titulo,
                  style: const TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 10),
                ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 420),
                  child: esLocal
                      ? Image.file(
                          File(url),
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('No se pudo cargar la imagen local.'),
                          ),
                        )
                      : Image.network(
                          url,
                          fit: BoxFit.contain,
                          errorBuilder: (_, __, ___) => const Padding(
                            padding: EdgeInsets.all(24),
                            child: Text('No se pudo cargar la imagen.'),
                          ),
                        ),
                ),
                const SizedBox(height: 10),
                TextButton(
                  onPressed: () => Navigator.pop(ctx),
                  child: const Text('Cerrar'),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Future<String?> _dialogoTextoSimple({
    required String titulo,
    required String etiquetaCampo,
    String hint = '',
  }) async {
    final ctrl = TextEditingController();
    return showDialog<String>(
      context: context,
      builder: (ctx) {
        return AlertDialog(
          title: Text(titulo),
          content: TextField(
            controller: ctrl,
            autofocus: true,
            decoration: InputDecoration(
              labelText: etiquetaCampo,
              hintText: hint,
              border: const OutlineInputBorder(),
            ),
            onSubmitted: (_) => Navigator.pop(ctx, ctrl.text.trim()),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancelar'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, ctrl.text.trim()),
              child: const Text('Agregar'),
            ),
          ],
        );
      },
    );
  }

  Future<void> _abrirModalMovimiento({
    String? materialInicial,
    String? unidadInicial,
    String? imagenMaterialInicial,
    String tipoInicial = 'SALIDA',
  }) async {
    final materialCtrl = TextEditingController(text: materialInicial ?? '');
    final cantidadCtrl = TextEditingController();
    final rutaCtrl = TextEditingController();
    final observacionCtrl = TextEditingController();

    final unidadesDisponibles = List<String>.from(_unidades);
    if (unidadInicial != null &&
        unidadInicial.trim().isNotEmpty &&
        !unidadesDisponibles.contains(unidadInicial.trim())) {
      unidadesDisponibles.add(unidadInicial.trim());
    }
    var unidadSeleccionada =
        (unidadInicial != null && unidadInicial.trim().isNotEmpty)
            ? unidadInicial.trim()
            : unidadesDisponibles.first;

    final responsablesDisponibles = List<String>.from(_responsables);
    var responsableSeleccionado = responsablesDisponibles.isNotEmpty
        ? responsablesDisponibles.first
        : '';

    var tipo = tipoInicial;
    var guardando = false;
    var imagenMaterialActual = imagenMaterialInicial;
    XFile? fotoRegistro;
    XFile? fotoMaterial;

    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            final textoBuscadorMaterial = materialCtrl.text.trim().toLowerCase();
            final coincidenciasMaterial = _catalogo
                .where((item) {
                  final nombre =
                      (item['material'] ?? '').toString().toLowerCase();
                  final cod = (item['codigo'] ?? '').toString().toLowerCase();
                  if (textoBuscadorMaterial.isEmpty) return true;
                  return nombre.contains(textoBuscadorMaterial) ||
                      cod.contains(textoBuscadorMaterial);
                })
                .take(6)
                .toList();

            Future<void> seleccionarFotoRegistro() async {
              final img = await _picker.pickImage(
                source: ImageSource.gallery,
                imageQuality: 80,
              );
              if (img != null) {
                setModalState(() => fotoRegistro = img);
              }
            }

            Future<void> seleccionarFotoMaterial() async {
              final img = await _picker.pickImage(
                source: ImageSource.gallery,
                imageQuality: 80,
              );
              if (img != null) {
                setModalState(() => fotoMaterial = img);
              }
            }

            Future<void> agregarNuevaUnidad() async {
              final nueva = await _dialogoTextoSimple(
                titulo: 'Nueva unidad de medida',
                etiquetaCampo: 'Unidad (ej. saco, caja, galón, rollo)',
                hint: 'Escribe la unidad',
              );
              if (nueva == null || nueva.isEmpty) return;

              setModalState(() {
                if (!unidadesDisponibles.contains(nueva)) {
                  unidadesDisponibles.add(nueva);
                }
                unidadSeleccionada = nueva;
              });

              if (!_unidades.contains(nueva)) {
                setState(() => _unidades.add(nueva));
                await _guardarUnidades();
              }
            }

            Future<void> agregarResponsable() async {
              final nuevo = await _dialogoTextoSimple(
                titulo: 'Registrar responsable',
                etiquetaCampo: 'Nombre del responsable',
                hint: 'Ej. Carlos Pérez',
              );
              if (nuevo == null || nuevo.isEmpty) return;

              setModalState(() {
                if (!responsablesDisponibles.contains(nuevo)) {
                  responsablesDisponibles.add(nuevo);
                }
                responsableSeleccionado = nuevo;
              });

              setState(() {
                if (!_responsables.contains(nuevo)) {
                  _responsables.add(nuevo);
                }
              });
              await _guardarResponsables();
            }

            Future<void> quitarResponsableActual() async {
              if (responsableSeleccionado.isEmpty) return;
              final aQuitar = responsableSeleccionado;

              setModalState(() {
                responsablesDisponibles.remove(aQuitar);
                responsableSeleccionado = responsablesDisponibles.isNotEmpty
                    ? responsablesDisponibles.first
                    : '';
              });

              setState(() {
                _responsables.remove(aQuitar);
              });
              await _guardarResponsables();
            }

            Future<void> guardar() async {
              final material = materialCtrl.text.trim();
              final cantidad = double.tryParse(
                cantidadCtrl.text.trim().replaceAll(',', '.'),
              );

              if (material.isEmpty || cantidad == null || cantidad <= 0) {
                ScaffoldMessenger.of(context).showSnackBar(
                  const SnackBar(
                    content: Text(
                      'Selecciona o escribe el material y una cantidad mayor a 0.',
                    ),
                  ),
                );
                return;
              }

              final rutaLimpiada =
                  rutaCtrl.text.trim().isEmpty ? null : rutaCtrl.text.trim();
              final respLimpiado = responsableSeleccionado.isEmpty
                  ? null
                  : responsableSeleccionado;
              final obsLimpiada = observacionCtrl.text.trim().isEmpty
                  ? null
                  : observacionCtrl.text.trim();

              setModalState(() => guardando = true);
              try {
                String? urlRegistro;
                if (fotoRegistro != null) {
                  urlRegistro = await _subirImagenStorage(
                    archivo: fotoRegistro!,
                    carpeta: 'movimientos',
                  );
                }

                String? urlMaterial = imagenMaterialActual;
                if (fotoMaterial != null) {
                  urlMaterial = await _subirImagenStorage(
                    archivo: fotoMaterial!,
                    carpeta: 'materiales',
                  );
                }

                await _supabase.from('movimientos_inventario').insert({
                  'material': material,
                  'tipo': tipo,
                  'cantidad': cantidad,
                  'unidad': unidadSeleccionada,
                  'ruta_destino': rutaLimpiada,
                  'responsable': respLimpiado,
                  'observacion': obsLimpiada,
                  'imagen_url': urlRegistro,
                });

                if (urlMaterial != null && urlMaterial.isNotEmpty) {
                  await _supabase
                      .from('catalogo_materiales')
                      .update({'imagen_url': urlMaterial})
                      .eq('material', material);
                }

                if (ctx.mounted) Navigator.pop(ctx);
                await _cargarTodo();

                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text('$tipo registrada para "$material".'),
                    ),
                  );
                }
              } catch (_) {
                await _encolarMovimientoOffline(
                  material: material,
                  tipo: tipo,
                  cantidad: cantidad,
                  unidad: unidadSeleccionada,
                  rutaDestino: rutaLimpiada,
                  responsable: respLimpiado,
                  observacion: obsLimpiada,
                  fotoRegistroPath: fotoRegistro?.path,
                  fotoMaterialPath: fotoMaterial?.path,
                  imagenMaterialActual: imagenMaterialActual,
                );

                if (ctx.mounted) Navigator.pop(ctx);
                if (mounted) {
                  ScaffoldMessenger.of(context).showSnackBar(
                    SnackBar(
                      content: Text(
                        'Sin internet: "$material" guardado en pendientes para sincronizar luego.',
                      ),
                    ),
                  );
                }
              }
            }

            return Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 16,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Nuevo movimiento de inventario',
                      style: TextStyle(
                        fontSize: 18,
                        fontWeight: FontWeight.bold,
                      ),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton(
                      segments: const [
                        ButtonSegment(
                          value: 'ENTRADA',
                          label: Text('ENTRADA (+)'),
                          icon: Icon(Icons.add_circle_outline),
                        ),
                        ButtonSegment(
                          value: 'SALIDA',
                          label: Text('SALIDA (-)'),
                          icon: Icon(Icons.remove_circle_outline),
                        ),
                      ],
                      selected: {tipo},
                      onSelectionChanged: (val) {
                        setModalState(() => tipo = val.first.toString());
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: materialCtrl,
                      onChanged: (_) => setModalState(() {}),
                      decoration: InputDecoration(
                        labelText: 'Buscar o escribir material *',
                        prefixIcon: const Icon(Icons.search),
                        suffixIcon: materialCtrl.text.isNotEmpty
                            ? IconButton(
                                icon: const Icon(Icons.clear),
                                onPressed: () {
                                  materialCtrl.clear();
                                  setModalState(() {});
                                },
                              )
                            : null,
                        border: const OutlineInputBorder(),
                      ),
                    ),
                    if (_catalogo.isNotEmpty &&
                        coincidenciasMaterial.isNotEmpty) ...[
                      const SizedBox(height: 6),
                      Container(
                        constraints: const BoxConstraints(maxHeight: 150),
                        decoration: BoxDecoration(
                          border: Border.all(color: Colors.grey.shade400),
                          borderRadius: BorderRadius.circular(8),
                        ),
                        child: ListView.separated(
                          shrinkWrap: true,
                          itemCount: coincidenciasMaterial.length,
                          separatorBuilder: (_, __) =>
                              const Divider(height: 1),
                          itemBuilder: (_, idx) {
                            final matItem = coincidenciasMaterial[idx];
                            final nombreMat =
                                matItem['material']?.toString() ?? '';
                            final undMat =
                                matItem['unidad']?.toString() ?? 'und';
                            final stockMat =
                                matItem['stock_actual']?.toString() ?? '0';
                            final imgMat =
                                matItem['imagen_url']?.toString() ?? '';

                            return ListTile(
                              dense: true,
                              title: Text(nombreMat),
                              subtitle: Text('Stock: $stockMat $undMat'),
                              trailing: const Icon(
                                Icons.check_circle_outline,
                                size: 18,
                              ),
                              onTap: () {
                                setModalState(() {
                                  materialCtrl.text = nombreMat;
                                  if (undMat.isNotEmpty) {
                                    if (!unidadesDisponibles
                                        .contains(undMat)) {
                                      unidadesDisponibles.add(undMat);
                                    }
                                    unidadSeleccionada = undMat;
                                  }
                                  if (imgMat.isNotEmpty) {
                                    imagenMaterialActual = imgMat;
                                  }
                                });
                              },
                            );
                          },
                        ),
                      ),
                    ],
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          flex: 2,
                          child: TextField(
                            controller: cantidadCtrl,
                            keyboardType: const TextInputType.numberWithOptions(
                              decimal: true,
                            ),
                            decoration: const InputDecoration(
                              labelText: 'Cantidad *',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          flex: 2,
                          child: DropdownButtonFormField(
                            value: unidadSeleccionada,
                            decoration: const InputDecoration(
                              labelText: 'Unidad',
                              border: OutlineInputBorder(),
                            ),
                            items: unidadesDisponibles.map((u) {
                              return DropdownMenuItem(
                                value: u,
                                child: Text(u),
                              );
                            }).toList(),
                            onChanged: (val) {
                              if (val != null) {
                                setModalState(
                                  () => unidadSeleccionada = val.toString(),
                                );
                              }
                            },
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: 'Añadir unidad',
                          icon: const Icon(Icons.add_circle_outline),
                          onPressed: guardando ? null : agregarNuevaUnidad,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: rutaCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Ruta / Destino',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: DropdownButtonFormField(
                            value: responsableSeleccionado.isEmpty
                                ? null
                                : responsableSeleccionado,
                            hint: const Text('Sin responsable'),
                            decoration: const InputDecoration(
                              labelText: 'Responsable',
                              border: OutlineInputBorder(),
                            ),
                            items: responsablesDisponibles.map((r) {
                              return DropdownMenuItem(
                                value: r,
                                child: Text(r),
                              );
                            }).toList(),
                            onChanged: (val) {
                              setModalState(
                                () => responsableSeleccionado =
                                    val?.toString() ?? '',
                              );
                            },
                          ),
                        ),
                        const SizedBox(width: 4),
                        IconButton(
                          tooltip: 'Registrar responsable',
                          icon: const Icon(Icons.person_add_alt_1),
                          onPressed: guardando ? null : agregarResponsable,
                        ),
                        IconButton(
                          tooltip: 'Quitar responsable seleccionado',
                          icon: const Icon(Icons.person_remove_outlined),
                          onPressed: guardando ||
                                  responsableSeleccionado.isEmpty
                              ? null
                              : quitarResponsableActual,
                        ),
                      ],
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: observacionCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Observación',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      onPressed: guardando ? null : seleccionarFotoRegistro,
                      icon: const Icon(Icons.camera_alt_outlined),
                      label: Text(
                        fotoRegistro == null
                            ? 'Foto de registro (ENTRADA / SALIDA)'
                            : 'Foto registro: ${fotoRegistro!.name}',
                      ),
                    ),
                    if (fotoRegistro != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(fotoRegistro!.path),
                          height: 120,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ],
                    const SizedBox(height: 8),
                    OutlinedButton.icon(
                      onPressed: guardando ? null : seleccionarFotoMaterial,
                      icon: const Icon(Icons.image_outlined),
                      label: Text(
                        fotoMaterial == null
                            ? 'Foto del material (catálogo)'
                            : 'Foto material: ${fotoMaterial!.name}',
                      ),
                    ),
                    if (fotoMaterial != null) ...[
                      const SizedBox(height: 8),
                      ClipRRect(
                        borderRadius: BorderRadius.circular(8),
                        child: Image.file(
                          File(fotoMaterial!.path),
                          height: 100,
                          fit: BoxFit.cover,
                        ),
                      ),
                    ],
                    const SizedBox(height: 16),
                    FilledButton.icon(
                      onPressed: guardando ? null : guardar,
                      icon: guardando
                          ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(strokeWidth: 2),
                            )
                          : const Icon(Icons.save),
                      label: Text(
                        guardando ? 'Guardando...' : 'Guardar movimiento',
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
  }

  Widget _bannerEstadoLocal() {
    if (!_modoOffline && _pendientesSync.isEmpty) {
      return const SizedBox.shrink();
    }

    final texto = _pendientesSync.isNotEmpty
        ? 'Pendientes por subir: ${_pendientesSync.length}${_modoOffline ? ' • Sin conexión' : ''}'
        : 'Modo offline: mostrando datos guardados en el teléfono';

    return Container(
      width: double.infinity,
      color: Colors.amber.shade100,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      child: Row(
        children: [
          Icon(
            _pendientesSync.isNotEmpty
                ? Icons.cloud_upload_outlined
                : Icons.wifi_off,
            size: 18,
            color: Colors.amber.shade900,
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              texto,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: Colors.amber.shade900,
              ),
            ),
          ),
          if (_pendientesSync.isNotEmpty)
            TextButton(
              onPressed: _sincronizando
                  ? null
                  : () => _sincronizarPendientes(silencioso: false),
              child: Text(_sincronizando ? 'Subiendo...' : 'Cargar ahora'),
            ),
        ],
      ),
    );
  }

  Widget _buildCatalogoTab() {
    final filtrados = _catalogo.where((item) {
      if (_filtroTexto.isEmpty) return true;
      final mat = (item['material'] ?? '').toString().toLowerCase();
      final cod = (item['codigo'] ?? '').toString().toLowerCase();
      final ruta = (item['ubicacion_defecto'] ?? '').toString().toLowerCase();
      return mat.contains(_filtroTexto) ||
          cod.contains(_filtroTexto) ||
          ruta.contains(_filtroTexto);
    }).toList();

    return Column(
      children: [
        _bannerEstadoLocal(),
        Padding(
          padding: const EdgeInsets.all(12),
          child: TextField(
            controller: _busquedaController,
            decoration: InputDecoration(
              hintText: 'Buscar material, código o ruta...',
              prefixIcon: const Icon(Icons.search),
              suffixIcon: _filtroTexto.isNotEmpty
                  ? IconButton(
                      icon: const Icon(Icons.clear),
                      onPressed: () => _busquedaController.clear(),
                    )
                  : null,
              border: const OutlineInputBorder(),
            ),
          ),
        ),
        Expanded(
          child: filtrados.isEmpty
              ? const Center(
                  child: Text('No hay materiales en el catálogo todavía.'),
                )
              : RefreshIndicator(
                  onRefresh: _cargarTodo,
                  child: ListView.separated(
                    itemCount: filtrados.length,
                    separatorBuilder: (_, __) => const Divider(height: 1),
                    itemBuilder: (context, index) {
                      final item = filtrados[index];
                      final material = item['material']?.toString() ?? '';
                      final unidad = item['unidad']?.toString() ?? 'und';
                      final stock = item['stock_actual']?.toString() ?? '0';
                      final ubicacion =
                          item['ubicacion_defecto']?.toString() ?? '';
                      final imagenUrl = item['imagen_url']?.toString() ?? '';

                      return Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          crossAxisAlignment: CrossAxisAlignment.center,
                          children: [
                            GestureDetector(
                              onTap: () {
                                if (imagenUrl.isNotEmpty) {
                                  _verImagenAmpliada(material, imagenUrl);
                                } else {
                                  _editarImagenMaterial(
                                    material: material,
                                    imagenActual: imagenUrl,
                                  );
                                }
                              },
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(8),
                                child: imagenUrl.isNotEmpty
                                    ? Image.network(
                                        imagenUrl,
                                        width: 48,
                                        height: 48,
                                        fit: BoxFit.cover,
                                        errorBuilder: (_, __, ___) =>
                                            const SizedBox(
                                          width: 48,
                                          height: 48,
                                          child: Icon(
                                            Icons.broken_image_outlined,
                                          ),
                                        ),
                                      )
                                    : Container(
                                        width: 48,
                                        height: 48,
                                        color: Colors.grey.shade200,
                                        child: const Icon(
                                          Icons.add_photo_alternate,
                                        ),
                                      ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisSize: MainAxisSize.min,
                                children: [
                                  Text(
                                    material,
                                    maxLines: 2,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      fontSize: 13.5,
                                      fontWeight: FontWeight.w700,
                                      height: 1.2,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    ubicacion.isNotEmpty
                                        ? '$ubicacion • Toca la foto para ver/editar'
                                        : 'Toca la foto para ver/editar',
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      fontSize: 11.5,
                                      color: Colors.grey.shade600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                            const SizedBox(width: 8),
                            Text(
                              '$stock $unidad',
                              maxLines: 1,
                              softWrap: false,
                              style: const TextStyle(
                                fontSize: 12.5,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              tooltip: 'Ver / cambiar foto',
                              onPressed: () {
                                if (imagenUrl.isNotEmpty) {
                                  _verImagenAmpliada(material, imagenUrl);
                                } else {
                                  _editarImagenMaterial(
                                    material: material,
                                    imagenActual: imagenUrl,
                                  );
                                }
                              },
                              icon: const Icon(Icons.image_outlined, size: 20),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              tooltip: 'Registrar entrada',
                              onPressed: () => _abrirModalMovimiento(
                                materialInicial: material,
                                unidadInicial: unidad,
                                imagenMaterialInicial: imagenUrl,
                                tipoInicial: 'ENTRADA',
                              ),
                              icon: const Icon(
                                Icons.add_circle_outline,
                                size: 22,
                              ),
                            ),
                            const SizedBox(width: 4),
                            IconButton(
                              visualDensity: VisualDensity.compact,
                              padding: EdgeInsets.zero,
                              constraints: const BoxConstraints(),
                              tooltip: 'Registrar salida',
                              onPressed: () => _abrirModalMovimiento(
                                materialInicial: material,
                                unidadInicial: unidad,
                                imagenMaterialInicial: imagenUrl,
                                tipoInicial: 'SALIDA',
                              ),
                              icon: const Icon(
                                Icons.remove_circle_outline,
                                size: 22,
                              ),
                            ),
                          ],
                        ),
                      );
                    },
                  ),
                ),
        ),
      ],
    );
  }

  Widget _buildMovimientosTab() {
    return Column(
      children: [
        _bannerEstadoLocal(),
        Expanded(
          child: (_pendientesSync.isEmpty && _movimientos.isEmpty)
              ? const Center(child: Text('Sin movimientos registrados.'))
              : RefreshIndicator(
                  onRefresh: _cargarTodo,
                  child: ListView(
                    children: [
                      if (_pendientesSync.isNotEmpty) ...[
                        Padding(
                          padding: const EdgeInsets.fromLTRB(12, 12, 12, 6),
                          child: Row(
                            mainAxisAlignment: MainAxisAlignment.spaceBetween,
                            children: [
                              Text(
                                'Pendientes por subir (${_pendientesSync.length})',
                                style: const TextStyle(
                                  fontWeight: FontWeight.bold,
                                  fontSize: 14,
                                ),
                              ),
                              FilledButton.tonalIcon(
                                onPressed: _sincronizando
                                    ? null
                                    : () => _sincronizarPendientes(
                                          silencioso: false,
                                        ),
                                icon: const Icon(Icons.sync, size: 18),
                                label: Text(
                                  _sincronizando ? 'Subiendo...' : 'Subir todo',
                                ),
                              ),
                            ],
                          ),
                        ),
                        ..._pendientesSync.map((pend) {
                          final tipo = pend['tipo']?.toString() ?? '';
                          final esEntrada = tipo == 'ENTRADA';
                          final material = pend['material']?.toString() ?? '';
                          final cantidad = pend['cantidad']?.toString() ?? '0';
                          final unidad = pend['unidad']?.toString() ?? '';
                          final fotoLocal =
                              pend['foto_registro_path']?.toString() ?? '';

                          return ListTile(
                            tileColor: Colors.amber.shade50,
                            leading: fotoLocal.isNotEmpty &&
                                    File(fotoLocal).existsSync()
                                ? GestureDetector(
                                    onTap: () => _verImagenAmpliada(
                                      'Pendiente • $tipo • $material',
                                      fotoLocal,
                                    ),
                                    child: ClipRRect(
                                      borderRadius: BorderRadius.circular(8),
                                      child: Image.file(
                                        File(fotoLocal),
                                        width: 48,
                                        height: 48,
                                        fit: BoxFit.cover,
                                      ),
                                    ),
                                  )
                                : const Icon(
                                    Icons.cloud_queue,
                                    color: Colors.amber,
                                  ),
                            title: Text('$tipo • $material'),
                            subtitle: const Text('Guardado local (sin subir)'),
                            trailing: Text(
                              '${esEntrada ? '+' : '-'}$cantidad $unidad',
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                color: esEntrada
                                    ? Colors.green.shade700
                                    : Colors.red.shade700,
                              ),
                            ),
                          );
                        }),
                        const Divider(thickness: 1.5),
                      ],
                      ..._movimientos.map((mov) {
                        final tipo = mov['tipo']?.toString() ?? '';
                        final esEntrada = tipo == 'ENTRADA';
                        final material = mov['material']?.toString() ?? '';
                        final cantidad = mov['cantidad']?.toString() ?? '0';
                        final unidad = mov['unidad']?.toString() ?? '';
                        final ruta = mov['ruta_destino']?.toString();
                        final resp = mov['responsable']?.toString();
                        final imagenUrl = mov['imagen_url']?.toString() ?? '';

                        final detalles = [
                          if (ruta != null && ruta.isNotEmpty) 'Ruta: $ruta',
                          if (resp != null && resp.isNotEmpty) 'Resp.: $resp',
                        ].join(' • ');

                        return ListTile(
                          leading: imagenUrl.isNotEmpty
                              ? GestureDetector(
                                  onTap: () => _verImagenAmpliada(
                                    '$tipo • $material',
                                    imagenUrl,
                                  ),
                                  child: ClipRRect(
                                    borderRadius: BorderRadius.circular(8),
                                    child: Image.network(
                                      imagenUrl,
                                      width: 48,
                                      height: 48,
                                      fit: BoxFit.cover,
                                      errorBuilder: (_, __, ___) => Icon(
                                        esEntrada
                                            ? Icons.arrow_downward
                                            : Icons.arrow_upward,
                                        color: esEntrada
                                            ? Colors.green
                                            : Colors.red,
                                      ),
                                    ),
                                  ),
                                )
                              : Icon(
                                  esEntrada
                                      ? Icons.arrow_downward
                                      : Icons.arrow_upward,
                                  color: esEntrada ? Colors.green : Colors.red,
                                ),
                          title: Text('$tipo • $material'),
                          subtitle: detalles.isNotEmpty ? Text(detalles) : null,
                          trailing: Text(
                            '${esEntrada ? '+' : '-'}$cantidad $unidad',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              color: esEntrada
                                  ? Colors.green.shade700
                                  : Colors.red.shade700,
                            ),
                          ),
                        );
                      }),
                    ],
                  ),
                ),
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Inventario Móvil'),
        actions: [
          if (_pendientesSync.isNotEmpty)
            TextButton.icon(
              onPressed: _sincronizando
                  ? null
                  : () => _sincronizarPendientes(silencioso: false),
              icon: _sincronizando
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Icon(Icons.cloud_upload_outlined),
              label: Text('${_pendientesSync.length}'),
            ),
          IconButton(
            tooltip: 'Actualizar',
            onPressed: _cargarTodo,
            icon: const Icon(Icons.refresh),
          ),
        ],
      ),
      body: _cargando
          ? const Center(child: CircularProgressIndicator())
          : _error != null
              ? Center(
                  child: Padding(
                    padding: const EdgeInsets.all(16),
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Text(_error!, textAlign: TextAlign.center),
                        const SizedBox(height: 12),
                        FilledButton(
                          onPressed: _cargarTodo,
                          child: const Text('Reintentar'),
                        ),
                      ],
                    ),
                  ),
                )
              : (_indiceTab == 0 ? _buildCatalogoTab() : _buildMovimientosTab()),
      floatingActionButton: FloatingActionButton(
        onPressed: () => _abrirModalMovimiento(),
        child: const Icon(Icons.add),
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _indiceTab,
        onDestinationSelected: (idx) => setState(() => _indiceTab = idx),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.inventory_2_outlined),
            selectedIcon: Icon(Icons.inventory_2),
            label: 'Catálogo',
          ),
          NavigationDestination(
            icon: Icon(Icons.history),
            selectedIcon: Icon(Icons.history),
            label: _pendientesSync.isEmpty
                ? 'Movimientos'
                : 'Movimientos (${_pendientesSync.length})',
          ),
        ],
      ),
    );
  }
}