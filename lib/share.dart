import 'dart:io';
import 'package:flutter/material.dart';
import 'package:qr_flutter/qr_flutter.dart';

HttpServer? _server;

/// PC : sert l'APK (et rien d'autre) sur le Wi-Fi et affiche son QR code.
Future<void> showApkQr(BuildContext context, String dir) async {
  final apk = File('$dir/prof-maison.apk');
  String? url;
  var error = 'APK absent : lance ./build-apk.sh';
  if (apk.existsSync()) {
    try {
      final ip = await _lanIp();
      _server ??= await HttpServer.bind(InternetAddress.anyIPv4, 8770)
        ..listen((req) async {
          final res = req.response;
          if (req.uri.path != '/prof-maison.apk') {
            res.statusCode = 404;
          } else {
            res.headers.contentType =
                ContentType('application', 'vnd.android.package-archive');
            res.contentLength = await apk.length();
            await res.addStream(apk.openRead());
          }
          await res.close();
        });
      url = 'http://$ip:8770/prof-maison.apk';
    } catch (e) {
      error = 'Partage impossible : $e';
    }
  }
  if (!context.mounted) return;
  await showDialog(
    context: context,
    builder: (_) => AlertDialog(
      title: const Text('Installer sur la tablette'),
      content: SizedBox(
        width: 320,
        child: url == null
            ? Text(error)
            : Column(mainAxisSize: MainAxisSize.min, children: [
                Container(
                  color: Colors.white,
                  padding: const EdgeInsets.all(12),
                  child: QrImageView(data: url, size: 280),
                ),
                const SizedBox(height: 8),
                SelectableText(url),
                const Text('Même Wi-Fi. Garde cette fenêtre ouverte.'),
              ]),
      ),
    ),
  );
  // Le partage s'arrête avec la fenêtre.
  await _server?.close();
  _server = null;
}

Future<String> _lanIp() async {
  // L'interface de la route par défaut évite les adresses Docker/VPN.
  final r = await Process.run('ip', ['-4', 'route', 'get', '1.1.1.1']);
  final m = RegExp(r'src (\S+)').firstMatch('${r.stdout}');
  if (m == null) throw 'pas de réseau';
  return m[1]!;
}
