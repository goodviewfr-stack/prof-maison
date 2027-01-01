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

const ink = Color(0xFF0B0F14);
const panel = Color(0xFF1B2430);
const sun = Color(0xFFFFD54A);
const go = Color(0xFF35E08A);

final theme = ThemeData(
  colorScheme: ColorScheme.fromSeed(
          seedColor: sun, brightness: Brightness.dark)
      .copyWith(primary: sun, onPrimary: ink, surface: ink),
  scaffoldBackgroundColor: ink,
);

void main() => runApp(MaterialApp(
      title: 'Prof Maison',
      debugShowCheckedModeBanner: false,
      theme: theme,
      home: const Home(),
    ));

class Phrase {
  Phrase(this.time, this.lang, this.texts);
  final DateTime time;
  final String lang; // langue parlée
  final Map<String, String> texts;
  bool revealed = false;

  Map<String, Object> toJson() =>
      {'t': time.toIso8601String(), 'l': lang, 'x': texts};
  static Phrase fromJson(Map j) => Phrase(
      DateTime.parse(j['t']),
      j['l'] ?? 'fr',
      j['x'] != null
          ? Map<String, String>.from(j['x'])
          // ancien format : français → anglais (+ espagnol)
          : {'fr': j['s'], 'en': j['d'], if (j['e'] != null) 'es': j['e']});
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final phrases = <Phrase>[];
  final recorder = AudioRecorder();
  String from = 'fr', size = 'small'; // from : langue parlée
  String status = 'Appuie sur Écouter';
  bool listening = false, busy = false, quiz = false, dim = false;
  bool controls = false; // boutons rappelés pendant l'écoute
  Timer? hideTimer;
  late String dir;
  Asr? asr;
  var translators = <String, Translator>{}; // « fr>en »
  StreamSubscription? mic;
  Future<void> queue = Future.value(); // traductions dans l'ordre
  ({String url, int build})? update;
  int? offered;
  late final Timer updateTimer;
  late final AppLifecycleListener lifecycle;

  File get history => File('$dir/history.jsonl');
  File get settings => File('$dir/settings.json');

  @override
  void initState() {
    super.initState();
    load();
    lookForUpdate();
    updateTimer =
        Timer.periodic(const Duration(minutes: 5), (_) => lookForUpdate());
    // Vérifie aussi au retour sur l'appli.
    lifecycle = AppLifecycleListener(onResume: lookForUpdate);
  }

  @override
  void dispose() {
    updateTimer.cancel();
    hideTimer?.cancel();
    lifecycle.dispose();
    super.dispose();
  }

  Future<void> lookForUpdate() async {
    final u = await checkUpdate();
    if (!mounted || u == null) return;
    setState(() => update = u);
    if (offered == u.build) return; // déjà proposée : il reste le bandeau
    offered = u.build;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Mise à jour disponible'),
        content: Text('Version ${u.build}', style: const TextStyle(fontSize: 20)),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Plus tard', style: TextStyle(fontSize: 20))),
          FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Installer', style: TextStyle(fontSize: 20))),
        ],
      ),
    );
    if (ok == true) await install();
  }

  Future<void> install() async {
    try {
      await installUpdate(update!.url, say);
    } catch (e) {
      say('Mise à jour impossible : $e');
    }
  }

  Future<void> load() async {
    dir = (await getApplicationSupportDirectory()).path;
    if (settings.existsSync()) {
      final j = jsonDecode(settings.readAsStringSync());
      if (langs.containsKey(j['input'])) from = j['input'];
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
      translators = {
        for (final a in langs.keys)
          for (final b in langs.keys)
            if (a != b) '$a>$b': Translator(a, b)
      };
      for (final t in translators.values) {
        await t.prepare(say);
      }
      say('Chargement de la reconnaissance vocale…');
      asr = await Asr.start(models, from, onText);
      await openMic();
      await WakelockPlus.enable();
      listening = true;
      say('J\'écoute');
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
    showControls();
    await mic?.cancel();
    await Future.delayed(const Duration(seconds: 5));
    if (!listening) return;
    try {
      await recorder.stop();
      await openMic();
      say('J\'écoute');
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
    for (final t in translators.values) {
      t.close();
    }
    translators = {};
    await WakelockPlus.disable();
    say('En pause');
  }

  void select(String l) {
    if (busy || l == from) return;
    change(() => from = l);
    asr?.setLanguage(l);
  }

  void onText(String text, String lang) {
    final ts = translators;
    if (ts.isEmpty) return;
    final p = Phrase(DateTime.now(), lang,
        {for (final l in langs.keys) l: l == lang ? text : '…'});
    setState(() => phrases.add(p));
    queue = queue.then((_) async {
      for (final l in langs.keys.where((l) => l != lang)) {
        try {
          p.texts[l] = await ts['$lang>$l']!.translate(text);
        } catch (e) {
          p.texts[l] = '(traduction impossible : $e)';
        }
        if (mounted) setState(() {});
      }
      history.writeAsStringSync('${jsonEncode(p.toJson())}\n',
          mode: FileMode.append);
    });
  }

  void showControls() {
    if (!mounted) return;
    hideTimer?.cancel();
    hideTimer = Timer(const Duration(seconds: 6), () {
      if (mounted) setState(() => controls = false);
    });
    setState(() => controls = true);
  }

  void delete(Phrase p) {
    setState(() => phrases.remove(p));
    history.writeAsStringSync(
        phrases.map((p) => '${jsonEncode(p.toJson())}\n').join());
  }

  void change(void Function() f) {
    setState(f);
    settings.writeAsStringSync(jsonEncode({'input': from, 'size': size}));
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
      body: SafeArea(
        child: GestureDetector(
          behavior: HitTestBehavior.opaque,
          onTap: showControls,
          child: Column(children: [
            header(),
            Expanded(
              child: ListView.builder(
                reverse: true,
                itemCount: phrases.length,
                itemBuilder: (_, i) =>
                    row(phrases[phrases.length - 1 - i], i == 0),
              ),
            ),
            if (!listening || controls) toolbar(),
          ]),
        ),
      ),
    );
  }

  // Toucher un titre choisit la langue parlée ; vert quand ça écoute.
  Widget header() => ColoredBox(
        color: panel,
        child: Row(children: [
          for (final e in langs.entries)
            Expanded(
              child: Material(
                color: e.key != from
                    ? panel
                    : listening
                        ? go
                        : sun,
                child: InkWell(
                  onTap: () => select(e.key),
                  child: Padding(
                    padding: const EdgeInsets.symmetric(vertical: 10),
                    child: Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          if (e.key == from)
                            const Icon(Icons.mic, size: 18, color: ink),
                          Flexible(
                            child: Text(e.value,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                    fontSize: 16,
                                    fontWeight: FontWeight.bold,
                                    color: e.key == from ? ink : sun)),
                          ),
                        ]),
                  ),
                ),
              ),
            ),
        ]),
      );

  // Une phrase = une ligne ; la case jaune est la langue parlée.
  Widget row(Phrase p, bool last) {
    final wide = MediaQuery.sizeOf(context).width > 600;
    return InkWell(
      onTap: () {
        if (quiz) setState(() => p.revealed = !p.revealed);
        showControls();
      },
      onLongPress: () => delete(p),
      child: Container(
        decoration: BoxDecoration(
            color: last ? panel : null,
            border: const Border(bottom: BorderSide(color: Colors.white24))),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          for (final l in langs.keys)
            Expanded(
              child: Padding(
                padding:
                    const EdgeInsets.symmetric(horizontal: 8, vertical: 6),
                child: Text(
                    quiz && !p.revealed && l != p.lang
                        ? '• • •'
                        : p.texts[l] ?? '',
                    style: TextStyle(
                        fontSize: (wide ? 18 : 15) + (last ? 3 : 0),
                        fontWeight: last ? FontWeight.bold : null,
                        color: l == p.lang ? sun : Colors.white)),
              ),
            ),
        ]),
      ),
    );
  }

  Widget toolbar() => Column(mainAxisSize: MainAxisSize.min, children: [
        if (update != null)
          InkWell(
            onTap: install,
            child: Container(
              width: double.infinity,
              color: sun,
              padding: const EdgeInsets.all(8),
              child: Text('Nouvelle version ${update!.build} : INSTALLER',
                  style: const TextStyle(color: ink)),
            ),
          ),
        Padding(
          padding: const EdgeInsets.fromLTRB(12, 4, 8, 4),
          child: Row(children: [
            Expanded(
                child: Text(status,
                    maxLines: 2, overflow: TextOverflow.ellipsis)),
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
              color: quiz ? sun : null,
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
            const SizedBox(width: 4),
            FilledButton.icon(
              style: FilledButton.styleFrom(
                  backgroundColor:
                      listening ? const Color(0xFFFF5A5F) : go,
                  foregroundColor: ink),
              onPressed: busy
                  ? null
                  : () {
                      controls = false;
                      listening ? stop() : start();
                    },
              icon: Icon(listening ? Icons.pause : Icons.mic),
              label: Text(listening ? 'Pause' : 'Écouter'),
            ),
          ]),
        ),
      ]);
}
