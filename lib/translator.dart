import 'dart:convert';
import 'dart:io';
import 'package:google_mlkit_translation/google_mlkit_translation.dart';
import 'package:http/http.dart' as http;
import 'langs.dart';

/// Android : ML Kit. Linux : Ollama local.
abstract class Translator {
  factory Translator(String from, String to) =>
      Platform.isAndroid ? _MlKit(from, to) : _Ollama(from, to);
  Future<void> prepare(void Function(String) status);
  Future<String> translate(String text);
  void close();
}

class _MlKit implements Translator {
  _MlKit(this.from, this.to);
  final String from, to;
  OnDeviceTranslator? _t;

  TranslateLanguage _lang(String c) =>
      TranslateLanguage.values.firstWhere((l) => l.bcpCode == c);

  @override
  Future<void> prepare(void Function(String) status) async {
    final manager = OnDeviceTranslatorModelManager();
    for (final c in [from, to]) {
      if (await manager.isModelDownloaded(c)) continue;
      status('Téléchargement de la langue ${langs[c]}…');
      await manager.downloadModel(c, isWifiRequired: false);
    }
    _t = OnDeviceTranslator(
        sourceLanguage: _lang(from), targetLanguage: _lang(to));
  }

  @override
  Future<String> translate(String text) => _t!.translateText(text);

  @override
  void close() => _t?.close();
}

class _Ollama implements Translator {
  _Ollama(this.from, this.to);
  final String from, to;
  static const model = 'gemma3:4b';
  static final _api = Uri.parse('http://127.0.0.1:11434/api/');

  @override
  Future<void> prepare(void Function(String) status) async {
    final res = await http.get(_api.resolve('tags'));
    if (!res.body.contains(model)) {
      throw 'Modèle de traduction absent : ollama pull $model';
    }
  }

  @override
  Future<String> translate(String text) async {
    final res = await http.post(_api.resolve('generate'),
        body: jsonEncode({
          'model': model,
          'stream': false,
          'keep_alive': '30m',
          'options': {'temperature': 0, 'num_predict': 300},
          'prompt':
              'Translate from ${langs[from]} to ${langs[to]}. Reply with the translation only.\n\n$text',
        }));
    if (res.statusCode != 200) throw 'Ollama HTTP ${res.statusCode}';
    return (jsonDecode(utf8.decode(res.bodyBytes))['response'] as String).trim();
  }

  @override
  void close() {}
}
