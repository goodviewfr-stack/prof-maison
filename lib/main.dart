import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';
import 'package:wakelock_plus/wakelock_plus.dart';
import 'asr.dart';
import 'langs.dart';
import 'models.dart';
import 'share.dart';
import 'translator.dart';
import 'updater.dart';

void main() => runApp(MaterialApp(
      title: 'Prof Maison',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(colorSchemeSeed: Colors.teal, brightness: Brightness.dark),
      home: const Home(),
    ));

class Phrase {
  Phrase(this.time, this.src, this.dst);
  final DateTime time;
  final String src;
  String dst;
  bool revealed = false;

  Map<String, Object> toJson() =>
      {'t': time.toIso8601String(), 's': src, 'd': dst};
  static Phrase fromJson(Map j) =>
      Phrase(DateTime.parse(j['t']), j['s'], j['d']);
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final phrases = <Phrase>[];
  final recorder = AudioRecorder();
  String from = 'fr', to = 'en', size = 'small';
  String status = 'Appuie sur Écouter';
  bool listening = false, busy = false, quiz = false, dim = false;
  late String dir;
  Asr? asr;
  Translator? translator;
  StreamSubscription? mic;
  Future<void> queue = Future.value(); // traductions dans l'ordre
  ({String url, int build})? update;

  File get history => File('$dir/history.jsonl');
  File get settings => File('$dir/settings.json');

  @override
  void initState() {
    super.initState();
    load();
    lookForUpdate();
    Timer.periodic(const Duration(hours: 1), (_) => lookForUpdate());
  }

  Future<void> lookForUpdate() async {
    final u = await checkUpdate();
    if (mounted && u != null) setState(() => update = u);
  }

  Future<void> load() async {
    dir = (await getApplicationSupportDirectory()).path;
    if (settings.existsSync()) {
      final j = jsonDecode(settings.readAsStringSync());
      from = j['from'];
      to = j['to'];
      size = j['size'];
    }
    if (history.existsSync()) {
      for (final line in history.readAsLinesSync()) {
        try {
          phrases.add(Phrase.fromJson(jsonDecode(line)));
        } catch (_) {} // ligne tronquée (coupure de courant)
      }
    }
    setState(() {});
  }

  void say(String s) {
    if (mounted) setState(() => status = s);
  }

  Future<void> start() async {
    setState(() => busy = true);
    try {
      if (!await recorder.hasPermission()) throw 'Micro refusé';
      final models = Models(dir, size);
      await models.ensure(say);
      translator = Translator(from, to);
      await translator!.prepare(say);
      say('Chargement de la reconnaissance vocale…');
      asr = await Asr.start(models, from, onText);
      await openMic();
      await WakelockPlus.enable();
      listening = true;
      say('J\'écoute (${langs[from]} → ${langs[to]})');
    } catch (e) {
      await stop();
      say('Erreur : $e');
    }
    setState(() => busy = false);
  }

  Future<void> openMic() async {
    final stream = await recorder.startStream(const RecordConfig(
        encoder: AudioEncoder.pcm16bits, sampleRate: 16000, numChannels: 1));
    mic = stream.listen((d) => asr?.feed(d), onDone: reopen, onError: (_) => reopen());
  }

  // Le micro a été coupé (appel, autre appli…) : on réessaie.
  Future<void> reopen() async {
    if (!listening) return;
    say('Micro perdu, nouvel essai…');
    await mic?.cancel();
    await Future.delayed(const Duration(seconds: 5));
    if (!listening) return;
    try {
      await recorder.stop();
      await openMic();
      say('J\'écoute (${langs[from]} → ${langs[to]})');
    } catch (_) {
      reopen();
    }
  }

  Future<void> stop() async {
    listening = false;
    await mic?.cancel();
    await recorder.stop();
    asr?.stop();
    asr = null;
    await queue;
    translator?.close();
    translator = null;
    await WakelockPlus.disable();
    say('En pause');
  }

  void onText(String text) {
    final t = translator;
    if (t == null) return;
    final p = Phrase(DateTime.now(), text, '…');
    setState(() => phrases.add(p));
    queue = queue.then((_) async {
      try {
        p.dst = await t.translate(text);
      } catch (e) {
        p.dst = '(traduction impossible : $e)';
      }
      history.writeAsStringSync('${jsonEncode(p.toJson())}\n',
          mode: FileMode.append);
      if (mounted) setState(() {});
    });
  }

  void delete(Phrase p) {
    setState(() => phrases.remove(p));
    history.writeAsStringSync(
        phrases.map((p) => '${jsonEncode(p.toJson())}\n').join());
  }

  Widget langMenu(String value, void Function(String) set) =>
      DropdownButton<String>(
        value: value,
        items: [
          for (final e in langs.entries)
            DropdownMenuItem(value: e.key, child: Text(e.value))
        ],
        onChanged: listening || busy ? null : (v) => change(() => set(v!)),
      );

  void change(void Function() f) {
    setState(f);
    settings.writeAsStringSync(
        jsonEncode({'from': from, 'to': to, 'size': size}));
  }

  String stamp(DateTime t) {
    String n(int v) => '$v'.padLeft(2, '0');
    return '${n(t.day)}/${n(t.month)} ${n(t.hour)}:${n(t.minute)}';
  }

  @override
  Widget build(BuildContext context) {
    if (dim) {
      return GestureDetector(
        onTap: () => setState(() => dim = false),
        child: const ColoredBox(
          color: Colors.black,
          child: Center(
              child: Icon(Icons.mic, color: Colors.white12, size: 48)),
        ),
      );
    }
    return Scaffold(
      appBar: AppBar(
        title: Row(children: [
          langMenu(from, (v) => from = v),
          const Padding(
              padding: EdgeInsets.symmetric(horizontal: 8),
              child: Icon(Icons.arrow_forward)),
          langMenu(to, (v) => to = v),
        ]),
        actions: [
          if (Platform.isLinux)
            IconButton(
              tooltip: 'Installer sur la tablette',
              icon: const Icon(Icons.qr_code),
              onPressed: () => showApkQr(context, dir),
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.tune),
            enabled: !listening && !busy,
            onSelected: (v) => change(() => size = v),
            itemBuilder: (_) => [
              CheckedPopupMenuItem(
                  value: 'small', checked: size == 'small',
                  child: const Text('Précis (small)')),
              CheckedPopupMenuItem(
                  value: 'base', checked: size == 'base',
                  child: const Text('Rapide (base)')),
            ],
          ),
          IconButton(
            tooltip: 'Cacher les traductions (quiz)',
            icon: Icon(quiz ? Icons.visibility_off : Icons.visibility),
            onPressed: () => setState(() {
              quiz = !quiz;
              for (final p in phrases) {
                p.revealed = false;
              }
            }),
          ),
          IconButton(
            tooltip: 'Écran noir',
            icon: const Icon(Icons.dark_mode),
            onPressed: () => setState(() => dim = true),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: busy ? null : () => listening ? stop() : start(),
        icon: Icon(listening ? Icons.pause : Icons.mic),
        label: Text(listening ? 'Pause' : 'Écouter'),
      ),
      body: Column(children: [
        if (update != null)
          ListTile(
            tileColor: Colors.teal.shade900,
            title: Text('Nouvelle version ${update!.build}'),
            trailing: const Text('INSTALLER'),
            onTap: () async {
              try {
                await installUpdate(update!.url, say);
              } catch (e) {
                say('Mise à jour impossible : $e');
              }
            },
          ),
        Padding(padding: const EdgeInsets.all(8), child: Text(status)),
        Expanded(
          child: ListView.builder(
            reverse: true,
            padding: const EdgeInsets.only(bottom: 90),
            itemCount: phrases.length,
            itemBuilder: (_, i) {
              final p = phrases[phrases.length - 1 - i];
              return ListTile(
                title: Text(quiz && !p.revealed ? '• • •' : p.dst,
                    style: const TextStyle(fontSize: 26)),
                subtitle: Text(p.src, style: const TextStyle(fontSize: 18)),
                trailing: Text(stamp(p.time)),
                onTap: () => setState(() => p.revealed = !p.revealed),
                onLongPress: () => delete(p),
              );
            },
          ),
        ),
      ]),
    );
  }
}
