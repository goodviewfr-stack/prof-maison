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
  Phrase(this.time, this.src, this.dst, [this.dst2]);
  final DateTime time;
  final String src;
  String dst;
  String? dst2; // deuxième langue
  bool revealed = false;

  Map<String, Object> toJson() => {
        't': time.toIso8601String(),
        's': src,
        'd': dst,
        if (dst2 != null) 'e': dst2!,
      };
  static Phrase fromJson(Map j) =>
      Phrase(DateTime.parse(j['t']), j['s'], j['d'], j['e']);
}

class Home extends StatefulWidget {
  const Home({super.key});
  @override
  State<Home> createState() => _HomeState();
}

class _HomeState extends State<Home> {
  final phrases = <Phrase>[];
  final recorder = AudioRecorder();
  String from = 'fr', to = 'en', to2 = 'es', size = 'small'; // to2 vide : aucune
  String status = 'Appuie sur Écouter';
  bool listening = false, busy = false, quiz = false, dim = false;
  late String dir;
  Asr? asr;
  var translators = <Translator>[];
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
      from = j['from'];
      to = j['to'];
      to2 = j['to2'] ?? to2;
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
      translators = [
        for (final l in [to, if (to2.isNotEmpty && to2 != to) to2])
          Translator(from, l)
      ];
      for (final t in translators) {
        await t.prepare(say);
      }
      say('Chargement de la reconnaissance vocale…');
      asr = await Asr.start(models, from, onText);
      await openMic();
      await WakelockPlus.enable();
      listening = true;
      say('J\'écoute ($route)');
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
      say('J\'écoute ($route)');
    } catch (_) {
      reopen();
    }
  }

  String get route => [
        '${langs[from]} → ${langs[to]}',
        if (to2.isNotEmpty && to2 != to) langs[to2],
      ].join(' + ');

  Future<void> stop() async {
    listening = false;
    await mic?.cancel();
    await recorder.stop();
    asr?.stop();
    asr = null;
    await queue;
    for (final t in translators) {
      t.close();
    }
    translators = [];
    await WakelockPlus.disable();
    say('En pause');
  }

  void onText(String text) {
    final ts = translators;
    if (ts.isEmpty) return;
    final p = Phrase(DateTime.now(), text, '…', ts.length > 1 ? '…' : null);
    setState(() => phrases.add(p));
    Future<String> tr(Translator t) async {
      try {
        return await t.translate(text);
      } catch (e) {
        return '(traduction impossible : $e)';
      }
    }

    queue = queue.then((_) async {
      p.dst = await tr(ts[0]);
      if (ts.length > 1) {
        if (mounted) setState(() {});
        p.dst2 = await tr(ts[1]);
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

  Widget langMenu(String value, void Function(String) set,
          {bool none = false}) =>
      Flexible(
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
              color: panel, borderRadius: BorderRadius.circular(14)),
          child: DropdownButtonHideUnderline(
            child: DropdownButton<String>(
              value: value,
              isExpanded: true,
              iconSize: 30,
              style: const TextStyle(
                  fontSize: 22,
                  fontWeight: FontWeight.bold,
                  color: Colors.white),
              items: [
                if (none)
                  const DropdownMenuItem(value: '', child: Text('—')),
                for (final e in langs.entries)
                  DropdownMenuItem(
                      value: e.key,
                      child: Text(e.value, overflow: TextOverflow.ellipsis))
              ],
              onChanged:
                  listening || busy ? null : (v) => change(() => set(v!)),
            ),
          ),
        ),
      );

  void change(void Function() f) {
    setState(f);
    settings.writeAsStringSync(
        jsonEncode(
        {'from': from, 'to': to, 'to2': to2, 'size': size}));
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
        bottom: PreferredSize(
          preferredSize: const Size.fromHeight(60),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 8),
            child: Row(children: [
              langMenu(from, (v) => from = v),
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(Icons.arrow_forward, color: sun, size: 28)),
              langMenu(to, (v) => to = v),
              const Padding(
                  padding: EdgeInsets.symmetric(horizontal: 6),
                  child: Icon(Icons.add, color: sun, size: 28)),
              langMenu(to2, (v) => to2 = v, none: true),
            ]),
          ),
        ),
        actions: [
          if (Platform.isLinux)
            IconButton(
              tooltip: 'Installer sur la tablette',
              iconSize: 30,
              icon: const Icon(Icons.qr_code),
              onPressed: () => showApkQr(context, dir),
            ),
          PopupMenuButton<String>(
            icon: const Icon(Icons.tune),
            iconSize: 30,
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
            iconSize: 30,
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
            iconSize: 30,
            icon: const Icon(Icons.dark_mode),
            onPressed: () => setState(() => dim = true),
          ),
        ],
      ),
      floatingActionButtonLocation: FloatingActionButtonLocation.centerFloat,
      floatingActionButton: SizedBox(
        height: 80,
        child: FloatingActionButton.extended(
          onPressed: busy ? null : () => listening ? stop() : start(),
          backgroundColor: busy
              ? Colors.grey
              : listening
                  ? const Color(0xFFFF5A5F)
                  : go,
          foregroundColor: ink,
          shape: const StadiumBorder(),
          extendedPadding: const EdgeInsets.symmetric(horizontal: 48),
          icon: Icon(listening ? Icons.pause : Icons.mic, size: 36),
          label: Text(listening ? 'Pause' : 'Écouter',
              style:
                  const TextStyle(fontSize: 28, fontWeight: FontWeight.bold)),
        ),
      ),
      body: Column(children: [
        if (update != null)
          ListTile(
            tileColor: sun,
            textColor: ink,
            title: Text('Nouvelle version ${update!.build}',
                style: const TextStyle(fontSize: 20)),
            trailing: const Text('INSTALLER',
                style: TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
            onTap: install,
          ),
        statusBar(),
        Expanded(
          child: phrases.isEmpty
              ? const Center(
                  child: Icon(Icons.record_voice_over,
                      size: 140, color: panel))
              : ListView.builder(
                  reverse: true,
                  padding: const EdgeInsets.fromLTRB(12, 0, 12, 112),
                  itemCount: phrases.length,
                  itemBuilder: (_, i) =>
                      card(phrases[phrases.length - 1 - i], i == 0),
                ),
        ),
      ]),
    );
  }

  Widget statusBar() => Container(
        width: double.infinity,
        margin: const EdgeInsets.all(12),
        padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
        decoration: BoxDecoration(
            color: listening ? go : panel,
            borderRadius: BorderRadius.circular(16)),
        child: Row(children: [
          Icon(listening ? Icons.hearing : Icons.info_outline,
              color: listening ? ink : sun, size: 30),
          const SizedBox(width: 12),
          Expanded(
            child: Text(status,
                style: TextStyle(
                    fontSize: 20,
                    fontWeight: FontWeight.bold,
                    color: listening ? ink : Colors.white)),
          ),
        ]),
      );

  // La dernière phrase ressort : grande, sur fond jaune.
  Widget card(Phrase p, bool last) {
    final hidden = quiz && !p.revealed;
    return Card(
      color: last ? sun : panel,
      margin: const EdgeInsets.only(bottom: 10),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: () => setState(() => p.revealed = !p.revealed),
        onLongPress: () => delete(p),
        child: Padding(
          padding: EdgeInsets.all(last ? 24 : 16),
          child:
              Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: [
            Text(hidden ? '• • •' : p.dst,
                style: TextStyle(
                    fontSize: last ? 44 : 28,
                    height: 1.2,
                    fontWeight: FontWeight.bold,
                    color: last ? ink : Colors.white)),
            if (p.dst2 != null) ...[
              const Divider(),
              Text(hidden ? '• • •' : p.dst2!,
                  style: TextStyle(
                      fontSize: last ? 44 : 28,
                      height: 1.2,
                      fontWeight: FontWeight.bold,
                      color: last ? const Color(0xFF7A1F00) : go)),
            ],
            const SizedBox(height: 8),
            Text(p.src,
                style: TextStyle(
                    fontSize: last ? 24 : 20,
                    color: last ? ink : const Color(0xFF8FD3FF))),
            Align(
              alignment: Alignment.centerRight,
              child: Text(stamp(p.time),
                  style: TextStyle(color: last ? ink : Colors.white60)),
            ),
          ]),
        ),
      ),
    );
  }
}
