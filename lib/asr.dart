import 'dart:isolate';
import 'dart:typed_data';
import 'package:sherpa_onnx/sherpa_onnx.dart' as so;
import 'models.dart';

/// Détection de voix + Whisper dans un isolate, pour ne pas figer l'écran.
class Asr {
  Asr._(this._isolate, this._input);
  final Isolate _isolate;
  final SendPort _input;

  static Future<Asr> start(
      Models m, String lang, void Function(String, String) onText) async {
    // lang vide : Whisper détecte la langue de chaque phrase.
    final port = ReceivePort();
    final isolate = await Isolate.spawn(_run,
        [port.sendPort, m.encoder, m.decoder, m.tokens, m.vad, lang]);
    final events = port.asBroadcastStream();
    final input = await events.first as SendPort;
    events.listen((t) => onText((t as List)[0], t[1]));
    return Asr._(isolate, input);
  }

  void feed(Uint8List pcm16) => _input.send(pcm16);
  void stop() => _isolate.kill();
}

// Phrases que Whisper invente sur du bruit ou de la musique.
final _noise = RegExp(
    r"sous-titr|amara\.org|merci d'avoir regardé|abonnez-vous|thanks for watching|^\W*$|^[\[\(].*[\]\)]$",
    caseSensitive: false);

void _run(List<Object> a) {
  final out = a[0] as SendPort;
  so.initBindings();
  final vad = so.VoiceActivityDetector(
    config: so.VadModelConfig(
      sileroVad: so.SileroVadModelConfig(
        model: a[4] as String,
        minSilenceDuration: 0.6,
        minSpeechDuration: 0.4,
        maxSpeechDuration: 20,
      ),
      sampleRate: 16000,
      debug: false,
    ),
    bufferSizeInSeconds: 60,
  );
  final asr = so.OfflineRecognizer(so.OfflineRecognizerConfig(
    model: so.OfflineModelConfig(
      whisper: so.OfflineWhisperModelConfig(
        encoder: a[1] as String,
        decoder: a[2] as String,
        language: a[5] as String,
        task: 'transcribe',
      ),
      tokens: a[3] as String,
      numThreads: 4,
      debug: false,
    ),
  ));
  final pending = <double>[];
  final input = ReceivePort();
  out.send(input.sendPort);
  input.listen((msg) {
    final bytes = ByteData.sublistView(msg as Uint8List);
    for (var i = 0; i + 1 < bytes.lengthInBytes; i += 2) {
      pending.add(bytes.getInt16(i, Endian.little) / 32768);
    }
    while (pending.length >= 512) {
      vad.acceptWaveform(Float32List.fromList(pending.sublist(0, 512)));
      pending.removeRange(0, 512);
    }
    while (!vad.isEmpty()) {
      final stream = asr.createStream();
      stream.acceptWaveform(samples: vad.front().samples, sampleRate: 16000);
      asr.decode(stream);
      final result = asr.getResult(stream);
      final text = result.text.trim();
      // « <|fr|> » ou « fr » selon la version.
      final lang = (a[5] as String).isNotEmpty
          ? a[5] as String
          : result.lang.replaceAll(RegExp('[^a-z]'), '');
      stream.free();
      vad.pop();
      if (!_noise.hasMatch(text)) out.send([text, lang]);
    }
  });
}
