import 'dart:io';
import 'package:http/http.dart' as http;

/// Fichiers Whisper + VAD, téléchargés une fois puis utilisés hors ligne.
class Models {
  Models(this.dir, this.size);
  final String dir, size; // size : base | small

  String get encoder => '$dir/$size-encoder.int8.onnx';
  String get decoder => '$dir/$size-decoder.int8.onnx';
  String get tokens => '$dir/$size-tokens.txt';
  String get vad => '$dir/silero_vad.onnx';

  Future<void> ensure(void Function(String) status) async {
    final hf =
        'https://huggingface.co/csukuangfj/sherpa-onnx-whisper-$size/resolve/main';
    final files = {
      vad: 'https://github.com/k2-fsa/sherpa-onnx/releases/download/asr-models/silero_vad.onnx',
      for (final f in [encoder, decoder, tokens]) f: '$hf/${f.split('/').last}',
    };
    for (final e in files.entries) {
      if (File(e.key).existsSync()) continue;
      await download(e.value, e.key,
          (p) => status('Téléchargement ${e.key.split('/').last} $p'));
    }
  }
}

Future<void> download(
    String url, String path, void Function(String) progress) async {
  final client = http.Client();
  try {
    final res = await client.send(http.Request('GET', Uri.parse(url)));
    if (res.statusCode != 200) throw 'HTTP ${res.statusCode} : $url';
    final part = File('$path.part');
    final out = part.openWrite();
    var got = 0, shown = -1;
    await out.addStream(res.stream.map((c) {
      got += c.length;
      final mb = got >> 20;
      if (mb != shown) {
        shown = mb;
        progress('$mb Mo / ${(res.contentLength ?? 0) >> 20} Mo');
      }
      return c;
    }));
    await out.close();
    await part.rename(path);
  } finally {
    client.close();
  }
}
