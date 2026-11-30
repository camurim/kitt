import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter_blue_plus/flutter_blue_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Estado da conexão com o scanner OBD-II Bluetooth (ELM327).
enum ObdConnectionState {
  disconnected,
  connecting,
  connected,
  error;

  String get label => switch (this) {
        ObdConnectionState.disconnected => 'DESCONECTADO',
        ObdConnectionState.connecting => 'CONECTANDO...',
        ObdConnectionState.connected => 'OBD-II ONLINE',
        ObdConnectionState.error => 'ERRO DE LINK',
      };
}

/// Dispositivo Bluetooth pareado/descoberto elegível para link OBD-II.
class ObdBluetoothDevice {
  const ObdBluetoothDevice({
    required this.name,
    required this.address,
    this.type = 'classic',
  });

  final String name;
  final String address;

  /// 'classic', 'ble' ou 'dual'.
  final String type;

  /// Identifica nomes clássicos de adaptadores ELM327 para destaque na lista.
  bool get isLikelyObdAdapter {
    final String upper = name.toUpperCase();
    return upper.contains('OBD') ||
        upper.contains('ELM') ||
        upper.contains('V-LINK') ||
        upper.contains('VLINK') ||
        upper.contains('VEEPEAK') ||
        upper.contains('VGATE') ||
        upper.contains('KONNWEI') ||
        upper.contains('ICAR') ||
        upper.contains('CARISTA');
  }
}

/// Snapshot imutável das leituras reais vindas da ECU via ELM327.
class ObdTelemetrySnapshot {
  const ObdTelemetrySnapshot({
    this.rpm,
    this.speedKmh,
    this.coolantTempC,
    this.engineLoadPct,
    this.batteryVoltage,
    this.dtcCodes = const <String>[],
    this.lastUpdated,
  });

  final int? rpm;
  final int? speedKmh;
  final int? coolantTempC;
  final double? engineLoadPct;
  final double? batteryVoltage;
  final List<String> dtcCodes;
  final DateTime? lastUpdated;

  bool get hasLiveData =>
      rpm != null ||
      speedKmh != null ||
      coolantTempC != null ||
      engineLoadPct != null ||
      batteryVoltage != null;

  ObdTelemetrySnapshot copyWith({
    int? rpm,
    int? speedKmh,
    int? coolantTempC,
    double? engineLoadPct,
    double? batteryVoltage,
    List<String>? dtcCodes,
    DateTime? lastUpdated,
  }) {
    return ObdTelemetrySnapshot(
      rpm: rpm ?? this.rpm,
      speedKmh: speedKmh ?? this.speedKmh,
      coolantTempC: coolantTempC ?? this.coolantTempC,
      engineLoadPct: engineLoadPct ?? this.engineLoadPct,
      batteryVoltage: batteryVoltage ?? this.batteryVoltage,
      dtcCodes: dtcCodes ?? this.dtcCodes,
      lastUpdated: lastUpdated ?? this.lastUpdated,
    );
  }
}

/// Alerta proativo gerado quando um parâmetro da ECU cruza limites críticos.
class ObdAlertEvent {
  const ObdAlertEvent({
    required this.code,
    required this.title,
    required this.detail,
    required this.timestamp,
  });

  /// 'high_temp', 'low_voltage' ou 'high_rpm'.
  final String code;
  final String title;
  final String detail;
  final DateTime timestamp;

  String toGeminiSystemEvent() {
    return '[ALERTA CRÍTICO OBD-II // $title]: $detail '
        'Alerte imediatamente o motorista em voz alta no personagem do KITT com urgência técnica.';
  }
}

/// Relatório estruturado retornado por `run_vehicle_diagnostics()` ou pelo botão HUD.
class ObdDiagnosticReport {
  const ObdDiagnosticReport({
    required this.obdConnected,
    required this.deviceName,
    required this.snapshot,
    required this.dtcCodes,
    required this.fallbackSpeedKmh,
    required this.hasGpsLock,
    required this.timestamp,
  });

  final bool obdConnected;
  final String? deviceName;
  final ObdTelemetrySnapshot snapshot;
  final List<String> dtcCodes;
  final int fallbackSpeedKmh;
  final bool hasGpsLock;
  final DateTime timestamp;

  Map<String, dynamic> toToolResponse() {
    if (!obdConnected) {
      return <String, dynamic>{
        'status': 'obd_disconnected',
        'source': hasGpsLock ? 'gps_fallback' : 'simulated_fallback',
        'speed_kmh': fallbackSpeedKmh,
        'dtc_codes': const <String>[],
        'message':
            'O link físico OBD-II (ELM327) não está conectado no momento. '
            'Operando com telemetria auxiliar via ${hasGpsLock ? "GPS" : "sensores internos"}.',
      };
    }

    return <String, dynamic>{
      'status': 'ok',
      'source': 'obd2_elm327',
      'adapter': deviceName ?? 'ELM327',
      'rpm': snapshot.rpm,
      'speed_kmh': snapshot.speedKmh ?? fallbackSpeedKmh,
      'coolant_temp_c': snapshot.coolantTempC,
      'engine_load_pct': snapshot.engineLoadPct != null
          ? double.parse(snapshot.engineLoadPct!.toStringAsFixed(1))
          : null,
      'battery_voltage_v': snapshot.batteryVoltage != null
          ? double.parse(snapshot.batteryVoltage!.toStringAsFixed(2))
          : null,
      'dtc_count': dtcCodes.length,
      'dtc_codes': dtcCodes,
      'check_engine_status': dtcCodes.isEmpty
          ? 'Nenhuma falha ativa (DTC) registrada na ECU.'
          : 'Códigos de falha detectados: ${dtcCodes.join(", ")}.',
    };
  }
}

/// Parser puro para respostas hexadecimais/ASCII do protocolo ELM327 OBD-II.
class ObdProtocolParser {
  ObdProtocolParser._();

  static List<int>? _extractMode01Bytes(String raw, String pidHex, int count) {
    final String cleaned =
        raw.toUpperCase().replaceAll(RegExp(r'[^0-9A-F]'), '');
    final String marker = '41${pidHex.toUpperCase()}';
    final int idx = cleaned.indexOf(marker);
    if (idx < 0) return null;
    final int start = idx + marker.length;
    if (cleaned.length < start + count * 2) return null;

    final List<int> bytes = <int>[];
    for (int i = 0; i < count; i++) {
      final int? b = int.tryParse(
        cleaned.substring(start + i * 2, start + i * 2 + 2),
        radix: 16,
      );
      if (b == null) return null;
      bytes.add(b);
    }
    return bytes;
  }

  /// PID `010C`: RPM = ((A * 256) + B) / 4.
  static int? parseRpm(String raw) {
    final List<int>? bytes = _extractMode01Bytes(raw, '0C', 2);
    if (bytes == null) return null;
    return ((bytes[0] * 256) + bytes[1]) ~/ 4;
  }

  /// PID `010D`: Velocidade em km/h = A.
  static int? parseSpeedKmh(String raw) {
    final List<int>? bytes = _extractMode01Bytes(raw, '0D', 1);
    if (bytes == null) return null;
    return bytes[0];
  }

  /// PID `0105`: Temperatura do líquido de arrefecimento (°C) = A - 40.
  static int? parseCoolantTempC(String raw) {
    final List<int>? bytes = _extractMode01Bytes(raw, '05', 1);
    if (bytes == null) return null;
    return bytes[0] - 40;
  }

  /// PID `0104`: Carga calculada do motor (%) = (A * 100) / 255.
  static double? parseEngineLoadPct(String raw) {
    final List<int>? bytes = _extractMode01Bytes(raw, '04', 1);
    if (bytes == null) return null;
    return (bytes[0] * 100.0) / 255.0;
  }

  /// Comando `AT RV`: Voltagem da bateria (ex.: `14.1V`, `12.4 V`).
  static double? parseBatteryVoltage(String raw) {
    final RegExpMatch? match =
        RegExp(r'(\d{1,2}(?:[.,]\d{1,2})?)\s*V?', caseSensitive: false)
            .firstMatch(raw.trim());
    if (match == null) return null;
    final String normalized = match.group(1)!.replaceAll(',', '.');
    final double? val = double.tryParse(normalized);
    if (val == null || val <= 0 || val > 30) return null;
    return val;
  }

  /// Modo `03`: Decodifica códigos de falha (DTC) padrão SAE J2012 (`P/C/B/Uxxxx`).
  static List<String> parseDtcCodes(String raw) {
    final String upper = raw.toUpperCase();
    if (upper.contains('NO DATA') ||
        upper.contains('UNABLE TO CONNECT') ||
        upper.contains('ERROR')) {
      return const <String>[];
    }

    final String hex = upper.replaceAll(RegExp(r'[^0-9A-F]'), '');
    final int idx = hex.indexOf('43');
    if (idx < 0) return const <String>[];

    final String payload = hex.substring(idx + 2);
    final Set<String> codes = <String>{};

    // Em CAN (ISO 15765-4), o primeiro byte após '43' pode ser a contagem de DTCs
    // quando o comprimento restante for ímpar em pares (ex.: 43 02 01 71 03 00).
    int offset = 0;
    if (payload.length >= 6 && (payload.length % 4) == 2) {
      offset = 2;
    }

    for (int i = offset; i + 4 <= payload.length; i += 4) {
      final int? b1 = int.tryParse(payload.substring(i, i + 2), radix: 16);
      final int? b2 = int.tryParse(payload.substring(i + 2, i + 4), radix: 16);
      if (b1 == null || b2 == null) continue;
      if (b1 == 0 && b2 == 0) continue;

      const List<String> prefixes = <String>['P', 'C', 'B', 'U'];
      final String prefix = prefixes[(b1 >> 6) & 0x03];
      final int d1 = (b1 >> 4) & 0x03;
      final int d2 = b1 & 0x0F;
      final int d3 = (b2 >> 4) & 0x0F;
      final int d4 = b2 & 0x0F;

      codes.add(
        '$prefix$d1'
        '${d2.toRadixString(16).toUpperCase()}'
        '${d3.toRadixString(16).toUpperCase()}'
        '${d4.toRadixString(16).toUpperCase()}',
      );
    }

    return codes.toList(growable: false);
  }
}

/// Abstração do transporte Bluetooth (Classic SPP / BLE) para testabilidade.
abstract class ObdTransportBackend {
  bool get isConnected;

  Future<List<ObdBluetoothDevice>> getPairedDevices();

  Future<bool> connect(ObdBluetoothDevice device);

  Future<String> sendCommand(
    String command, {
    Duration timeout = const Duration(milliseconds: 2000),
  });

  Future<void> disconnect();
}

/// Backend híbrido Android:
/// - Usa Bluetooth Classic RFCOMM SPP (`net.carlosamorim.kitturbo/obd_bluetooth`)
///   para scanners ELM327 clássicos pareados no Android.
/// - Suporta também adaptadores ELM327 BLE via `flutter_blue_plus` (serviços
///   GATT `FFF0` / `FFE0` / `18F0` / `E7810A71-...`).
class HybridObdBluetoothBackend implements ObdTransportBackend {
  static const MethodChannel _sppChannel =
      MethodChannel('net.carlosamorim.kitturbo/obd_bluetooth');

  bool _sppConnected = false;
  BluetoothDevice? _bleDevice;
  BluetoothCharacteristic? _bleWriteChar;
  StreamSubscription<List<int>>? _bleNotifySub;
  final StringBuffer _bleBuffer = StringBuffer();
  Completer<String>? _bleResponseCompleter;

  @override
  bool get isConnected => _sppConnected || _bleDevice != null;

  @override
  Future<List<ObdBluetoothDevice>> getPairedDevices() async {
    final Map<String, ObdBluetoothDevice> byMac =
        <String, ObdBluetoothDevice>{};

    // 1. Dispositivos pareados no Android (Classic + Dual + BLE bonded)
    try {
      final List<dynamic>? raw =
          await _sppChannel.invokeMethod<List<dynamic>>('getBondedDevices');
      if (raw != null) {
        for (final dynamic item in raw) {
          if (item is! Map) continue;
          final String addr = (item['address'] as String? ?? '').trim();
          if (addr.isEmpty) continue;
          final String name =
              (item['name'] as String? ?? 'Dispositivo Bluetooth').trim();
          final String type = (item['type'] as String? ?? 'classic').trim();
          byMac[addr.toUpperCase()] = ObdBluetoothDevice(
            name: name,
            address: addr,
            type: type,
          );
        }
      }
    } catch (_) {}

    // 2. Complementa com dispositivos BLE pareados via flutter_blue_plus
    try {
      final List<BluetoothDevice> bleBonded =
          await FlutterBluePlus.bondedDevices;
      for (final BluetoothDevice dev in bleBonded) {
        final String addr = dev.remoteId.str.trim();
        if (addr.isEmpty || byMac.containsKey(addr.toUpperCase())) continue;
        byMac[addr.toUpperCase()] = ObdBluetoothDevice(
          name: dev.platformName.isNotEmpty ? dev.platformName : addr,
          address: addr,
          type: 'ble',
        );
      }
    } catch (_) {}

    final List<ObdBluetoothDevice> devices = byMac.values.toList();
    devices.sort((ObdBluetoothDevice a, ObdBluetoothDevice b) {
      if (a.isLikelyObdAdapter != b.isLikelyObdAdapter) {
        return a.isLikelyObdAdapter ? -1 : 1;
      }
      return a.name.toLowerCase().compareTo(b.name.toLowerCase());
    });
    return devices;
  }

  @override
  Future<bool> connect(ObdBluetoothDevice device) async {
    await disconnect();

    // Tenta SPP Classic primeiro para dispositivos Classic/Dual
    if (device.type != 'ble') {
      try {
        final bool? ok = await _sppChannel.invokeMethod<bool>(
          'connect',
          <String, dynamic>{'address': device.address},
        );
        if (ok == true) {
          _sppConnected = true;
          return true;
        }
      } catch (_) {
        // Se for dual-mode, tenta fallback BLE abaixo
        if (device.type == 'classic') {
          rethrow;
        }
      }
    }

    // Conexão BLE via flutter_blue_plus para adaptadores ELM327 BLE
    return _connectBle(device.address);
  }

  Future<bool> _connectBle(String address) async {
    final BluetoothDevice dev = BluetoothDevice.fromId(address);
    await dev.connect(
      license: License.nonprofit,
      timeout: const Duration(seconds: 10),
    );
    final List<BluetoothService> services = await dev.discoverServices();

    BluetoothCharacteristic? writeChar;
    BluetoothCharacteristic? notifyChar;

    for (final BluetoothService s in services) {
      final String uuid = s.uuid.str.toLowerCase();
      final bool isObdService = uuid.contains('fff0') ||
          uuid.contains('ffe0') ||
          uuid.contains('18f0') ||
          uuid.contains('e7810a71');
      if (!isObdService) continue;

      for (final BluetoothCharacteristic c in s.characteristics) {
        if (writeChar == null &&
            (c.properties.write || c.properties.writeWithoutResponse)) {
          writeChar = c;
        }
        if (notifyChar == null &&
            (c.properties.notify || c.properties.indicate)) {
          notifyChar = c;
        }
      }
    }

    if (writeChar == null || notifyChar == null) {
      await dev.disconnect();
      return false;
    }

    await notifyChar.setNotifyValue(true);
    _bleNotifySub = notifyChar.onValueReceived.listen((List<int> data) {
      final String chunk = ascii.decode(data, allowInvalid: true);
      _bleBuffer.write(chunk);
      if (_bleBuffer.toString().contains('>') &&
          _bleResponseCompleter != null &&
          !_bleResponseCompleter!.isCompleted) {
        final String res = _bleBuffer.toString().replaceAll('>', '').trim();
        _bleBuffer.clear();
        _bleResponseCompleter!.complete(res);
      }
    });

    _bleDevice = dev;
    _bleWriteChar = writeChar;
    return true;
  }

  @override
  Future<String> sendCommand(
    String command, {
    Duration timeout = const Duration(milliseconds: 2000),
  }) async {
    if (_sppConnected) {
      final String? res = await _sppChannel.invokeMethod<String>(
        'sendCommand',
        <String, dynamic>{
          'command': command,
          'timeoutMs': timeout.inMilliseconds,
        },
      );
      return res ?? '';
    }

    if (_bleWriteChar != null && _bleDevice != null) {
      _bleBuffer.clear();
      _bleResponseCompleter = Completer<String>();
      final List<int> bytes = ascii.encode('${command.trim()}\r');
      await _bleWriteChar!.write(
        bytes,
        withoutResponse: _bleWriteChar!.properties.writeWithoutResponse,
      );
      try {
        return await _bleResponseCompleter!.future.timeout(timeout);
      } on TimeoutException {
        final String partial = _bleBuffer.toString().replaceAll('>', '').trim();
        _bleBuffer.clear();
        return partial;
      } finally {
        _bleResponseCompleter = null;
      }
    }

    throw StateError('Scanner OBD-II não está conectado.');
  }

  @override
  Future<void> disconnect() async {
    if (_sppConnected) {
      _sppConnected = false;
      try {
        await _sppChannel.invokeMethod<bool>('disconnect');
      } catch (_) {}
    }

    await _bleNotifySub?.cancel();
    _bleNotifySub = null;
    _bleWriteChar = null;
    _bleResponseCompleter = null;
    _bleBuffer.clear();
    if (_bleDevice != null) {
      try {
        await _bleDevice!.disconnect();
      } catch (_) {}
      _bleDevice = null;
    }
  }
}

/// Serviço completo de comunicação OBD-II Bluetooth (ELM327):
/// - Lista dispositivos pareados e persiste MAC + reconexão automática no `SharedPreferences`
/// - Inicializa ELM327 (`ATZ`, `ATE0`, `ATSP0`)
/// - Loop leve de polling (750 ms) para RPM (`010C`), Velocidade (`010D`),
///   Temperatura (`0105`), Carga do Motor (`0104`) e Voltagem (`AT RV`)
/// - Leitura sob demanda de códigos de falha DTC (`03`)
/// - Alertas proativos com cooldown de 60 segundos (>105°C, <11.8V, >4500 RPM)
class ObdTelemetryService {
  ObdTelemetryService({
    ObdTransportBackend? backend,
    Future<bool> Function()? requestBluetoothPermissions,
    this.pollInterval = const Duration(milliseconds: 750),
    this.alertCooldown = const Duration(seconds: 60),
    this.initStepDelay = const Duration(milliseconds: 180),
  })  : _backend = backend ?? HybridObdBluetoothBackend(),
        _requestBluetoothPermissions =
            requestBluetoothPermissions ?? _defaultRequestPermissions;

  static const String savedMacPrefKey = 'kitt_obd_device_mac';
  static const String savedNamePrefKey = 'kitt_obd_device_name';
  static const String savedTypePrefKey = 'kitt_obd_device_type';
  static const String autoReconnectPrefKey = 'kitt_obd_auto_reconnect';

  static const int highTempThresholdC = 105;
  static const double lowVoltageThresholdV = 11.8;
  static const int highRpmThreshold = 4500;

  final ObdTransportBackend _backend;
  final Future<bool> Function() _requestBluetoothPermissions;
  final Duration pollInterval;
  final Duration alertCooldown;
  final Duration initStepDelay;

  final ValueNotifier<ObdConnectionState> connectionState =
      ValueNotifier<ObdConnectionState>(ObdConnectionState.disconnected);

  final StreamController<ObdTelemetrySnapshot> _telemetryController =
      StreamController<ObdTelemetrySnapshot>.broadcast();
  final StreamController<ObdAlertEvent> _alertController =
      StreamController<ObdAlertEvent>.broadcast();

  Stream<ObdTelemetrySnapshot> get telemetryStream =>
      _telemetryController.stream;
  Stream<ObdAlertEvent> get alertStream => _alertController.stream;

  ObdTelemetrySnapshot _latestSnapshot = const ObdTelemetrySnapshot();
  String? _savedDeviceMac;
  String? _savedDeviceName;
  String _savedDeviceType = 'classic';
  bool _autoReconnectEnabled = true;
  String? _lastError;

  Timer? _pollTimer;
  Timer? _reconnectTimer;
  bool _pollInFlight = false;
  bool _diagnosticBusy = false;
  bool _disposed = false;
  int _pollCycle = 0;
  int _consecutiveIoErrors = 0;
  final Map<String, DateTime> _lastAlertAt = <String, DateTime>{};

  ObdTelemetrySnapshot get latestSnapshot => _latestSnapshot;
  bool get isConnected =>
      connectionState.value == ObdConnectionState.connected &&
      _backend.isConnected;
  String? get savedDeviceMac => _savedDeviceMac;
  String? get savedDeviceName => _savedDeviceName;
  bool get autoReconnectEnabled => _autoReconnectEnabled;
  String? get lastError => _lastError;

  static Future<bool> _defaultRequestPermissions() async {
    try {
      final Map<Permission, PermissionStatus> statuses = await <Permission>[
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
      ].request();

      final bool connectGranted =
          statuses[Permission.bluetoothConnect]?.isGranted ?? false;
      final bool scanGranted =
          statuses[Permission.bluetoothScan]?.isGranted ?? false;
      if (connectGranted || scanGranted) {
        return true;
      }

      // Fallback para Android <= 11 onde BLUETOOTH clássico não usa runtime connect/scan
      final PermissionStatus legacyBt = await Permission.bluetooth.request();
      return legacyBt.isGranted || legacyBt.isLimited;
    } catch (_) {
      return false;
    }
  }

  /// Carrega preferências do `SharedPreferences` e tenta reconexão automática se configurada.
  Future<void> init({bool attemptAutoConnect = true}) async {
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      _savedDeviceMac = prefs.getString(savedMacPrefKey);
      _savedDeviceName = prefs.getString(savedNamePrefKey);
      _savedDeviceType = prefs.getString(savedTypePrefKey) ?? 'classic';
      _autoReconnectEnabled = prefs.getBool(autoReconnectPrefKey) ?? true;
    } catch (_) {}

    if (attemptAutoConnect &&
        _autoReconnectEnabled &&
        _savedDeviceMac != null &&
        _savedDeviceMac!.isNotEmpty) {
      unawaited(connectSavedDevice(silent: true));
    }
  }

  Future<void> setAutoReconnectEnabled(bool enabled) async {
    _autoReconnectEnabled = enabled;
    try {
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      await prefs.setBool(autoReconnectPrefKey, enabled);
    } catch (_) {}
    if (!enabled) {
      _reconnectTimer?.cancel();
      _reconnectTimer = null;
    }
  }

  /// Solicita permissões Bluetooth e lista dispositivos pareados no aparelho.
  Future<List<ObdBluetoothDevice>> listPairedDevices() async {
    final bool granted = await _requestBluetoothPermissions();
    if (!granted) {
      _lastError =
          'Permissão Bluetooth negada. Autorize BLUETOOTH_CONNECT e BLUETOOTH_SCAN.';
      return const <ObdBluetoothDevice>[];
    }
    _lastError = null;
    return _backend.getPairedDevices();
  }

  /// Conecta ao scanner selecionado, salva MAC no `SharedPreferences`,
  /// inicializa o protocolo ELM327 (`ATZ`, `ATE0`, `ATSP0`) e inicia o polling.
  Future<bool> connectToDevice(
    ObdBluetoothDevice device, {
    bool silent = false,
  }) async {
    if (_disposed) return false;

    final bool granted = await _requestBluetoothPermissions();
    if (!granted) {
      if (!silent) {
        _lastError = 'Permissão Bluetooth necessária para conectar ao OBD-II.';
        _setState(ObdConnectionState.error);
      }
      return false;
    }

    _reconnectTimer?.cancel();
    _pollTimer?.cancel();
    _lastError = null;
    _setState(ObdConnectionState.connecting);

    try {
      final bool connected = await _backend.connect(device);
      if (!connected) {
        throw StateError('Falha ao abrir canal Bluetooth com ${device.name}.');
      }

      await _initializeElm327();

      _savedDeviceMac = device.address;
      _savedDeviceName = device.name;
      _savedDeviceType = device.type;
      try {
        final SharedPreferences prefs = await SharedPreferences.getInstance();
        await prefs.setString(savedMacPrefKey, device.address);
        await prefs.setString(savedNamePrefKey, device.name);
        await prefs.setString(savedTypePrefKey, device.type);
      } catch (_) {}

      _consecutiveIoErrors = 0;
      _pollCycle = 0;
      _setState(ObdConnectionState.connected);
      _startPolling();
      return true;
    } catch (e) {
      await _backend.disconnect();
      if (!silent) {
        _lastError = 'Não foi possível conectar ao OBD-II: $e';
        _setState(ObdConnectionState.error);
      } else {
        _setState(ObdConnectionState.disconnected);
      }
      if (_autoReconnectEnabled && !_disposed) {
        _scheduleAutoReconnect();
      }
      return false;
    }
  }

  Future<bool> connectSavedDevice({bool silent = false}) async {
    final String? mac = _savedDeviceMac;
    if (mac == null || mac.isEmpty) return false;
    return connectToDevice(
      ObdBluetoothDevice(
        name: _savedDeviceName ?? 'Scanner OBD-II',
        address: mac,
        type: _savedDeviceType,
      ),
      silent: silent,
    );
  }

  Future<void> _initializeElm327() async {
    await _backend.sendCommand(
      'ATZ',
      timeout: const Duration(milliseconds: 2500),
    );
    if (initStepDelay > Duration.zero) {
      await Future<void>.delayed(initStepDelay);
    }
    await _backend.sendCommand('ATE0');
    await _backend.sendCommand('ATL0');
    await _backend.sendCommand('ATSP0');
  }

  void _startPolling() {
    _pollTimer?.cancel();
    if (pollInterval <= Duration.zero) return;
    _pollTimer = Timer.periodic(pollInterval, (_) {
      unawaited(pollOnce());
    });
    // Primeira leitura imediata para popular o HUD sem esperar o primeiro tick
    unawaited(pollOnce());
  }

  /// Executa um ciclo leve de leitura dos PIDs OBD-II (exposto para testes).
  Future<void> pollOnce({DateTime? now}) async {
    if (_disposed ||
        !isConnected ||
        _pollInFlight ||
        _diagnosticBusy) {
      return;
    }
    _pollInFlight = true;
    try {
      int? rpm = _latestSnapshot.rpm;
      int? speed = _latestSnapshot.speedKmh;
      int? temp = _latestSnapshot.coolantTempC;
      double? load = _latestSnapshot.engineLoadPct;
      double? volts = _latestSnapshot.batteryVoltage;

      // Leituras de alta frequência: RPM e Velocidade
      final String rpmRaw = await _backend.sendCommand('010C');
      rpm = ObdProtocolParser.parseRpm(rpmRaw) ?? rpm;

      final String speedRaw = await _backend.sendCommand('010D');
      speed = ObdProtocolParser.parseSpeedKmh(speedRaw) ?? speed;

      // Leituras de média frequência: Temperatura, Carga e Voltagem
      if (_pollCycle % 2 == 0) {
        final String tempRaw = await _backend.sendCommand('0105');
        temp = ObdProtocolParser.parseCoolantTempC(tempRaw) ?? temp;

        final String loadRaw = await _backend.sendCommand('0104');
        load = ObdProtocolParser.parseEngineLoadPct(loadRaw) ?? load;

        final String voltRaw = await _backend.sendCommand('AT RV');
        volts = ObdProtocolParser.parseBatteryVoltage(voltRaw) ?? volts;
      }

      _pollCycle++;
      _consecutiveIoErrors = 0;

      final DateTime ts = now ?? DateTime.now();
      _latestSnapshot = _latestSnapshot.copyWith(
        rpm: rpm,
        speedKmh: speed,
        coolantTempC: temp,
        engineLoadPct: load,
        batteryVoltage: volts,
        lastUpdated: ts,
      );

      if (!_telemetryController.isClosed) {
        _telemetryController.add(_latestSnapshot);
      }

      evaluateProactiveAlerts(_latestSnapshot, now: ts);
    } catch (_) {
      _consecutiveIoErrors++;
      if (_consecutiveIoErrors >= 3) {
        await _handleLinkDrop();
      }
    } finally {
      _pollInFlight = false;
    }
  }

  /// Avalia condições críticas da ECU com cooldown de 60s por tipo de alerta:
  /// - Temperatura > 105°C
  /// - Voltagem < 11.8V
  /// - RPM > 4.500 rpm
  List<ObdAlertEvent> evaluateProactiveAlerts(
    ObdTelemetrySnapshot snap, {
    DateTime? now,
  }) {
    final DateTime ts = now ?? DateTime.now();
    final List<ObdAlertEvent> emitted = <ObdAlertEvent>[];

    void maybeEmit({
      required String code,
      required String title,
      required String detail,
    }) {
      final DateTime? last = _lastAlertAt[code];
      if (last != null && ts.difference(last) < alertCooldown) {
        return;
      }
      _lastAlertAt[code] = ts;
      final ObdAlertEvent ev = ObdAlertEvent(
        code: code,
        title: title,
        detail: detail,
        timestamp: ts,
      );
      emitted.add(ev);
      if (!_alertController.isClosed) {
        _alertController.add(ev);
      }
    }

    if (snap.coolantTempC != null && snap.coolantTempC! > highTempThresholdC) {
      maybeEmit(
        code: 'high_temp',
        title: 'SUPERAQUECIMENTO • ${snap.coolantTempC}°C',
        detail:
            'Temperatura do líquido de arrefecimento em ${snap.coolantTempC}°C '
            '(acima do limite seguro de $highTempThresholdC°C).',
      );
    }

    if (snap.batteryVoltage != null &&
        snap.batteryVoltage! > 0 &&
        snap.batteryVoltage! < lowVoltageThresholdV) {
      maybeEmit(
        code: 'low_voltage',
        title: 'BATERIA CRÍTICA • ${snap.batteryVoltage!.toStringAsFixed(1)}V',
        detail:
            'Voltagem do sistema elétrico em ${snap.batteryVoltage!.toStringAsFixed(2)}V '
            '(abaixo do mínimo operacional de ${lowVoltageThresholdV.toStringAsFixed(1)}V).',
      );
    }

    if (snap.rpm != null && snap.rpm! > highRpmThreshold) {
      maybeEmit(
        code: 'high_rpm',
        title: 'ROTAÇÃO ELEVADA • ${snap.rpm} RPM',
        detail:
            'Motor atingiu ${snap.rpm} RPM (acima de $highRpmThreshold RPM).',
      );
    }

    return emitted;
  }

  /// Lê sob demanda os códigos de falha (DTC) via comando Modo `03` e
  /// retorna um relatório completo para o HUD e para `run_vehicle_diagnostics()`.
  Future<ObdDiagnosticReport> runDiagnostics({
    int fallbackSpeedKmh = 0,
    bool hasGpsLock = false,
  }) async {
    final DateTime now = DateTime.now();
    if (!isConnected) {
      return ObdDiagnosticReport(
        obdConnected: false,
        deviceName: _savedDeviceName,
        snapshot: _latestSnapshot,
        dtcCodes: const <String>[],
        fallbackSpeedKmh: fallbackSpeedKmh,
        hasGpsLock: hasGpsLock,
        timestamp: now,
      );
    }

    _diagnosticBusy = true;
    try {
      // Aguarda um poll em andamento concluir brevemente
      int waits = 0;
      while (_pollInFlight && waits < 10) {
        await Future<void>.delayed(const Duration(milliseconds: 40));
        waits++;
      }

      // Garante leituras frescas de temperatura, carga e bateria + DTCs (03)
      final String tempRaw = await _backend.sendCommand('0105');
      final String loadRaw = await _backend.sendCommand('0104');
      final String voltRaw = await _backend.sendCommand('AT RV');
      final String dtcRaw = await _backend.sendCommand(
        '03',
        timeout: const Duration(milliseconds: 3000),
      );

      final List<String> dtcs = ObdProtocolParser.parseDtcCodes(dtcRaw);
      _latestSnapshot = _latestSnapshot.copyWith(
        coolantTempC:
            ObdProtocolParser.parseCoolantTempC(tempRaw) ??
                _latestSnapshot.coolantTempC,
        engineLoadPct:
            ObdProtocolParser.parseEngineLoadPct(loadRaw) ??
                _latestSnapshot.engineLoadPct,
        batteryVoltage:
            ObdProtocolParser.parseBatteryVoltage(voltRaw) ??
                _latestSnapshot.batteryVoltage,
        dtcCodes: dtcs,
        lastUpdated: now,
      );
      if (!_telemetryController.isClosed) {
        _telemetryController.add(_latestSnapshot);
      }

      return ObdDiagnosticReport(
        obdConnected: true,
        deviceName: _savedDeviceName,
        snapshot: _latestSnapshot,
        dtcCodes: dtcs,
        fallbackSpeedKmh: fallbackSpeedKmh,
        hasGpsLock: hasGpsLock,
        timestamp: now,
      );
    } catch (_) {
      return ObdDiagnosticReport(
        obdConnected: isConnected,
        deviceName: _savedDeviceName,
        snapshot: _latestSnapshot,
        dtcCodes: _latestSnapshot.dtcCodes,
        fallbackSpeedKmh: fallbackSpeedKmh,
        hasGpsLock: hasGpsLock,
        timestamp: now,
      );
    } finally {
      _diagnosticBusy = false;
    }
  }

  Future<void> _handleLinkDrop() async {
    _pollTimer?.cancel();
    _pollTimer = null;
    await _backend.disconnect();
    _latestSnapshot = const ObdTelemetrySnapshot();
    _setState(ObdConnectionState.disconnected);
    if (!_telemetryController.isClosed) {
      _telemetryController.add(_latestSnapshot);
    }
    if (_autoReconnectEnabled && !_disposed) {
      _scheduleAutoReconnect();
    }
  }

  void _scheduleAutoReconnect() {
    if (_disposed ||
        !_autoReconnectEnabled ||
        _savedDeviceMac == null ||
        _savedDeviceMac!.isEmpty ||
        _reconnectTimer?.isActive == true) {
      return;
    }
    _reconnectTimer = Timer(const Duration(seconds: 12), () {
      _reconnectTimer = null;
      if (!_disposed && _autoReconnectEnabled && !isConnected) {
        unawaited(connectSavedDevice(silent: true));
      }
    });
  }

  Future<void> disconnect() async {
    _reconnectTimer?.cancel();
    _reconnectTimer = null;
    _pollTimer?.cancel();
    _pollTimer = null;
    await _backend.disconnect();
    _latestSnapshot = const ObdTelemetrySnapshot();
    _setState(ObdConnectionState.disconnected);
    if (!_telemetryController.isClosed) {
      _telemetryController.add(_latestSnapshot);
    }
  }

  void _setState(ObdConnectionState next) {
    if (_disposed || connectionState.value == next) return;
    connectionState.value = next;
  }

  Future<void> dispose() async {
    _disposed = true;
    _reconnectTimer?.cancel();
    _pollTimer?.cancel();
    await _backend.disconnect();
    await _telemetryController.close();
    await _alertController.close();
    connectionState.dispose();
  }
}
