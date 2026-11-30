import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:speech_to_text/speech_recognition_error.dart';
import 'package:speech_to_text/speech_recognition_result.dart';
import 'package:speech_to_text/speech_to_text.dart';

/// Estado operacional do serviço de escuta por palavra-chave (Wake Word).
enum WakeWordStatus {
  /// Desativado pelo usuário nas configurações ou no painel.
  disabled,

  /// Escutando silenciosamente em segundo plano aguardando "KITT" / "Ei KITT".
  standbyListening,

  /// Temporariamente suspenso enquanto a Gemini Live API usa o microfone.
  suspendedForLive,

  /// Indisponível (sem permissão de microfone ou serviço de reconhecimento ausente).
  unavailable,
}

/// Abstração do motor de reconhecimento de fala para permitir testes unitários
/// determinísticos sem depender do canal nativo Android/iOS.
abstract class SpeechRecognizerBackend {
  bool get isListening;

  Future<bool> initialize({
    required void Function(String status) onStatus,
    required void Function(String errorMsg, bool permanent) onError,
  });

  Future<List<String>> locales();

  Future<void> listen({
    required String? localeId,
    required void Function(String recognizedWords, bool finalResult) onResult,
    required Duration listenFor,
    required Duration pauseFor,
  });

  Future<void> stop();

  Future<void> cancel();
}

/// Implementação padrão usando o pacote `speech_to_text` em modo silencioso
/// (`partialResults: true`, sem pop-ups nativos).
class SpeechToTextBackend implements SpeechRecognizerBackend {
  SpeechToTextBackend({SpeechToText? speech})
      : _speech = speech ?? SpeechToText();

  final SpeechToText _speech;

  @override
  bool get isListening => _speech.isListening;

  @override
  Future<bool> initialize({
    required void Function(String status) onStatus,
    required void Function(String errorMsg, bool permanent) onError,
  }) {
    return _speech.initialize(
      onStatus: onStatus,
      onError: (SpeechRecognitionError err) {
        onError(err.errorMsg, err.permanent);
      },
      debugLogging: false,
      finalTimeout: const Duration(milliseconds: 800),
    );
  }

  @override
  Future<List<String>> locales() async {
    try {
      final List<LocaleName> list = await _speech.locales();
      return list.map((LocaleName l) => l.localeId).toList(growable: false);
    } catch (_) {
      return const <String>[];
    }
  }

  @override
  Future<void> listen({
    required String? localeId,
    required void Function(String recognizedWords, bool finalResult) onResult,
    required Duration listenFor,
    required Duration pauseFor,
  }) async {
    await _speech.listen(
      onResult: (SpeechRecognitionResult result) {
        onResult(result.recognizedWords, result.finalResult);
      },
      listenOptions: SpeechListenOptions(
        localeId: localeId,
        listenFor: listenFor,
        pauseFor: pauseFor,
        listenMode: ListenMode.dictation,
        partialResults: true,
        cancelOnError: false,
        autoPunctuation: false,
        enableHapticFeedback: false,
      ),
    );
  }

  @override
  Future<void> stop() => _speech.stop();

  @override
  Future<void> cancel() => _speech.cancel();
}

/// Serviço de escuta contínua silenciosa para ativação hands-free do K.i.t.Turbo
/// ao detectar "KITT", "Ei KITT" e variações fonéticas em `pt_BR` e `en_US`.
///
/// Projetado para uso exclusivo do microfone em coordenação com o `MicStreamManager`:
/// - Ao detectar a palavra-chave nos resultados parciais, cancela imediatamente o
///   reconhecimento nativo e libera o hardware antes de emitir o evento de ativação.
/// - Reinicia automaticamente em silêncio ao atingir timeout do `SpeechRecognizer`
///   sem exibir pop-ups nem mensagens de erro transitórias.
class WakeWordService {
  WakeWordService({
    SpeechRecognizerBackend? backend,
    Future<bool> Function()? requestMicPermission,
    this.hardwareReleaseDelay = const Duration(milliseconds: 220),
    this.normalRestartDelay = const Duration(milliseconds: 350),
    this.errorRestartDelay = const Duration(milliseconds: 1200),
    this.listenFor = const Duration(seconds: 30),
    this.pauseFor = const Duration(seconds: 5),
  })  : _backend = backend ?? SpeechToTextBackend(),
        _requestMicPermission =
            requestMicPermission ?? _defaultRequestMicPermission;

  final SpeechRecognizerBackend _backend;
  final Future<bool> Function() _requestMicPermission;
  final Duration hardwareReleaseDelay;
  final Duration normalRestartDelay;
  final Duration errorRestartDelay;
  final Duration listenFor;
  final Duration pauseFor;

  final ValueNotifier<WakeWordStatus> status =
      ValueNotifier<WakeWordStatus>(WakeWordStatus.disabled);

  final StreamController<String> _wakeController =
      StreamController<String>.broadcast();

  Stream<String> get onWakeWordDetected => _wakeController.stream;

  bool _enabled = false;
  bool _suspendedForLive = false;
  bool _initialized = false;
  bool _disposed = false;
  bool _startingCycle = false;
  bool _triggerInFlight = false;
  String _preferredLanguage = 'pt_BR';
  List<String> _availableLocales = const <String>[];
  String? _resolvedLocaleId;
  Timer? _restartTimer;
  DateTime? _lastTriggerAt;

  static const Duration _triggerCooldown = Duration(milliseconds: 2200);

  bool get isEnabled => _enabled;
  bool get isSuspendedForLive => _suspendedForLive;
  bool get isActivelyListening =>
      status.value == WakeWordStatus.standbyListening;
  String? get resolvedLocaleId => _resolvedLocaleId;

  static Future<bool> _defaultRequestMicPermission() async {
    try {
      final PermissionStatus perm = await Permission.microphone.request();
      return perm.isGranted;
    } catch (_) {
      return false;
    }
  }

  /// Normaliza uma transcrição removendo acentos, pontuações e espaços extras.
  static String normalizeTranscript(String raw) {
    String s = raw.toLowerCase().trim();
    if (s.isEmpty) return '';

    const Map<String, String> accents = <String, String>{
      'á': 'a',
      'à': 'a',
      'â': 'a',
      'ã': 'a',
      'ä': 'a',
      'é': 'e',
      'è': 'e',
      'ê': 'e',
      'ë': 'e',
      'í': 'i',
      'ì': 'i',
      'î': 'i',
      'ï': 'i',
      'ó': 'o',
      'ò': 'o',
      'ô': 'o',
      'õ': 'o',
      'ö': 'o',
      'ú': 'u',
      'ù': 'u',
      'û': 'u',
      'ü': 'u',
      'ç': 'c',
    };
    final StringBuffer sb = StringBuffer();
    for (int i = 0; i < s.length; i++) {
      final String ch = s[i];
      sb.write(accents[ch] ?? ch);
    }
    s = sb.toString();

    // Preserva sigla pontuada "k.i.t.t." como "kitt" antes de limpar pontuação.
    s = s.replaceAll(RegExp(r'\bk\.?\s*i\.?\s*t\.?\s*t\.?\b'), 'kitt');
    s = s.replaceAll(RegExp(r'[^a-z0-9\s]'), ' ');
    s = s.replaceAll(RegExp(r'\s+'), ' ').trim();
    return s;
  }

  /// Verifica se o texto parcial/final contém a palavra-chave "KITT" ou
  /// variações fonéticas comuns em `pt_BR` e `en_US`.
  static final RegExp _wakeWordPattern = RegExp(
    r'\b(?:'
    r'(?:ei|hey|oi|ok|fala|alo)\s+(?:kitt|kit|quitte|quitt|quiti|kitte|kitti|kite)|'
    r'kitt|kit|quitte|quitt|quiti|kitte|kitti|kite'
    r')\b',
  );

  static bool matchesWakeWord(String rawText) {
    final String normalized = normalizeTranscript(rawText);
    if (normalized.isEmpty) return false;
    return _wakeWordPattern.hasMatch(normalized);
  }

  /// Seleciona o melhor `localeId` suportado entre `pt_BR` e `en_US` com base
  /// na preferência atual do usuário e nos idiomas instalados no dispositivo.
  static String? resolveLocaleId(
    List<String> availableLocales,
    String preferredLanguage,
  ) {
    if (availableLocales.isEmpty) {
      final String normPref = preferredLanguage.replaceAll('-', '_');
      if (normPref.toLowerCase().startsWith('en')) return 'en_US';
      return 'pt_BR';
    }

    String norm(String id) => id.replaceAll('-', '_').toLowerCase();
    final bool preferEn = norm(preferredLanguage).startsWith('en');
    final List<String> priority = preferEn
        ? <String>['en_us', 'pt_br']
        : <String>['pt_br', 'en_us'];

    for (final String target in priority) {
      for (final String loc in availableLocales) {
        if (norm(loc) == target) return loc;
      }
    }

    final List<String> prefixPriority =
        preferEn ? <String>['en', 'pt'] : <String>['pt', 'en'];
    for (final String prefix in prefixPriority) {
      for (final String loc in availableLocales) {
        if (norm(loc).startsWith(prefix)) return loc;
      }
    }

    return availableLocales.first;
  }

  /// Atualiza o idioma preferido (`pt-BR` / `en-US`) usado na escuta de wake word.
  void setPreferredLanguage(String languageCode) {
    _preferredLanguage = languageCode;
    _resolvedLocaleId = resolveLocaleId(_availableLocales, _preferredLanguage);
  }

  /// Ativa a escuta contínua silenciosa por palavra-chave.
  /// Se [startSuspended] for `true` (ex.: microfone da Live API já está aberto),
  /// habilita o serviço mas aguarda `resumeAfterLiveSession()` para abrir o hardware.
  Future<bool> enable({bool startSuspended = false}) async {
    if (_disposed) return false;
    _enabled = true;
    _suspendedForLive = startSuspended;

    final bool granted = await _requestMicPermission();
    if (!granted) {
      _enabled = false;
      _setStatus(WakeWordStatus.unavailable);
      return false;
    }

    if (!_initialized) {
      try {
        _initialized = await _backend.initialize(
          onStatus: _handleStatus,
          onError: _handleError,
        );
      } catch (_) {
        _initialized = false;
      }
      if (!_initialized) {
        _enabled = false;
        _setStatus(WakeWordStatus.unavailable);
        return false;
      }
      _availableLocales = await _backend.locales();
      _resolvedLocaleId =
          resolveLocaleId(_availableLocales, _preferredLanguage);
    }

    if (_suspendedForLive) {
      _setStatus(WakeWordStatus.suspendedForLive);
      return true;
    }

    await _startListeningCycle();
    return true;
  }

  /// Desativa completamente a escuta por palavra-chave e libera o microfone.
  Future<void> disable() async {
    _enabled = false;
    _suspendedForLive = false;
    _triggerInFlight = false;
    _restartTimer?.cancel();
    _restartTimer = null;
    await _stopBackendSafely();
    _setStatus(WakeWordStatus.disabled);
  }

  /// Suspende imediatamente o reconhecimento de palavra-chave e libera o
  /// microfone antes que a Gemini Live API abra o stream PCM.
  Future<void> suspendForLiveSession() async {
    _restartTimer?.cancel();
    _restartTimer = null;
    final bool wasListening =
        _backend.isListening || status.value == WakeWordStatus.standbyListening;
    _suspendedForLive = true;
    if (_enabled) {
      _setStatus(WakeWordStatus.suspendedForLive);
    }
    await _stopBackendSafely();
    if (wasListening && hardwareReleaseDelay > Duration.zero) {
      await Future<void>.delayed(hardwareReleaseDelay);
    }
  }

  /// Reativa automaticamente a escuta silenciosa após o microfone da Gemini Live
  /// API ser encerrado e liberado.
  Future<void> resumeAfterLiveSession() async {
    if (_disposed) return;
    _suspendedForLive = false;
    _triggerInFlight = false;
    if (!_enabled) {
      _setStatus(WakeWordStatus.disabled);
      return;
    }
    if (hardwareReleaseDelay > Duration.zero) {
      await Future<void>.delayed(hardwareReleaseDelay);
    }
    if (_disposed || !_enabled || _suspendedForLive) return;
    await _startListeningCycle();
  }

  Future<void> _startListeningCycle() async {
    if (_disposed ||
        !_enabled ||
        _suspendedForLive ||
        _startingCycle ||
        _triggerInFlight) {
      return;
    }
    if (!_initialized) return;

    _restartTimer?.cancel();
    _restartTimer = null;
    _startingCycle = true;
    try {
      if (_backend.isListening) {
        _setStatus(WakeWordStatus.standbyListening);
        return;
      }

      _resolvedLocaleId ??=
          resolveLocaleId(_availableLocales, _preferredLanguage);

      await _backend.listen(
        localeId: _resolvedLocaleId,
        onResult: _handleResult,
        listenFor: listenFor,
        pauseFor: pauseFor,
      );

      if (!_disposed && _enabled && !_suspendedForLive && !_triggerInFlight) {
        _setStatus(WakeWordStatus.standbyListening);
      }
    } catch (_) {
      if (!_disposed && _enabled && !_suspendedForLive) {
        _scheduleRestart(errorRestartDelay);
      }
    } finally {
      _startingCycle = false;
    }
  }

  void _handleResult(String recognizedWords, bool finalResult) {
    if (_disposed || !_enabled || _suspendedForLive || _triggerInFlight) {
      return;
    }
    if (!matchesWakeWord(recognizedWords)) {
      return;
    }

    final DateTime now = DateTime.now();
    if (_lastTriggerAt != null &&
        now.difference(_lastTriggerAt!) < _triggerCooldown) {
      return;
    }
    _lastTriggerAt = now;
    _triggerInFlight = true;
    _suspendedForLive = true;
    _restartTimer?.cancel();
    _restartTimer = null;
    _setStatus(WakeWordStatus.suspendedForLive);

    // Libera imediatamente o microfone nativo antes de notificar o HomeController.
    unawaited(_releaseAndNotifyWake(recognizedWords));
  }

  Future<void> _releaseAndNotifyWake(String recognizedWords) async {
    try {
      await _stopBackendSafely();
      if (hardwareReleaseDelay > Duration.zero) {
        await Future<void>.delayed(hardwareReleaseDelay);
      }
      if (!_disposed && !_wakeController.isClosed) {
        _wakeController.add(recognizedWords);
      }
    } finally {
      _triggerInFlight = false;
    }
  }

  void _handleStatus(String statusMsg) {
    if (_disposed || !_enabled || _suspendedForLive || _triggerInFlight) {
      return;
    }
    final String lower = statusMsg.toLowerCase();
    if (lower == 'listening') {
      _setStatus(WakeWordStatus.standbyListening);
    } else if (lower == 'done' || lower == 'notlistening') {
      // Timeout silencioso atingido: agenda reinício automático sem pop-ups.
      _scheduleRestart(normalRestartDelay);
    }
  }

  void _handleError(String errorMsg, bool permanent) {
    if (_disposed || !_enabled || _suspendedForLive || _triggerInFlight) {
      return;
    }
    final String lower = errorMsg.toLowerCase();
    final bool isFatalPermissionOrMissing = lower.contains('permission') ||
        lower.contains('not_available') ||
        lower.contains('unavailable');

    if (permanent && isFatalPermissionOrMissing) {
      _enabled = false;
      _setStatus(WakeWordStatus.unavailable);
      return;
    }

    // Erros comuns de silêncio/timeout (`error_speech_timeout`, `error_no_match`,
    // `error_busy`, `error_client`): reinicia silenciosamente em segundo plano.
    final bool isTimeoutLike =
        lower.contains('timeout') || lower.contains('no_match');
    _scheduleRestart(isTimeoutLike ? normalRestartDelay : errorRestartDelay);
  }

  void _scheduleRestart(Duration delay) {
    if (_disposed || !_enabled || _suspendedForLive || _triggerInFlight) {
      return;
    }
    _restartTimer?.cancel();
    _restartTimer = Timer(delay, () {
      _restartTimer = null;
      if (_disposed || !_enabled || _suspendedForLive || _triggerInFlight) {
        return;
      }
      unawaited(_startListeningCycle());
    });
  }

  Future<void> _stopBackendSafely() async {
    try {
      await _backend.cancel();
    } catch (_) {
      try {
        await _backend.stop();
      } catch (_) {}
    }
  }

  void _setStatus(WakeWordStatus next) {
    if (_disposed || status.value == next) return;
    status.value = next;
  }

  Future<void> dispose() async {
    _disposed = true;
    _enabled = false;
    _suspendedForLive = false;
    _restartTimer?.cancel();
    _restartTimer = null;
    await _stopBackendSafely();
    await _wakeController.close();
    status.dispose();
  }
}
