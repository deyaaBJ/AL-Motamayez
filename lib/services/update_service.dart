import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:archive/archive_io.dart';
import 'package:http/http.dart' as http;
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

class UpdateInfo {
  const UpdateInfo({
    required this.currentVersion,
    required this.latestVersion,
    required this.tagName,
    required this.assetUrl,
    required this.assetName,
    required this.releaseNotes,
  });

  final String currentVersion;
  final String latestVersion;
  final String tagName;
  final String assetUrl;
  final String assetName;
  final String releaseNotes;

  bool get hasUpdate =>
      UpdateService.compareVersions(latestVersion, currentVersion) > 0;
}

class UpdateService {
  UpdateService({http.Client? client, String? owner, String? repo})
    : _client = client ?? http.Client(),
      owner = owner ?? 'deyaaBJ',
      repo = repo ?? 'AL-Motamayez';

  final http.Client _client;
  final String owner;
  final String repo;

  bool get isConfigured => owner.isNotEmpty && repo.isNotEmpty;

  Future<UpdateInfo?> checkForUpdate() async {
    if (!Platform.isWindows || !isConfigured) return null;

    final packageInfo = await PackageInfo.fromPlatform();
    final uri = Uri.https(
      'api.github.com',
      '/repos/$owner/$repo/releases/latest',
    );
    final response = await _client.get(
      uri,
      headers: const {
        'Accept': 'application/vnd.github+json',
        'X-GitHub-Api-Version': '2022-11-28',
      },
    );
    if (response.statusCode != 200) return null;

    final data = jsonDecode(response.body) as Map<String, dynamic>;
    final tagName = data['tag_name']?.toString().trim() ?? '';
    final assets = data['assets'] as List<dynamic>? ?? const [];
    final expectedAsset = 'motamayez-${_normalizeVersion(tagName)}-windows.zip';
    Map<String, dynamic>? asset;
    for (final item in assets) {
      if (item is Map<String, dynamic> &&
          item['name']?.toString().toLowerCase() == expectedAsset.toLowerCase()) {
        asset = item;
        break;
      }
    }

    final assetUrl = asset?['browser_download_url']?.toString() ?? '';
    if (tagName.isEmpty || assetUrl.isEmpty) return null;

    return UpdateInfo(
      currentVersion: packageInfo.version,
      latestVersion: _normalizeVersion(tagName),
      tagName: tagName,
      assetUrl: assetUrl,
      assetName: asset?['name']?.toString() ?? expectedAsset,
      releaseNotes: data['body']?.toString() ?? '',
    );
  }

  Future<bool> downloadAndInstall(UpdateInfo info) async {
    if (!Platform.isWindows) return false;

    final supportDir = await getApplicationSupportDirectory();
    final stagingDir = Directory(
      p.join(supportDir.path, 'update_staging_${DateTime.now().millisecondsSinceEpoch}'),
    );
    final downloadFile = File(
      p.join(
        (await getTemporaryDirectory()).path,
        'motamayez_update_${DateTime.now().millisecondsSinceEpoch}.zip',
      ),
    );

    try {
      final response = await _client.send(
        http.Request('GET', Uri.parse(info.assetUrl)),
      );
      if (response.statusCode != 200) return false;
      final bytes = await response.stream.toBytes();
      if (bytes.isEmpty) return false;
      await downloadFile.writeAsBytes(bytes, flush: true);

      final archive = ZipDecoder().decodeBytes(bytes, verify: true);
      await stagingDir.create(recursive: true);
      for (final entry in archive) {
        final destination = p.normalize(p.join(stagingDir.path, entry.name));
        if (!p.isWithin(stagingDir.path, destination)) {
          throw const FormatException('Unsafe path in update archive');
        }
        if (entry.isFile) {
          final content = (entry as ArchiveFile).content;
          final fileBytes = content is Uint8List
              ? content
              : content is List<int>
              ? content
              : <int>[];
          final file = File(destination);
          await file.parent.create(recursive: true);
          await file.writeAsBytes(fileBytes, flush: true);
        } else {
          await Directory(destination).create(recursive: true);
        }
      }

      final appPath = Platform.resolvedExecutable;
      final appDir = p.dirname(appPath);
      final stagedExe = File(p.join(stagingDir.path, 'motamayez.exe'));
      if (!await stagedExe.exists()) return false;
      final scriptFile = File(
        p.join((await getTemporaryDirectory()).path, 'motamayez_update.bat'),
      );
      await scriptFile.writeAsString(
        _buildBatchScript(
          appDir: appDir,
          stagingDir: stagingDir.path,
          appPath: appPath,
          processId: pid,
        ),
        flush: true,
      );

      await Process.start(
        'cmd.exe',
        ['/c', 'start', '', '/min', scriptFile.path],
        mode: ProcessStartMode.detached,
      );
      return true;
    } catch (_) {
      return false;
    } finally {
      if (await downloadFile.exists()) await downloadFile.delete();
    }
  }

  String _buildBatchScript({
    required String appDir,
    required String stagingDir,
    required String appPath,
    required int processId,
  }) {
    final safeAppDir = appDir.replaceAll('"', '""');
    final safeStagingDir = stagingDir.replaceAll('"', '""');
    final safeAppPath = appPath.replaceAll('"', '""');
    return '''
@echo off
setlocal
set "TARGET=$safeAppDir"
set "SOURCE=$safeStagingDir"
set "APP=$safeAppPath"

ping 127.0.0.1 -n 4 > nul
taskkill /PID $processId /F > nul 2>&1
robocopy "%SOURCE%" "%TARGET%" /E /NFL /NDL /NJH /NJS /NP /R:2 /W:1 > nul
if errorlevel 8 exit /b 1
start "" "%APP%"
endlocal
''';
  }

  static String _normalizeVersion(String tagName) =>
      tagName.trim().replaceFirst(RegExp(r'^[vV]'), '');

  static int compareVersions(String a, String b) {
    final left = _parseVersion(a);
    final right = _parseVersion(b);
    final length = math.max(left.length, right.length);
    for (var i = 0; i < length; i++) {
      final lv = i < left.length ? left[i] : 0;
      final rv = i < right.length ? right[i] : 0;
      if (lv != rv) return lv.compareTo(rv);
    }
    return 0;
  }

  static List<int> _parseVersion(String value) {
    final core = value.trim().split(RegExp(r'[-+]')).first;
    final parts = core.split('.');
    if (parts.isEmpty || parts.any((part) => int.tryParse(part) == null)) {
      throw FormatException('Invalid application version: $value');
    }
    return parts.map(int.parse).toList();
  }
}
