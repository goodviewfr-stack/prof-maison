import 'dart:convert';
import 'dart:io';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';
import 'models.dart';

/// Android : propose l'APK de la dernière release GitHub si elle est plus récente.
Future<({String url, int build})?> checkUpdate() async {
  if (!Platform.isAndroid) return null;
  try {
    final res = await http.get(Uri.parse(
        'https://api.github.com/repos/goodviewfr-stack/prof-maison/releases/latest'));
    final json = jsonDecode(res.body);
    final build = int.parse((json['tag_name'] as String).substring(1));
    final current = int.parse((await PackageInfo.fromPlatform()).buildNumber);
    if (build <= current) return null;
    final apk = (json['assets'] as List)
        .firstWhere((a) => (a['name'] as String).endsWith('.apk'));
    return (url: apk['browser_download_url'] as String, build: build);
  } catch (_) {
    return null; // hors ligne ou pas encore de release
  }
}

Future<void> installUpdate(String url, void Function(String) status) async {
  final path = '${(await getTemporaryDirectory()).path}/update.apk';
  await download(url, path, (p) => status('Mise à jour $p'));
  await OpenFilex.open(path);
}
