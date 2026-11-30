import 'package:flutter/material.dart';

import '../managers/obd_telemetry_service.dart';

/// Tela de Configuração do Link OBD-II Bluetooth (ELM327) e Diagnóstico HUD Retrô:
/// - Medidores reais em estilo HUD (Temperatura do Motor, Voltagem da Bateria, Carga do Motor)
/// - Botão 'EXECUTAR DIAGNÓSTICO DE FALHAS' (leitura sob demanda de DTCs Modo 03)
/// - Lista de dispositivos Bluetooth pareados e chave de reconexão automática
class ObdTelemetryPage extends StatefulWidget {
  const ObdTelemetryPage({
    super.key,
    required this.listenable,
    required this.getConnectionState,
    required this.getSnapshot,
    required this.getSavedDeviceName,
    required this.getSavedDeviceMac,
    required this.getAutoReconnect,
    required this.getLastError,
    required this.onListPairedDevices,
    required this.onConnectDevice,
    required this.onDisconnect,
    required this.onToggleAutoReconnect,
    required this.onRunDiagnostics,
  });

  final Listenable listenable;
  final ObdConnectionState Function() getConnectionState;
  final ObdTelemetrySnapshot Function() getSnapshot;
  final String? Function() getSavedDeviceName;
  final String? Function() getSavedDeviceMac;
  final bool Function() getAutoReconnect;
  final String? Function() getLastError;
  final Future<List<ObdBluetoothDevice>> Function() onListPairedDevices;
  final Future<bool> Function(ObdBluetoothDevice device) onConnectDevice;
  final Future<void> Function() onDisconnect;
  final Future<void> Function(bool enabled) onToggleAutoReconnect;
  final Future<ObdDiagnosticReport> Function() onRunDiagnostics;

  @override
  State<ObdTelemetryPage> createState() => _ObdTelemetryPageState();
}

class _ObdTelemetryPageState extends State<ObdTelemetryPage> {
  List<ObdBluetoothDevice> _pairedDevices = const <ObdBluetoothDevice>[];
  bool _loadingDevices = false;
  bool _runningDiagnostics = false;
  ObdDiagnosticReport? _lastReport;

  @override
  void initState() {
    super.initState();
    _refreshDevices();
  }

  Future<void> _refreshDevices() async {
    if (_loadingDevices) return;
    setState(() => _loadingDevices = true);
    try {
      final List<ObdBluetoothDevice> devices =
          await widget.onListPairedDevices();
      if (mounted) {
        setState(() => _pairedDevices = devices);
      }
    } finally {
      if (mounted) {
        setState(() => _loadingDevices = false);
      }
    }
  }

  Future<void> _executeDiagnostics() async {
    if (_runningDiagnostics) return;
    setState(() => _runningDiagnostics = true);
    try {
      final ObdDiagnosticReport report = await widget.onRunDiagnostics();
      if (mounted) {
        setState(() => _lastReport = report);
      }
    } finally {
      if (mounted) {
        setState(() => _runningDiagnostics = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: widget.listenable,
      builder: (BuildContext context, _) {
        final ObdConnectionState state = widget.getConnectionState();
        final ObdTelemetrySnapshot snap = widget.getSnapshot();
        final bool connected = state == ObdConnectionState.connected;
        final String? savedName = widget.getSavedDeviceName();
        final String? savedMac = widget.getSavedDeviceMac();
        final bool autoReconnect = widget.getAutoReconnect();
        final String? lastError = widget.getLastError();

        return Scaffold(
          backgroundColor: const Color(0xFF050508),
          appBar: AppBar(
            backgroundColor: const Color(0xFF0C0C12),
            foregroundColor: Colors.white,
            title: const Text(
              'LINK DE TELEMETRIA / OBD-II',
              style: TextStyle(
                fontFamily: 'monospace',
                fontSize: 13,
                fontWeight: FontWeight.w800,
                letterSpacing: 1.5,
                color: Color(0xFF00E5FF),
              ),
            ),
            actions: <Widget>[
              if (connected)
                TextButton.icon(
                  onPressed: widget.onDisconnect,
                  icon: const Icon(
                    Icons.link_off,
                    size: 16,
                    color: Color(0xFFFF5252),
                  ),
                  label: const Text(
                    'DESCONECTAR',
                    style: TextStyle(
                      fontFamily: 'monospace',
                      fontSize: 10.5,
                      fontWeight: FontWeight.w800,
                      color: Color(0xFFFF5252),
                    ),
                  ),
                ),
            ],
          ),
          body: ListView(
            padding: const EdgeInsets.all(14),
            children: <Widget>[
              _buildStatusCard(state, savedName, savedMac, lastError),
              const SizedBox(height: 12),
              _buildRetroHudMetersSection(snap, connected),
              const SizedBox(height: 12),
              _buildDiagnosticsCard(snap, connected),
              const SizedBox(height: 14),
              _buildBluetoothConfigSection(
                autoReconnect: autoReconnect,
                savedMac: savedMac,
                connected: connected,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _buildStatusCard(
    ObdConnectionState state,
    String? savedName,
    String? savedMac,
    String? lastError,
  ) {
    final Color statusColor = switch (state) {
      ObdConnectionState.connected => const Color(0xFF00E676),
      ObdConnectionState.connecting => const Color(0xFFFFCA28),
      ObdConnectionState.error => const Color(0xFFFF1744),
      ObdConnectionState.disconnected => const Color(0xFF8A8A9E),
    };

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0E0E15),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: statusColor.withValues(alpha: 0.7)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            children: <Widget>[
              Container(
                width: 10,
                height: 10,
                decoration: BoxDecoration(
                  color: statusColor,
                  shape: BoxShape.circle,
                  boxShadow: <BoxShadow>[
                    BoxShadow(
                      color: statusColor.withValues(alpha: 0.7),
                      blurRadius: 8,
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  state.label,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    color: statusColor,
                    fontWeight: FontWeight.w900,
                    fontSize: 12.5,
                    letterSpacing: 1.4,
                  ),
                ),
              ),
              Text(
                state == ObdConnectionState.connected
                    ? 'ECU DIRETA'
                    : 'FALLBACK GPS/SIM',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  color: Color(0xFF9E9EB0),
                  fontSize: 10,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          if (savedMac != null && savedMac.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              'Adaptador salvo: ${savedName ?? "ELM327"} ($savedMac)',
              style: const TextStyle(
                color: Color(0xFFB5B5C6),
                fontSize: 11.5,
              ),
            ),
          ],
          if (lastError != null && lastError.isNotEmpty) ...<Widget>[
            const SizedBox(height: 6),
            Text(
              lastError,
              style: const TextStyle(
                color: Color(0xFFFF8A80),
                fontSize: 11,
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _buildRetroHudMetersSection(
    ObdTelemetrySnapshot snap,
    bool connected,
  ) {
    final int? temp = snap.coolantTempC;
    final double? volts = snap.batteryVoltage;
    final double? load = snap.engineLoadPct;

    final bool tempAlert =
        temp != null && temp > ObdTelemetryService.highTempThresholdC;
    final bool voltAlert = volts != null &&
        volts > 0 &&
        volts < ObdTelemetryService.lowVoltageThresholdV;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF282838)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              const Text(
                'MEDIDORES REAIS // HUD ECU',
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: Color(0xFFFFD54F),
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  letterSpacing: 1.4,
                ),
              ),
              Text(
                connected
                    ? 'RPM ${snap.rpm ?? "--"} • ${snap.speedKmh ?? "--"} KM/H'
                    : 'AGUARDANDO ELM327',
                style: const TextStyle(
                  fontFamily: 'monospace',
                  color: Color(0xFF00E5FF),
                  fontSize: 10.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          _buildHudGaugeBar(
            label: 'TEMPERATURA DO MOTOR',
            valueText: temp != null ? '$temp °C' : '-- °C',
            normalized: temp != null ? ((temp - 40) / 90.0).clamp(0.0, 1.0) : 0,
            accentColor: tempAlert
                ? const Color(0xFFFF1744)
                : const Color(0xFFFFAB00),
            warningLabel: tempAlert ? 'CRÍTICO > 105°C' : null,
          ),
          const SizedBox(height: 10),
          _buildHudGaugeBar(
            label: 'VOLTAGEM DA BATERIA',
            valueText: volts != null ? '${volts.toStringAsFixed(1)} V' : '--.- V',
            normalized:
                volts != null ? ((volts - 10.0) / 5.0).clamp(0.0, 1.0) : 0,
            accentColor: voltAlert
                ? const Color(0xFFFF1744)
                : const Color(0xFF00E676),
            warningLabel: voltAlert ? 'BAIXA < 11.8V' : null,
          ),
          const SizedBox(height: 10),
          _buildHudGaugeBar(
            label: 'CARGA DO MOTOR',
            valueText:
                load != null ? '${load.toStringAsFixed(0)} %' : '-- %',
            normalized: load != null ? (load / 100.0).clamp(0.0, 1.0) : 0,
            accentColor: const Color(0xFF00E5FF),
          ),
        ],
      ),
    );
  }

  Widget _buildHudGaugeBar({
    required String label,
    required String valueText,
    required double normalized,
    required Color accentColor,
    String? warningLabel,
  }) {
    const int segments = 16;
    final int lit = (normalized.clamp(0.0, 1.0) * segments).round();

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: <Widget>[
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: <Widget>[
            Text(
              label,
              style: const TextStyle(
                fontFamily: 'monospace',
                color: Color(0xFFB8B8C8),
                fontSize: 10.5,
                fontWeight: FontWeight.w700,
                letterSpacing: 1.0,
              ),
            ),
            Row(
              mainAxisSize: MainAxisSize.min,
              children: <Widget>[
                if (warningLabel != null) ...<Widget>[
                  Container(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 5,
                      vertical: 1,
                    ),
                    decoration: BoxDecoration(
                      color: const Color(0x44FF1744),
                      borderRadius: BorderRadius.circular(4),
                      border: Border.all(color: const Color(0xFFFF1744)),
                    ),
                    child: Text(
                      warningLabel,
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        color: Color(0xFFFF8A80),
                        fontSize: 9,
                        fontWeight: FontWeight.w800,
                      ),
                    ),
                  ),
                  const SizedBox(width: 6),
                ],
                Text(
                  valueText,
                  style: TextStyle(
                    fontFamily: 'monospace',
                    color: accentColor,
                    fontSize: 12,
                    fontWeight: FontWeight.w900,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 5),
        Row(
          children: List<Widget>.generate(segments, (int i) {
            final bool isLit = i < lit;
            return Expanded(
              child: Container(
                height: 8,
                margin: const EdgeInsets.symmetric(horizontal: 1.2),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(2),
                  color: isLit
                      ? accentColor
                      : accentColor.withValues(alpha: 0.14),
                ),
              ),
            );
          }),
        ),
      ],
    );
  }

  Widget _buildDiagnosticsCard(
    ObdTelemetrySnapshot snap,
    bool connected,
  ) {
    final List<String> dtcs = _lastReport?.dtcCodes ?? snap.dtcCodes;

    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF282838)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          SizedBox(
            width: double.infinity,
            child: FilledButton.icon(
              key: const ValueKey<String>('obd_run_diagnostics_btn'),
              style: FilledButton.styleFrom(
                backgroundColor: const Color(0xFFFF2424),
                foregroundColor: Colors.white,
                padding: const EdgeInsets.symmetric(vertical: 13),
              ),
              onPressed: _runningDiagnostics ? null : _executeDiagnostics,
              icon: _runningDiagnostics
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.troubleshoot),
              label: const Text(
                'EXECUTAR DIAGNÓSTICO DE FALHAS',
                style: TextStyle(
                  fontFamily: 'monospace',
                  fontWeight: FontWeight.w800,
                  letterSpacing: 1.1,
                ),
              ),
            ),
          ),
          const SizedBox(height: 10),
          if (_lastReport != null && !_lastReport!.obdConnected)
            const Text(
              'Scanner OBD-II desconectado — conecte um ELM327 abaixo para ler códigos DTC (Modo 03).',
              style: TextStyle(color: Color(0xFFFFCA28), fontSize: 11.5),
            )
          else if (dtcs.isEmpty)
            Text(
              connected
                  ? 'ECU OK • Nenhum código de falha (DTC) ativo detectado.'
                  : 'Conecte o adaptador ELM327 para consultar a luz de injeção e códigos DTC.',
              style: TextStyle(
                fontFamily: 'monospace',
                color: connected
                    ? const Color(0xFF69F0AE)
                    : const Color(0xFF8A8A9E),
                fontSize: 11,
              ),
            )
          else
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: dtcs
                  .map(
                    (String code) => Chip(
                      backgroundColor: const Color(0x33FF1744),
                      side: const BorderSide(color: Color(0xFFFF5252)),
                      label: Text(
                        code,
                        style: const TextStyle(
                          fontFamily: 'monospace',
                          color: Colors.white,
                          fontWeight: FontWeight.w800,
                        ),
                      ),
                    ),
                  )
                  .toList(),
            ),
        ],
      ),
    );
  }

  Widget _buildBluetoothConfigSection({
    required bool autoReconnect,
    required String? savedMac,
    required bool connected,
  }) {
    return Container(
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: const Color(0xFF0C0C12),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: const Color(0xFF282838)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: <Widget>[
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: <Widget>[
              const Text(
                'SCANNERS BLUETOOTH PAREADOS',
                style: TextStyle(
                  fontFamily: 'monospace',
                  color: Color(0xFF00E5FF),
                  fontWeight: FontWeight.w800,
                  fontSize: 11,
                  letterSpacing: 1.2,
                ),
              ),
              IconButton(
                tooltip: 'Atualizar dispositivos pareados',
                onPressed: _loadingDevices ? null : _refreshDevices,
                icon: _loadingDevices
                    ? const SizedBox(
                        width: 16,
                        height: 16,
                        child: CircularProgressIndicator(
                          strokeWidth: 2,
                          color: Color(0xFF00E5FF),
                        ),
                      )
                    : const Icon(
                        Icons.refresh,
                        color: Color(0xFF00E5FF),
                        size: 18,
                      ),
              ),
            ],
          ),
          Material(
            color: const Color(0xFF14141F),
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(8),
              side: const BorderSide(color: Color(0xFF2B2B3C)),
            ),
            clipBehavior: Clip.antiAlias,
            child: SwitchListTile(
              key: const ValueKey<String>('obd_auto_reconnect_switch'),
              dense: true,
              activeThumbColor: const Color(0xFF00E5FF),
              activeTrackColor: const Color(0x5500E5FF),
              title: const Text(
                'Reconexão automática ao ELM327',
                style: TextStyle(
                  color: Colors.white,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w700,
                ),
              ),
              subtitle: const Text(
                'Reconecta automaticamente ao endereço MAC salvo ao abrir o app',
                style: TextStyle(color: Colors.white54, fontSize: 11),
              ),
              value: autoReconnect,
              onChanged: widget.onToggleAutoReconnect,
            ),
          ),
          const SizedBox(height: 10),
          if (_pairedDevices.isEmpty && !_loadingDevices)
            const Padding(
              padding: EdgeInsets.symmetric(vertical: 12),
              child: Text(
                'Nenhum dispositivo Bluetooth pareado encontrado. Pareie o adaptador ELM327 nas configurações do Android e toque em Atualizar.',
                style: TextStyle(color: Color(0xFF9E9EB0), fontSize: 11.5),
              ),
            )
          else
            ..._pairedDevices.map((ObdBluetoothDevice dev) {
              final bool isSelected = savedMac != null &&
                  savedMac.toUpperCase() == dev.address.toUpperCase();
              return Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Material(
                  color: const Color(0xFF14141F),
                  shape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(8),
                    side: BorderSide(
                      color: isSelected && connected
                          ? const Color(0xFF00E676)
                          : dev.isLikelyObdAdapter
                              ? const Color(0x8800E5FF)
                              : const Color(0xFF2A2A38),
                    ),
                  ),
                  clipBehavior: Clip.antiAlias,
                  child: ListTile(
                    dense: true,
                    leading: Icon(
                      dev.isLikelyObdAdapter
                          ? Icons.directions_car_filled
                          : Icons.bluetooth,
                      color: isSelected && connected
                          ? const Color(0xFF00E676)
                          : dev.isLikelyObdAdapter
                              ? const Color(0xFF00E5FF)
                              : const Color(0xFF8A8A9E),
                    ),
                    title: Row(
                      children: <Widget>[
                        Expanded(
                          child: Text(
                            dev.name,
                            style: const TextStyle(
                              color: Colors.white,
                              fontWeight: FontWeight.w700,
                              fontSize: 13,
                            ),
                          ),
                        ),
                        if (dev.isLikelyObdAdapter)
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 6,
                              vertical: 2,
                            ),
                            decoration: BoxDecoration(
                              color: const Color(0x2800E5FF),
                              borderRadius: BorderRadius.circular(4),
                              border:
                                  Border.all(color: const Color(0xFF00E5FF)),
                            ),
                            child: const Text(
                              'ELM327',
                              style: TextStyle(
                                fontFamily: 'monospace',
                                color: Color(0xFF00E5FF),
                                fontSize: 9,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ),
                      ],
                    ),
                    subtitle: Text(
                      '${dev.address} • ${dev.type.toUpperCase()}',
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        color: Colors.white54,
                        fontSize: 10.5,
                      ),
                    ),
                    trailing: TextButton(
                      onPressed: () => widget.onConnectDevice(dev),
                      child: Text(
                        isSelected && connected ? 'ATIVO' : 'CONECTAR',
                        style: TextStyle(
                          fontFamily: 'monospace',
                          fontWeight: FontWeight.w800,
                          fontSize: 11,
                          color: isSelected && connected
                              ? const Color(0xFF00E676)
                              : const Color(0xFFFFD54F),
                        ),
                      ),
                    ),
                    onTap: () => widget.onConnectDevice(dev),
                  ),
                ),
              );
            }),
        ],
      ),
    );
  }
}
