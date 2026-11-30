import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:kitturbo/config/kitt_persona.dart';
import 'package:kitturbo/managers/android_auto_bridge_service.dart';
import 'package:kitturbo/managers/audio_engine_manager.dart';
import 'package:kitturbo/managers/aux_apps_manager.dart';
import 'package:kitturbo/managers/flag_dossier_service.dart';
import 'package:kitturbo/managers/flag_mission_service.dart';
import 'package:kitturbo/managers/gemini_live_client.dart';
import 'package:kitturbo/managers/home_controller.dart';
import 'package:kitturbo/managers/kitt_backup_service.dart';
import 'package:kitturbo/managers/mic_stream_manager.dart';
import 'package:kitturbo/managers/notification_filter_manager.dart';
import 'package:kitturbo/managers/obd_telemetry_service.dart';
import 'package:kitturbo/managers/phone_call_manager.dart';
import 'package:kitturbo/managers/vehicle_telemetry_service.dart';
import 'package:kitturbo/managers/wake_word_service.dart';
import 'package:kitturbo/models/aux_slot_config.dart';
import 'package:kitturbo/models/kitt_state.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  group('KittPersonaConfig', () {
    test('builds PT-BR system instruction with driver name and drive mode', () {
      const KittPersonaConfig persona = KittPersonaConfig(
        driverName: 'Carlos',
        languageCode: 'pt-BR',
        sarcasmLevel: 0.8,
      );

      final String prompt = persona.buildSystemInstruction(
        DriveMode.pursuit,
        flagDossiersMarkdown: '# ARQUIVOS CONFIDENCIAIS F.L.A.G.\n\n## Alvo: Bigode\n- Controla o porto.',
      );
      expect(prompt, contains('Carlos'));
      expect(prompt, contains('PURSUIT'));
      expect(prompt, contains('Português do Brasil'));
      expect(prompt, contains('send_flag_transmission_reply'));
      expect(prompt, contains('Confirma o envio?'));
      expect(prompt, contains('[BANCO DE DADOS DE INTELIGÊNCIA DA F.L.A.G.]'));
      expect(prompt, contains('Bigode'));
    });

    test('exposes all expected Gemini Live function declarations', () {
      final List<Map<String, dynamic>> tools = buildKittToolDeclarations();
      final List<dynamic> decls =
          tools.first['functionDeclarations'] as List<dynamic>;
      final Set<String> names = decls
          .map((dynamic e) => (e as Map<String, dynamic>)['name'] as String)
          .toSet();

      expect(
        names,
        containsAll(<String>[
          'set_operation_mode',
          'set_drive_mode',
          'deploy_oil_slick',
          'activate_smoke_screen',
          'trigger_turbo_boost',
          'trigger_micro_jam',
          'activate_ski_mode',
          'run_structural_scan',
          'launch_aux_app',
          'make_phone_call',
          'add_flag_dossier_entry',
          'send_flag_transmission_reply',
          'scan_environment',
          'call_contact',
          'run_vehicle_diagnostics',
          'end_voice_conversation',
          'trigger_system_effect',
        ]),
      );
    });
  });

  group('AudioEngineManager.computeNormalizedRms', () {
    test('returns 0.0 for silence', () {
      final Uint8List silence = Uint8List(200);
      expect(AudioEngineManager.computeNormalizedRms(silence), 0.0);
    });

    test('returns elevated normalized level for loud PCM16 signal', () {
      final ByteData buf = ByteData(200);
      for (int i = 0; i < 100; i++) {
        buf.setInt16(i * 2, i.isEven ? 16000 : -16000, Endian.little);
      }
      final double level =
          AudioEngineManager.computeNormalizedRms(buf.buffer.asUint8List());
      expect(level, greaterThan(0.8));
      expect(level, lessThanOrEqualTo(1.0));
    });

    test('synthesizes valid WAV buffer for Micro Jam interference SFX', () {
      final Uint8List wav = AudioEngineManager.buildInterferenceWavBytes();
      expect(wav.length, greaterThan(44));
      // RIFF....WAVE header
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    });

    test('synthesizes valid WAV buffer for F.L.A.G. commlink beep SFX', () {
      final Uint8List wav = AudioEngineManager.buildCommsBeepWavBytes();
      expect(wav.length, greaterThan(44));
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    });

    test('synthesizes valid WAV buffer for F.L.A.G. transmission sent beep SFX', () {
      final Uint8List wav = AudioEngineManager.buildTransmissionSentBeepWavBytes();
      expect(wav.length, greaterThan(44));
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    });

    test('synthesizes valid WAV buffer for Wake Word HUD activation SFX', () {
      final Uint8List wav = AudioEngineManager.buildWakeWordActivationWavBytes();
      expect(wav.length, greaterThan(44));
      expect(String.fromCharCodes(wav.sublist(0, 4)), 'RIFF');
      expect(String.fromCharCodes(wav.sublist(8, 12)), 'WAVE');
    });
  });

  group('PhoneCallManager', () {
    test('sanitizes formatted phone numbers preserving +, * and #', () {
      expect(
        PhoneCallManager.sanitizePhoneNumber('+55 (11) 98765-4321'),
        '+5511987654321',
      );
      expect(PhoneCallManager.sanitizePhoneNumber('*123#'), '*123#');
    });
  });

  group('AuxSlotConfig & AuxAppsManager', () {
    test('serializes and resolves auxiliary slots by number and label', () {
      const AuxSlotConfig navSlot = AuxSlotConfig(
        slotNumber: 1,
        label: 'NAVEGAÇÃO',
        packageName: 'com.waze',
        appName: 'Waze',
        iconId: 'navigation',
      );
      final AuxSlotConfig restored = AuxSlotConfig.fromJson(navSlot.toJson());
      expect(restored.isConfigured, isTrue);
      expect(restored.packageName, 'com.waze');
      expect(restored.hudIcon, AuxHudIcon.navigation);

      final List<AuxSlotConfig> slots = <AuxSlotConfig>[
        restored,
        const AuxSlotConfig(slotNumber: 2),
        const AuxSlotConfig(slotNumber: 3),
        const AuxSlotConfig(slotNumber: 4),
      ];

      expect(AuxAppsManager.resolveSlot(slots, slotNumber: 1)?.packageName, 'com.waze');
      expect(AuxAppsManager.resolveSlot(slots, query: 'iniciar navegacao')?.slotNumber, 1);
      expect(AuxAppsManager.resolveSlot(slots, query: 'Waze')?.slotNumber, 1);
    });
  });

  group('DriveMode operational modes', () {
    test('parses surveillance, pursuit and normal modes', () {
      expect(DriveMode.fromApiValue('surveillance'), DriveMode.surveillance);
      expect(DriveMode.fromApiValue('pursuit'), DriveMode.pursuit);
      expect(DriveMode.fromApiValue('normal'), DriveMode.normalCruise);
    });
  });

  group('VehicleTelemetryService', () {
    test('detects harsh lateral/longitudinal maneuvers above 4.5 m/s2', () {
      expect(
        VehicleTelemetryService.evaluateLinearAcceleration(
          x: 1.2,
          y: 0.8,
          z: 0.5,
        ),
        isNull,
      );

      final ({String kind, double peakMs2, double gForce})? turn =
          VehicleTelemetryService.evaluateLinearAcceleration(
        x: 5.4,
        y: 0.6,
        z: 0.2,
      );
      expect(turn, isNotNull);
      expect(turn!.kind, 'curva fechada');
      expect(turn.peakMs2, greaterThanOrEqualTo(5.4));

      final ({String kind, double peakMs2, double gForce})? brake =
          VehicleTelemetryService.evaluateLinearAcceleration(
        x: 0.4,
        y: -6.1,
        z: 0.3,
      );
      expect(brake, isNotNull);
      expect(brake!.kind, 'freada ou aceleração brusca');
    });

    test('enforces 45-second cooldown and respects mute toggle', () {
      final VehicleTelemetryService svc = VehicleTelemetryService();
      final DateTime t0 = DateTime(2026, 11, 25, 16, 0, 0);

      final ManeuverEvent? first = svc.processAccelerationSample(
        x: 5.8,
        y: 0.0,
        z: 0.0,
        now: t0,
      );
      expect(first, isNotNull);
      expect(first!.toGeminiSystemEvent(), contains('Manobra brusca detectada'));

      // 20s depois: bloqueado pelo cooldown de 45s
      final ManeuverEvent? blocked = svc.processAccelerationSample(
        x: 6.2,
        y: 0.0,
        z: 0.0,
        now: t0.add(const Duration(seconds: 20)),
      );
      expect(blocked, isNull);

      // 46s depois: permitido novamente
      final ManeuverEvent? allowed = svc.processAccelerationSample(
        x: 6.2,
        y: 0.0,
        z: 0.0,
        now: t0.add(const Duration(seconds: 46)),
      );
      expect(allowed, isNotNull);

      // Silenciado pelo usuário: bloqueado mesmo após 120s
      svc.setAutoCommentsEnabled(false);
      final ManeuverEvent? muted = svc.processAccelerationSample(
        x: 7.0,
        y: 0.0,
        z: 0.0,
        now: t0.add(const Duration(seconds: 120)),
      );
      expect(muted, isNull);
    });
  });

  group('AndroidAutoBridgeService', () {
    test('computes dynamic status subtitles for online, pursuit, mic and gadgets', () {
      expect(
        AndroidAutoBridgeService.computeStatusSubtitle(
          connectionState: LiveConnectionState.ready,
          driveMode: DriveMode.normalCruise,
          isMicActive: false,
          activeGadget: null,
        ),
        'ONLINE - AGUARDANDO COMANDO',
      );
      expect(
        AndroidAutoBridgeService.computeStatusSubtitle(
          connectionState: LiveConnectionState.ready,
          driveMode: DriveMode.pursuit,
          isMicActive: false,
          activeGadget: null,
        ),
        'PURSUIT MODE ENGAGED',
      );
      expect(
        AndroidAutoBridgeService.computeStatusSubtitle(
          connectionState: LiveConnectionState.ready,
          driveMode: DriveMode.normalCruise,
          isMicActive: true,
          activeGadget: null,
        ),
        'OUVINDO... (GEMINI LIVE)',
      );
      expect(
        AndroidAutoBridgeService.computeStatusSubtitle(
          connectionState: LiveConnectionState.ready,
          driveMode: DriveMode.pursuit,
          isMicActive: false,
          activeGadget: GadgetType.turboBoost,
        ),
        'TURBO BOOST ENGAGED',
      );
    });
  });

  group('NotificationFilterManager (F.L.A.G. Comms Filter)', () {
    test('highlights messaging apps and filters only authorized packages when auto-read is on', () async {
      final NotificationFilterManager mgr = NotificationFilterManager();
      final List<IncomingNotificationEvent> received = <IncomingNotificationEvent>[];
      final sub = mgr.incomingNotifications.listen(received.add);

      const InstalledAppEntry wa = InstalledAppEntry(
        name: 'WhatsApp',
        packageName: 'com.whatsapp',
      );
      const InstalledAppEntry maps = InstalledAppEntry(
        name: 'Maps',
        packageName: 'com.google.android.apps.maps',
      );
      const InstalledAppEntry tg = InstalledAppEntry(
        name: 'Telegram',
        packageName: 'org.telegram.messenger',
      );

      expect(NotificationFilterManager.isMessagingApp(wa), isTrue);
      expect(NotificationFilterManager.isMessagingApp(tg), isTrue);
      expect(NotificationFilterManager.isMessagingApp(maps), isFalse);

      final List<InstalledAppEntry> sorted =
          NotificationFilterManager.sortAppsHighlightingMessaging(
        <InstalledAppEntry>[maps, wa, tg],
      );
      expect(sorted.last.packageName, 'com.google.android.apps.maps');

      await mgr.setPackageAllowed('com.whatsapp', true);

      // App não autorizado: ignorado
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.google.android.apps.maps',
          appName: 'Maps',
          title: 'Trânsito',
          text: 'Rota atualizada',
        ),
        isFalse,
      );

      // App autorizado: encaminhado
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: 'Devon',
          text: 'Michael, volte à Fundação.',
        ),
        isTrue,
      );

      // Chave geral silenciada: bloqueado mesmo se autorizado
      await mgr.setAutoReadEnabled(false);
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: 'Bonnie',
          text: 'Diagnóstico pronto.',
        ),
        isFalse,
      );

      await Future<void>.delayed(Duration.zero);
      expect(received.length, 1);
      expect(
        received.first.toGeminiPrompt(),
        contains('[TRANSMISSÃO F.L.A.G. RECEBIDA | Canal: WhatsApp | Remetente: Devon | Conteúdo: Michael, volte à Fundação.]'),
      );
      expect(
        IncomingNotificationEvent.hudBannerTitle,
        'INCOMING TRANSMISSION // F.L.A.G. ENCRYPTED CHANNEL',
      );

      // Rejeita resumo de grupo, texto/título vazio e duplicata dentro da janela
      await mgr.setAutoReadEnabled(true);
      final DateTime t0 = DateTime(2026, 11, 25, 21, 20, 0);
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: 'Grupo F.L.A.G.',
          text: '3 novas mensagens',
          timestamp: t0,
        ),
        isFalse,
      );
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: '',
          text: 'Mensagem sem remetente',
          timestamp: t0,
        ),
        isFalse,
      );
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: 'April',
          text: 'Relatório enviado',
          timestamp: t0,
        ),
        isTrue,
      );
      // Duplicata 2s depois: bloqueada
      expect(
        mgr.processIncomingNotification(
          packageName: 'com.whatsapp',
          appName: 'WhatsApp',
          title: 'April',
          text: 'Relatório enviado',
          timestamp: t0.add(const Duration(seconds: 2)),
        ),
        isFalse,
      );

      await sub.cancel();
      mgr.dispose();
    });

    test('FlagTransmissionQueue queues second message while KITT is speaking and delivers after turnComplete', () {
      bool speaking = false;
      final List<String> deliveredSenders = <String>[];
      final FlagTransmissionQueue queue = FlagTransmissionQueue(
        isBusySpeaking: () => speaking,
        onDeliver: (IncomingNotificationEvent ev) {
          deliveredSenders.add(ev.title);
          speaking = true;
        },
      );

      final IncomingNotificationEvent msg1 = IncomingNotificationEvent(
        packageName: 'com.whatsapp',
        appName: 'WhatsApp',
        title: 'Devon',
        text: 'Primeira transmissão.',
        timestamp: DateTime(2026, 11, 25, 21, 20, 0),
      );
      final IncomingNotificationEvent msg2 = IncomingNotificationEvent(
        packageName: 'org.telegram.messenger',
        appName: 'Telegram',
        title: 'Bonnie',
        text: 'Segunda transmissão.',
        timestamp: DateTime(2026, 11, 25, 21, 20, 1),
      );

      queue.enqueue(msg1);
      expect(deliveredSenders, <String>['Devon']);
      expect(queue.pendingCount, 0);

      // Chega a segunda enquanto KITT ainda fala -> entra na fila
      queue.enqueue(msg2);
      expect(deliveredSenders, <String>['Devon']);
      expect(queue.pendingCount, 1);

      // KITT termina de falar -> entrega automaticamente a segunda
      speaking = false;
      queue.notifySpeechCompleted();
      expect(deliveredSenders, <String>['Devon', 'Bonnie']);
      expect(queue.pendingCount, 0);

      queue.clear();
    });
  });

  group('FlagDossierService (Persistent Markdown Database)', () {
    test('initializes flag_dossiers.md, upserts, appends, parses and deletes entries', () async {
      final Directory tmpDir =
          await Directory.systemTemp.createTemp('kitt_flag_dossiers_test_');
      addTearDown(() async {
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      });

      final FlagDossierService svc = FlagDossierService(
        directoryProvider: () async => tmpDir,
      );

      final String initial = await svc.readRawMarkdown();
      expect(initial, contains('# ARQUIVOS CONFIDENCIAIS F.L.A.G.'));
      expect(FlagDossierService.parseEntries(initial), isEmpty);

      await svc.upsertEntry(
        targetName: 'Bigode',
        details: 'Controla o porto.',
      );
      await svc.upsertEntry(
        targetName: 'Bigode',
        details: 'Usa um sedã preto blindado.',
        appendIfExists: true,
      );

      final String afterUpsert = await svc.readRawMarkdown();
      final List<FlagDossierEntry> entries =
          FlagDossierService.parseEntries(afterUpsert);
      expect(entries.length, 1);
      expect(entries.first.targetName, 'Bigode');
      expect(entries.first.details, contains('Controla o porto.'));
      expect(entries.first.details, contains('sedã preto blindado'));

      final String afterDelete = await svc.deleteEntry('Bigode');
      expect(FlagDossierService.parseEntries(afterDelete), isEmpty);
    });
  });

  group('KittBackupService', () {
    test('formats backup filename as kitturbo_backup_YYYYMMDD.json', () {
      expect(
        KittBackupService.buildBackupFilename(DateTime(2026, 11, 26)),
        'kitturbo_backup_20261126.json',
      );
    });

    test('exports and restores JSON backup (dossiers + typed prefs) and standalone MD', () async {
      final Directory tmpDir =
          await Directory.systemTemp.createTemp('kitt_backup_test_');
      addTearDown(() async {
        if (await tmpDir.exists()) {
          await tmpDir.delete(recursive: true);
        }
      });

      final FlagDossierService dossierSvc =
          FlagDossierService(directoryProvider: () async => tmpDir);
      final KittBackupService backupSvc = KittBackupService(
        dossierService: dossierSvc,
        tempDirectoryProvider: () async => tmpDir,
      );

      final String jsonBackup = KittBackupService.buildBackupJson(
        flagDossiersMarkdown:
            '# ARQUIVOS CONFIDENCIAIS F.L.A.G.\n\n## Alvo: Devon Miles\n- Diretor da F.L.A.G.\n',
        rawPreferences: <String, Object?>{
          'kitt_aux_slots_v1': '[{"slotNumber":1,"label":"NAV","packageName":"com.waze"}]',
          'kitt_notif_auto_read': true,
          'kitt_notif_allowed_pkgs': <String>['com.whatsapp', 'org.telegram.messenger'],
        },
        now: DateTime(2026, 11, 26),
      );

      expect(jsonBackup, contains('net.carlosamorim.kitturbo'));
      expect(jsonBackup, contains('Devon Miles'));
      expect(jsonBackup, contains('kitt_aux_slots_v1'));

      // Testa restauração de arquivo .md avulso
      final KittBackupRestoreResult mdRes = await backupSvc.restoreFromContent(
        content: '# ARQUIVOS CONFIDENCIAIS F.L.A.G.\n\n## Alvo: Bonnie\n- Engenheira chefe.\n',
        fileName: 'meus_dossies.md',
      );
      expect(mdRes.isFullJsonBackup, isFalse);
      expect(mdRes.restoredPrefsCount, 0);
      expect(await dossierSvc.readRawMarkdown(), contains('Bonnie'));
    });
  });

  group('GeminiLiveClient auto-reconnect policy', () {
    test('uses exponential backoff capped at 30 seconds', () {
      expect(GeminiLiveClient.computeBackoffDelay(0), const Duration(seconds: 2));
      expect(GeminiLiveClient.computeBackoffDelay(1), const Duration(seconds: 4));
      expect(GeminiLiveClient.computeBackoffDelay(2), const Duration(seconds: 8));
      expect(GeminiLiveClient.computeBackoffDelay(3), const Duration(seconds: 16));
      expect(GeminiLiveClient.computeBackoffDelay(4), const Duration(seconds: 30));
      expect(GeminiLiveClient.computeBackoffDelay(6), const Duration(seconds: 30));
    });

    test('blocks auto-reconnect on auth/policy errors but allows idle timeouts', () {
      expect(GeminiLiveClient.isNonRecoverableCloseCode(1000, ''), isFalse);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(1001, 'Going away'), isFalse);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(1006, null), isFalse);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(1008, 'Policy violation'), isTrue);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(1007, 'Invalid payload'), isTrue);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(null, 'API key not valid'), isTrue);
      expect(GeminiLiveClient.isNonRecoverableCloseCode(null, 'Quota exceeded'), isTrue);
    });
  });

  group('FlagMissionService', () {
    test('applies hybrid tag filter and cleans tag for natural speech', () {
      // Tag desativada: qualquer evento passa
      expect(
        FlagMissionService.matchesHybridFilter(
          title: 'Reunião de Diretoria',
          requireTag: false,
          tag: '#flag',
        ),
        isTrue,
      );

      // Tag ativada: exige #flag (case-insensitive) no título ou descrição
      expect(
        FlagMissionService.matchesHybridFilter(
          title: 'Reunião de Diretoria',
          description: 'Assunto comum',
          requireTag: true,
          tag: '#flag',
        ),
        isFalse,
      );
      expect(
        FlagMissionService.matchesHybridFilter(
          title: 'Interceptar comboio #FLAG',
          requireTag: true,
          tag: '#flag',
        ),
        isTrue,
      );
      expect(
        FlagMissionService.matchesHybridFilter(
          title: 'Encontro com Devon',
          description: 'Prioridade máxima #Flag',
          requireTag: true,
          tag: '#flag',
        ),
        isTrue,
      );

      // Limpeza da tag para narração natural
      expect(
        FlagMissionService.cleanTitleForSpeech('Interceptar comboio #FLAG', '#flag'),
        'Interceptar comboio',
      );
      expect(
        FlagMissionService.cleanTitleForSpeech('#flag - Reunião com Bonnie', '#flag'),
        'Reunião com Bonnie',
      );
    });

    test('detects 15-minute proximity window and formats dedup keys', () {
      final DateTime now = DateTime(2026, 11, 27, 9, 0);
      final DateTime in10Min = DateTime(2026, 11, 27, 9, 10);
      final DateTime in25Min = DateTime(2026, 11, 27, 9, 25);

      expect(FlagMissionService.isWithinProximityWindow(in10Min, now), isTrue);
      expect(FlagMissionService.isWithinProximityWindow(in25Min, now), isFalse);

      final FlagMissionItem item = FlagMissionItem(
        eventId: 'ev42',
        rawTitle: 'Briefing #flag',
        cleanTitle: 'Briefing',
        description: '',
        startTime: in10Min,
        calendarId: 'cal1',
        calendarName: 'Trabalho',
      );
      expect(item.briefedKey, 'ev42_${in10Min.millisecondsSinceEpoch}_briefed');
      expect(item.upcomingKey, 'ev42_${in10Min.millisecondsSinceEpoch}_upcoming');
    });

    test('formats storage title with hybrid tag, parses recurrence and date-time context', () {
      expect(
        FlagMissionService.formatTitleForStorage(
          'Reunião com Devon',
          requireTag: true,
          tag: '#flag',
        ),
        'Reunião com Devon #flag',
      );
      expect(
        FlagMissionService.formatTitleForStorage(
          'Reunião #FLAG',
          requireTag: true,
          tag: '#flag',
        ),
        'Reunião #FLAG',
      );
      expect(
        FlagMissionService.formatTitleForStorage(
          'Reunião com Devon',
          requireTag: false,
          tag: '#flag',
        ),
        'Reunião com Devon',
      );

      expect(FlagMissionService.parseRecurrenceRule('DAILY'), isNotNull);
      expect(FlagMissionService.parseRecurrenceRule('WEEKLY'), isNotNull);
      expect(FlagMissionService.parseRecurrenceRule('MONTHLY'), isNotNull);
      expect(FlagMissionService.parseRecurrenceRule('NONE'), isNull);

      final String dtCtx = FlagMissionService.buildCurrentDateTimeContext(
        DateTime(2026, 11, 27, 7, 51),
      );
      expect(dtCtx, contains('Sexta-feira'));
      expect(dtCtx, contains('27/11/2026'));
      expect(dtCtx, contains('2026-11-27T07:51:00'));
    });
  });

  group('HomeController anti-repeat & tool-call echo suppression', () {
    test('suppresses Gemini toolCall echo after manual dashboard button press and deduplicates call IDs', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const List<String> mockedChannels = <String>[
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers',
        'com.llfbandit.record/messages',
        'com.kitt.project/android_auto',
      ];
      for (final String ch in mockedChannels) {
        messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
      }
      addTearDown(() {
        for (final String ch in mockedChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(ch), null);
        }
      });

      final HomeController ctrl = HomeController();

      // 1. Toque manual em TURBO BOOST
      ctrl.activateGadget(GadgetType.turboBoost, announceToGemini: true);
      expect(ctrl.gadgetRunId, 1);

      // 2. Simula Gemini ecoando trigger_turbo_boost logo após o toque manual
      final Map<String, dynamic> echoRes = await ctrl.handleToolCallForTest(
        const GeminiToolCall(
          id: 'call_echo_1',
          name: 'trigger_turbo_boost',
          args: <String, dynamic>{},
        ),
      );
      expect(echoRes['status'], 'already_executed_by_panel');
      expect(ctrl.gadgetRunId, 1);

      // 3. Simula toque manual em P1 seguido de eco trigger_system_effect('p1')
      ctrl.triggerDashboardButton('p1');
      final Map<String, dynamic> dashEchoRes = await ctrl.handleToolCallForTest(
        const GeminiToolCall(
          id: 'call_echo_2',
          name: 'trigger_system_effect',
          args: <String, dynamic>{'effect': 'p1'},
        ),
      );
      expect(dashEchoRes['status'], 'already_executed_by_panel');

      // 4. Simula duplicação do mesmo call.id pelo WebSocket
      final Map<String, dynamic> dupRes = await ctrl.handleToolCallForTest(
        const GeminiToolCall(
          id: 'call_echo_2',
          name: 'trigger_system_effect',
          args: <String, dynamic>{'effect': 'p1'},
        ),
      );
      expect(dupRes['status'], 'duplicate_call_ignored');

      ctrl.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });

  group('GeminiLiveClient protocol safety (1007 CONTENT_TYPE_AUDIO)', () {
    test('buffers silent contexts into next complete turn and filters thought parts', () async {
      final GeminiLiveClient client = GeminiLiveClient();
      final List<String> transcripts = <String>[];
      final sub = client.transcripts.listen(transcripts.add);

      // Contexto silencioso acumulado e mesclado no próximo turno completo
      client.sendSilentContext('[MODO SURVEILLANCE]');
      final String merged = client.consumeSilentContextsForTest('Confirme o modo.');
      expect(merged, contains('[MODO SURVEILLANCE]'));
      expect(merged, contains('Confirme o modo.'));
      // Fila de contexto silencioso foi limpa após consumo
      expect(client.consumeSilentContextsForTest('Próximo'), 'Próximo');

      // Parte com thought: true deve ser ignorada; outputTranscription deve ser emitida
      client.handleIncomingMessageForTest(
        '{"serverContent":{"modelTurn":{"parts":[{"thought":true,"text":"**Confirming Key Data Points**"}]},"outputTranscription":{"text":"Modo Vigilância ativado, Michael."},"turnComplete":true}}',
      );
      await Future<void>.delayed(Duration.zero);
      expect(transcripts, <String>['Modo Vigilância ativado, Michael.']);

      await sub.cancel();
      await client.dispose();
    });
  });

  group('WakeWordService & Exclusive Mic Anti-Conflict', () {
    test('matches phonetic wake word variations in pt_BR and en_US and rejects false positives', () {
      expect(WakeWordService.matchesWakeWord('KITT'), isTrue);
      expect(WakeWordService.matchesWakeWord('Ei KITT'), isTrue);
      expect(WakeWordService.matchesWakeWord('ei kit ativa o turbo'), isTrue);
      expect(WakeWordService.matchesWakeWord('quitte, qual a velocidade?'), isTrue);
      expect(WakeWordService.matchesWakeWord('Hey Kit'), isTrue);
      expect(WakeWordService.matchesWakeWord('K.I.T.T. está online?'), isTrue);
      expect(WakeWordService.matchesWakeWord('quiti'), isTrue);

      expect(WakeWordService.matchesWakeWord(''), isFalse);
      expect(WakeWordService.matchesWakeWord('arquitetura moderna'), isFalse);
      expect(WakeWordService.matchesWakeWord('mosquito na estrada'), isFalse);
      expect(WakeWordService.matchesWakeWord('kitnet no centro'), isFalse);
    });

    test('resolves preferred locale between pt_BR and en_US', () {
      const List<String> locales = <String>['es_ES', 'en_US', 'pt_BR'];
      expect(WakeWordService.resolveLocaleId(locales, 'pt-BR'), 'pt_BR');
      expect(WakeWordService.resolveLocaleId(locales, 'en-US'), 'en_US');
      expect(
        WakeWordService.resolveLocaleId(const <String>['en_US'], 'pt-BR'),
        'en_US',
      );
    });

    test('restarts silently on timeout, stops immediately on partial wake word, and resumes after live session', () async {
      final _FakeSpeechBackend backend = _FakeSpeechBackend();
      final WakeWordService svc = WakeWordService(
        backend: backend,
        requestMicPermission: () async => true,
        hardwareReleaseDelay: Duration.zero,
        normalRestartDelay: const Duration(milliseconds: 20),
        errorRestartDelay: const Duration(milliseconds: 30),
      );

      final List<String> detected = <String>[];
      final sub = svc.onWakeWordDetected.listen(detected.add);

      final bool enabled = await svc.enable();
      expect(enabled, isTrue);
      expect(svc.status.value, WakeWordStatus.standbyListening);
      expect(backend.listenCount, 1);
      expect(backend.lastLocaleId, 'pt_BR');

      // Simula timeout silencioso do SpeechRecognizer -> deve reiniciar automaticamente
      backend.simulateStatus('done');
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(backend.listenCount, 2);
      expect(svc.status.value, WakeWordStatus.standbyListening);

      // Simula erro transitório de timeout -> também reinicia sem falhar
      backend.simulateError('error_speech_timeout', false);
      await Future<void>.delayed(const Duration(milliseconds: 50));
      expect(backend.listenCount, 3);

      // Simula resultado parcial contendo "ei kit" -> para imediatamente e emite wake
      backend.simulatePartialResult('ei kit');
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(backend.isListening, isFalse);
      expect(svc.status.value, WakeWordStatus.suspendedForLive);
      expect(detected, <String>['ei kit']);

      // Reativa após fim da sessão Live API
      await svc.resumeAfterLiveSession();
      expect(backend.isListening, isTrue);
      expect(svc.status.value, WakeWordStatus.standbyListening);
      expect(backend.listenCount, 4);

      await sub.cancel();
      await svc.dispose();
    });

    test('HomeController dismisses scanner, activates mic exclusively, and re-enables wake word on silence timeout', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const List<String> mockedChannels = <String>[
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers',
        'com.llfbandit.record/messages',
        'com.kitt.project/android_auto',
      ];
      for (final String ch in mockedChannels) {
        messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
      }
      addTearDown(() {
        for (final String ch in mockedChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(ch), null);
        }
      });

      final _FakeSpeechBackend backend = _FakeSpeechBackend();
      final WakeWordService wakeSvc = WakeWordService(
        backend: backend,
        requestMicPermission: () async => true,
        hardwareReleaseDelay: Duration.zero,
        normalRestartDelay: const Duration(milliseconds: 20),
      );
      final _FakeMicStreamManager fakeMic = _FakeMicStreamManager();
      final _FakeGeminiLiveClient fakeLive = _FakeGeminiLiveClient();

      final HomeController ctrl = HomeController(
        liveClient: fakeLive,
        micManager: fakeMic,
        wakeWordService: wakeSvc,
        micSilenceTimeout: const Duration(milliseconds: 80),
      );

      // Liga a preferência hands-free e salva no SharedPreferences
      await ctrl.setWakeWordEnabled(true);
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getBool(HomeController.wakeWordEnabledPrefKey), isTrue);
      expect(backend.isListening, isTrue);

      // Ativa Modo Stand-by / Scanner
      ctrl.setStandbyScannerActive(true);
      expect(ctrl.isStandbyScannerActive, isTrue);

      // Detecta "KITT" em resultado parcial
      backend.simulatePartialResult('kitt');
      await Future<void>.delayed(const Duration(milliseconds: 30));

      // WakeWord parou, Scanner recolheu e Mic Live API ativou sem disputa de hardware
      expect(backend.isListening, isFalse);
      expect(ctrl.isStandbyScannerActive, isFalse);
      expect(ctrl.isMicActive, isTrue);
      expect(fakeMic.isRecording, isTrue);

      // Aguarda timeout de silêncio (80ms neste teste, 15s em produção)
      await Future<void>.delayed(const Duration(milliseconds: 120));

      // Microfone Live API foi liberado e WakeWordService foi reativado automaticamente
      expect(ctrl.isMicActive, isFalse);
      expect(fakeMic.isRecording, isFalse);
      expect(backend.isListening, isTrue);
      expect(wakeSvc.status.value, WakeWordStatus.standbyListening);

      ctrl.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });

  group('ObdTelemetryService (ELM327 Bluetooth OBD-II)', () {
    test('parses ELM327 Mode 01 PIDs, AT RV voltage and Mode 03 DTC codes', () {
      // RPM: 41 0C 1A F8 => ((0x1A * 256) + 0xF8) / 4 = 1726 RPM
      expect(ObdProtocolParser.parseRpm('41 0C 1A F8'), 1726);
      // Velocidade: 41 0D 5A => 90 km/h
      expect(ObdProtocolParser.parseSpeedKmh('41 0D 5A'), 90);
      // Temperatura: 41 05 87 => 135 - 40 = 95 °C
      expect(ObdProtocolParser.parseCoolantTempC('41 05 87'), 95);
      // Carga do Motor: 41 04 7F => (127 * 100) / 255 ≈ 49.8%
      expect(
        ObdProtocolParser.parseEngineLoadPct('41 04 7F'),
        closeTo(49.8, 0.2),
      );
      // Voltagem: AT RV => 14.2V
      expect(ObdProtocolParser.parseBatteryVoltage('14.2V'), 14.2);
      expect(ObdProtocolParser.parseBatteryVoltage('11.5 V'), 11.5);

      // DTCs Modo 03: 43 01 71 03 00 => P0171, P0300
      expect(
        ObdProtocolParser.parseDtcCodes('43 01 71 03 00'),
        <String>['P0171', 'P0300'],
      );
      // Sem falhas
      expect(ObdProtocolParser.parseDtcCodes('NO DATA'), isEmpty);
      expect(ObdProtocolParser.parseDtcCodes('43 00 00'), isEmpty);
    });

    test('initializes ELM327, persists MAC, polls PIDs, enforces 60s alert cooldown and serves run_vehicle_diagnostics', () async {
      TestWidgetsFlutterBinding.ensureInitialized();
      SharedPreferences.setMockInitialValues(<String, Object>{});
      final TestDefaultBinaryMessenger messenger =
          TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
      const List<String> mockedChannels = <String>[
        'xyz.luan/audioplayers.global',
        'xyz.luan/audioplayers',
        'com.llfbandit.record/messages',
        'com.kitt.project/android_auto',
      ];
      for (final String ch in mockedChannels) {
        messenger.setMockMethodCallHandler(MethodChannel(ch), (_) async => null);
      }
      addTearDown(() {
        for (final String ch in mockedChannels) {
          messenger.setMockMethodCallHandler(MethodChannel(ch), null);
        }
      });

      final _FakeObdTransportBackend obdBackend = _FakeObdTransportBackend();
      final ObdTelemetryService obdSvc = ObdTelemetryService(
        backend: obdBackend,
        requestBluetoothPermissions: () async => true,
        pollInterval: Duration.zero,
        initStepDelay: Duration.zero,
        alertCooldown: const Duration(seconds: 60),
      );

      final List<ObdAlertEvent> alerts = <ObdAlertEvent>[];
      final sub = obdSvc.alertStream.listen(alerts.add);

      final HomeController ctrl = HomeController(
        liveClient: _FakeGeminiLiveClient(),
        micManager: _FakeMicStreamManager(),
        obdService: obdSvc,
      );

      const ObdBluetoothDevice adapter = ObdBluetoothDevice(
        name: 'OBDII ELM327 v1.5',
        address: '00:1D:A5:68:98:8B',
      );
      final bool connected = await ctrl.connectObdDevice(adapter);
      expect(connected, isTrue);
      expect(ctrl.isObdConnected, isTrue);
      expect(obdBackend.sentCommands, containsAllInOrder(<String>['ATZ', 'ATE0', 'ATSP0']));

      // MAC salvo no SharedPreferences para reconexão automática
      final SharedPreferences prefs = await SharedPreferences.getInstance();
      expect(prefs.getString(ObdTelemetryService.savedMacPrefKey), adapter.address);

      // Polling alimenta RPM e velocidade reais no HUD do HomeController
      final DateTime t0 = DateTime(2026, 11, 30, 9, 30, 0);
      await obdSvc.pollOnce(now: t0);
      expect(ctrl.rpmValue, 4800); // 41 0C 4B 00 => 4800 RPM (> 4500 dispara alerta)
      expect(ctrl.displaySpeedKmh, 112); // 41 0D 70 => 112 km/h
      expect(ctrl.obdSnapshot.coolantTempC, 108); // 41 05 94 => 108°C (> 105 dispara alerta)
      expect(ctrl.obdSnapshot.batteryVoltage, 11.4); // < 11.8V dispara alerta

      await Future<void>.delayed(Duration.zero);
      expect(alerts.map((ObdAlertEvent a) => a.code).toSet(), <String>{
        'high_temp',
        'low_voltage',
        'high_rpm',
      });

      // 30s depois: cooldown de 60s bloqueia alertas repetidos
      final List<ObdAlertEvent> blocked = obdSvc.evaluateProactiveAlerts(
        ctrl.obdSnapshot,
        now: t0.add(const Duration(seconds: 30)),
      );
      expect(blocked, isEmpty);

      // 65s depois: cooldown expirado, permite emitir novamente
      final List<ObdAlertEvent> allowed = obdSvc.evaluateProactiveAlerts(
        ctrl.obdSnapshot,
        now: t0.add(const Duration(seconds: 65)),
      );
      expect(allowed.length, 3);

      // Ferramenta Gemini Live run_vehicle_diagnostics() lê valores reais + DTCs (Modo 03)
      final Map<String, dynamic> diagRes = await ctrl.handleToolCallForTest(
        const GeminiToolCall(
          id: 'call_diag_1',
          name: 'run_vehicle_diagnostics',
          args: <String, dynamic>{},
        ),
      );
      expect(diagRes['status'], 'ok');
      expect(diagRes['source'], 'obd2_elm327');
      expect(diagRes['coolant_temp_c'], 108);
      expect(diagRes['battery_voltage_v'], 11.4);
      expect(diagRes['dtc_codes'], <String>['P0300']);

      // Ao desconectar OBD-II, volta automaticamente ao fallback (sem dados OBD)
      await ctrl.disconnectObd();
      expect(ctrl.isObdConnected, isFalse);
      expect(ctrl.rpmValue, isNot(4800));

      await sub.cancel();
      ctrl.dispose();
      await Future<void>.delayed(const Duration(milliseconds: 20));
    });
  });
}

class _FakeObdTransportBackend implements ObdTransportBackend {
  bool _connected = false;
  final List<String> sentCommands = <String>[];

  @override
  bool get isConnected => _connected;

  @override
  Future<List<ObdBluetoothDevice>> getPairedDevices() async =>
      const <ObdBluetoothDevice>[
        ObdBluetoothDevice(
          name: 'OBDII ELM327 v1.5',
          address: '00:1D:A5:68:98:8B',
        ),
      ];

  @override
  Future<bool> connect(ObdBluetoothDevice device) async {
    _connected = true;
    return true;
  }

  @override
  Future<String> sendCommand(
    String command, {
    Duration timeout = const Duration(milliseconds: 2000),
  }) async {
    sentCommands.add(command);
    return switch (command) {
      'ATZ' => 'ELM327 v1.5',
      'ATE0' || 'ATL0' || 'ATSP0' => 'OK',
      '010C' => '41 0C 4B 00', // 4800 RPM
      '010D' => '41 0D 70', // 112 km/h
      '0105' => '41 05 94', // 148 - 40 = 108 °C
      '0104' => '41 04 99', // ~60% carga
      'AT RV' => '11.4V',
      '03' => '43 03 00', // P0300
      _ => 'NO DATA',
    };
  }

  @override
  Future<void> disconnect() async {
    _connected = false;
  }
}

class _FakeSpeechBackend implements SpeechRecognizerBackend {
  bool _listening = false;
  int listenCount = 0;
  String? lastLocaleId;
  void Function(String status)? _onStatus;
  void Function(String errorMsg, bool permanent)? _onError;
  void Function(String recognizedWords, bool finalResult)? _onResult;

  @override
  bool get isListening => _listening;

  @override
  Future<bool> initialize({
    required void Function(String status) onStatus,
    required void Function(String errorMsg, bool permanent) onError,
  }) async {
    _onStatus = onStatus;
    _onError = onError;
    return true;
  }

  @override
  Future<List<String>> locales() async => const <String>['pt_BR', 'en_US'];

  @override
  Future<void> listen({
    required String? localeId,
    required void Function(String recognizedWords, bool finalResult) onResult,
    required Duration listenFor,
    required Duration pauseFor,
  }) async {
    listenCount++;
    lastLocaleId = localeId;
    _onResult = onResult;
    _listening = true;
  }

  @override
  Future<void> stop() async {
    _listening = false;
  }

  @override
  Future<void> cancel() async {
    _listening = false;
  }

  void simulatePartialResult(String words) {
    _onResult?.call(words, false);
  }

  void simulateStatus(String status) {
    if (status == 'done' || status == 'notListening') {
      _listening = false;
    }
    _onStatus?.call(status);
  }

  void simulateError(String msg, bool permanent) {
    _listening = false;
    _onError?.call(msg, permanent);
  }
}

class _FakeMicStreamManager extends MicStreamManager {
  bool _fakeRecording = false;

  @override
  bool get isRecording => _fakeRecording;

  @override
  Future<bool> startStreaming(void Function(Uint8List pcm16kChunk) onChunk) async {
    _fakeRecording = true;
    return true;
  }

  @override
  Future<void> stopStreaming() async {
    _fakeRecording = false;
    micLevel.value = 0.0;
  }

  @override
  Future<void> dispose() async {
    _fakeRecording = false;
    micLevel.dispose();
  }
}

class _FakeGeminiLiveClient extends GeminiLiveClient {
  @override
  bool get isReady => true;

  @override
  Future<void> connect({
    required String apiKey,
    required String model,
    required KittPersonaConfig persona,
    required DriveMode currentMode,
    List<AuxSlotConfig> auxSlots = const <AuxSlotConfig>[],
    String flagDossiersMarkdown = '',
    bool resetResumption = false,
  }) async {
    handleIncomingMessageForTest('{"setupComplete":{}}');
  }
}
