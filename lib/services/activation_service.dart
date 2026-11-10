import 'dart:convert';
import 'dart:io';

import 'package:motamayez/db/db_helper.dart';
import 'package:flutter/foundation.dart';
import 'package:crypto/crypto.dart';
import 'package:path/path.dart' as p;
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

import 'package:motamayez/constant/constant.dart';
import 'package:motamayez/services/licensing/activation_api_client.dart';
import 'package:motamayez/services/licensing/license_state_manager.dart';
import 'package:motamayez/services/licensing/license_storage.dart';
import 'package:motamayez/services/licensing/license_validator.dart';
import 'package:motamayez/utils/app_logger.dart';

class ActivationException implements Exception {
  final String message;
  final String? storedSignature;
  final String? signatureDetails;

  ActivationException(
    this.message, {
    this.storedSignature,
    this.signatureDetails,
  });

  @override
  String toString() => message;
}

class ActivationService {
  ActivationService({
    http.Client? client,
    LicenseStorage? storage,
    LicenseStateManager? stateManager,
    LicenseValidator? validator,
    ActivationApiClient? apiClient,
  }) : _storage = storage ?? LicenseStorage(),
       _stateManager =
           stateManager ??
           LicenseStateManager(
             storage: storage ?? LicenseStorage(),
             validator:
                 validator ??
                 LicenseValidator(
                   publicKeyPem: AppConstants.rsaPublicKeyPem,
                   normalizeActivationCode: _staticNormalizeActivationCode,
                 ),
             resolveDeviceFingerprint: _resolveHardwareDeviceFingerprint,
           ),
       _apiClient =
           apiClient ??
           ActivationApiClient(
             client: client ?? http.Client(),
             baseUrl: AppConstants.activationBaseUrl,
           );

  final LicenseStorage _storage;
  final LicenseStateManager _stateManager;
  final ActivationApiClient _apiClient;

  static final ValueNotifier<Map<String, dynamic>?> activationInfoChanged =
      ValueNotifier<Map<String, dynamic>?>(null);

  static const String _criticalOperationDepthKey = 'license_critical_depth';
  static const String _sessionStartedAtKey = 'license_session_started_at';
  static const String _activationBlockStatusKey = 'activation_block_status';
  static const String _activationBlockRecordedAtKey =
      'activation_block_recorded_at';
  static const String _revalidationAnchorKey =
      'license_revalidation_anchor_at';
  static const String _revalidationAnchorVersionKey =
      'license_revalidation_anchor_version';
  static const String _serverScheduleVersion = '3';
  static const String _firstServerRevalidationAnchorKey =
      'license_first_server_revalidation_anchor_at';

  static final RegExp _temporaryActivationPattern = RegExp(
    r'^DAY-?(\d+)$',
    caseSensitive: false,
  );

  static String _staticNormalizeActivationCode(String value) {
    return value.trim().toUpperCase();
  }

  String _normalizeActivationCode(String value) {
    return _staticNormalizeActivationCode(value);
  }

  String _networkErrorMessage(String action) {
    return 'تعذر $action بسبب مشكلة في الاتصال. يرجى التحقق من الإنترنت والمحاولة مرة أخرى.';
  }

  String _normalizeMessage(String message) {
    if (!(message.contains('Ã˜') ||
        message.contains('Ã™') ||
        message.contains('Ãƒ') ||
        message.contains('Ã‚'))) {
      return message;
    }

    try {
      return utf8.decode(latin1.encode(message));
    } catch (_) {
      return message;
    }
  }

  String _messageOrDefault(dynamic value, String fallback) {
    final message = value?.toString().trim();
    if (message == null || message.isEmpty) return fallback;
    return _normalizeMessage(message);
  }

  Map<String, dynamic>? _mapValue(dynamic value) {
    return value is Map<String, dynamic> ? value : null;
  }

  String? _firstTextValue(Map<String, dynamic>? data, List<String> keys) {
    if (data == null) return null;

    for (final key in keys) {
      final value = data[key]?.toString().trim();
      if (value != null && value.isNotEmpty) {
        return value;
      }
    }

    return null;
  }

  String _resolveLicenseType(Map<String, dynamic>? cache) {
    if (cache == null) return 'permanent';

    String normalize(String? value) {
      final type = value?.trim().toLowerCase();
      if (type == null || type.isEmpty) return '';
      if (type == 'temporary' || type == 'temp') return 'temporary';
      if (RegExp(r'^day-?\d+$', caseSensitive: false).hasMatch(type)) {
        return 'temporary';
      }
      if (type == 'permanent' || type == 'lifetime' || type == 'lifetime_license') {
        return 'permanent';
      }
      return type;
    }

    final explicitType = cache['licenseType']?.toString().trim();
    if (explicitType != null && explicitType.isNotEmpty) {
      return normalize(explicitType);
    }

    final explicitActivationType = cache['activation_type']?.toString().trim();
    if (explicitActivationType != null && explicitActivationType.isNotEmpty) {
      return normalize(explicitActivationType);
    }

    final serverType = cache['type']?.toString().trim();
    if (serverType != null && serverType.isNotEmpty) {
      return normalize(serverType);
    }

    final expiresAt = cache['expiresAt']?.toString().trim();
    if (expiresAt != null && expiresAt.isNotEmpty) {
      return 'temporary';
    }

    return 'permanent';
  }

  String _resolveLicenseTypeFromActivation(
    Map<String, dynamic> activationData,
  ) {
    final explicitType =
        activationData['type']?.toString().trim() ??
        activationData['activation_type']?.toString().trim();
    if (explicitType != null && explicitType.isNotEmpty) {
      return _resolveLicenseType({
        'licenseType': explicitType,
      });
    }

    return _resolveLicenseType({
      'licenseType': activationData['licenseType'],
      'activation_type': activationData['activation_type'],
      'type': activationData['type'],
      'expiresAt': activationData['expiresAt'],
    });
  }

  Map<String, dynamic>? _extractRequestData(Map<String, dynamic> data) {
    final wrappedData = _mapValue(data['data']);
    return _mapValue(data['request']) ??
        _mapValue(data['activationRequest']) ??
        _mapValue(data['activation']) ??
        _mapValue(wrappedData?['request']) ??
        _mapValue(wrappedData?['activationRequest']) ??
        _mapValue(wrappedData?['activation']) ??
        wrappedData;
  }

  String? _extractRequestId(
    Map<String, dynamic> data,
    Map<String, dynamic>? request,
  ) {
    return _firstTextValue(request, ['id', '_id', 'requestId']) ??
        _firstTextValue(data, ['requestId', 'id', '_id']);
  }

  String _extractRequestStatus(
    Map<String, dynamic> data,
    Map<String, dynamic>? request, {
    String fallback = 'pending',
  }) {
    return _firstTextValue(request, ['status', 'requestStatus']) ??
        _firstTextValue(data, ['status', 'requestStatus']) ??
        fallback;
  }

  String? _extractAssignedCode(
    Map<String, dynamic> data,
    Map<String, dynamic>? request,
  ) {
    return _firstTextValue(request, [
          'assignedCode',
          'activationCode',
          'code',
          'licenseCode',
        ]) ??
        _firstTextValue(data, [
          'assignedCode',
          'activationCode',
          'code',
          'licenseCode',
        ]);
  }

  String? _extractRejectionReason(
    Map<String, dynamic> data,
    Map<String, dynamic>? request,
  ) {
    return _firstTextValue(request, [
          'rejectionReason',
          'rejectReason',
          'reason',
        ]) ??
        _firstTextValue(data, ['rejectionReason', 'rejectReason', 'reason']);
  }

  Map<String, dynamic>? _extractLicensePayload(Map<String, dynamic> data) {
    final wrappedData = _mapValue(data['data']);
    return _mapValue(data['license']) ??
        _mapValue(data['activation']) ??
        _mapValue(wrappedData?['license']) ??
        _mapValue(wrappedData?['activation']) ??
        wrappedData;
  }

  Map<String, dynamic>? _extractActivationResponse(Map<String, dynamic> data) {
    final wrappedData = _mapValue(data['data']);
    return _mapValue(data['activation']) ??
        _mapValue(data['license']) ??
        _mapValue(wrappedData?['activation']) ??
        _mapValue(wrappedData?['license']) ??
        wrappedData ??
        data;
  }

  Map<String, dynamic>? _extractActivationLicense(Map<String, dynamic> data) {
    final wrappedData = _mapValue(data['data']);
    return _mapValue(data['license']) ??
        _mapValue(data['activation']) ??
        _mapValue(wrappedData?['license']) ??
        _mapValue(wrappedData?['activation']) ??
        _extractActivationResponse(data);
  }

  bool _isActiveServerStatus(String? status) {
    final normalized = status?.trim().toLowerCase();
    return normalized == 'active' ||
        normalized == 'activated' ||
        normalized == 'valid' ||
        normalized == 'approved' ||
        normalized == 'completed' ||
        normalized == 'already_activated';
  }

  bool _isServerActivated(
    Map<String, dynamic> data,
    Map<String, dynamic>? responseData,
    String? status,
  ) {
    final explicitActivated = responseData?['activated'] ?? data['activated'];
    if (explicitActivated is bool) return explicitActivated;

    final explicitValid = responseData?['valid'] ?? data['valid'];
    if (explicitValid is bool) return explicitValid;

    return _isActiveServerStatus(status);
  }

  bool _shouldClearLocalActivationForServerStatus(String? status) {
    final normalized = status
        ?.trim()
        .toLowerCase()
        .replaceAll('-', '_')
        .replaceAll(' ', '_');
    final statusParts = normalized?.split('_') ?? const <String>[];
    return normalized == 'not_activated' ||
        normalized == 'inactive' ||
        normalized == 'deactivated' ||
        normalized == 'disabled' ||
        normalized == 'revoked' ||
        normalized == 'rejected' ||
        normalized == 'declined' ||
        normalized == 'denied' ||
        normalized == 'cancel' ||
        normalized == 'canceled' ||
        normalized == 'cancelled' ||
        normalized == 'expired' ||
        normalized == 'device_changed' ||
        normalized == 'multiple_devices_detected' ||
        normalized == 'requires_manual_review' ||
        statusParts.any(
          (part) => const {
            'reject',
            'rejected',
            'cancel',
            'canceled',
            'cancelled',
            'decline',
            'declined',
            'deny',
            'denied',
          }.contains(part),
        );
  }

  Future<Map<String, dynamic>> _saveServerActivationResponse({
    required Map<String, dynamic> data,
    required String deviceId,
    required String deviceFingerprint,
  }) async {
    final responseData = _mapValue(data['data']);
    final payload = _extractLicensePayload(data);
    final license =
        _mapValue(responseData?['license']) ??
        _mapValue(data['license']) ??
        _mapValue(payload?['license']) ??
        payload;
    final claims =
        _mapValue(responseData?['claims']) ??
        _mapValue(data['claims']) ??
        _mapValue(payload?['claims']) ??
        license;
    final tokenHeader =
        _mapValue(responseData?['tokenHeader']) ??
        _mapValue(data['tokenHeader']) ??
        _mapValue(payload?['tokenHeader']);
    final token =
        responseData?['token']?.toString() ??
        data['token']?.toString() ??
        payload?['token']?.toString() ??
        responseData?['licenseToken']?.toString() ??
        data['licenseToken']?.toString() ??
        payload?['licenseToken']?.toString();
    final signature =
        responseData?['signature']?.toString() ??
        data['signature']?.toString() ??
        payload?['signature']?.toString();

    if (token != null &&
        token.isNotEmpty &&
        license != null &&
        license.isNotEmpty &&
        claims != null &&
        claims.isNotEmpty) {
      await _saveActivatedLicense(
        licenseToken: token,
        deviceId: deviceId,
        deviceFingerprint: deviceFingerprint,
        license: license,
        claims: claims,
        tokenHeader: tokenHeader,
        requestId: _extractRequestId(data, _extractRequestData(data)),
      );
      await _storage.clearPendingRequest();
      return {
        'success': true,
        'activated': true,
        'status': 'valid',
        'message': _messageOrDefault(data['message'], 'Device activated'),
      };
    }

    if (signature != null &&
        signature.isNotEmpty &&
        payload != null &&
        payload.isNotEmpty) {
      await _completeLocalActivation(
        activationData: payload,
        signature: signature,
        token: token,
      );
      return {
        'success': true,
        'activated': true,
        'status': 'valid',
        'message': _messageOrDefault(data['message'], 'Device activated'),
      };
    }

    return {
      'success': false,
      'activated': false,
      'status': 'missing_license_payload',
      'message': _messageOrDefault(
        data['message'],
        'Server says this device is activated, but no license payload was received.',
      ),
    };
  }

  static String? _normalizeHardwareValue(String? value) {
    if (value == null) return null;
    final normalized =
        value.replaceAll(RegExp(r'\s+'), ' ').trim().toUpperCase();
    if (normalized.isEmpty) return null;
    if (normalized == 'TO BE FILLED BY O.E.M.') return null;
    if (normalized == 'DEFAULT STRING') return null;
    if (normalized == 'SYSTEM SERIAL NUMBER') return null;
    return normalized;
  }

  static Future<String?> _runPowerShellValue(String command) async {
    try {
      final result = await Process.run('powershell', [
        '-NoProfile',
        '-Command',
        command,
      ]);
      if (result.exitCode != 0) return null;
      return _normalizeHardwareValue(result.stdout?.toString());
    } catch (_) {
      return null;
    }
  }

  static Future<String?> _getWindowsDeviceFingerprint() async {
    final values = await Future.wait([
      _runPowerShellValue(
        r"(Get-ItemProperty -Path 'HKLM:\SOFTWARE\Microsoft\Cryptography').MachineGuid",
      ),
      _runPowerShellValue(r"(Get-CimInstance Win32_BIOS).SerialNumber"),
      _runPowerShellValue(r"(Get-CimInstance Win32_BaseBoard).SerialNumber"),
    ]);

    final parts =
        values.whereType<String>().where((value) => value.isNotEmpty).toList();
    if (parts.isEmpty) return null;

    return sha256.convert(utf8.encode(parts.join('|'))).toString();
  }

  static Future<String?> _resolveHardwareDeviceFingerprint() async {
    final prefs = await SharedPreferences.getInstance();
    const key = 'cached_device_fingerprint';

    // لو محفوظ من قبل، استخدمه مباشرة - ما تعيد الحساب أبداً
    final cached = prefs.getString(key);
    if (cached != null && cached.isNotEmpty) {
      return cached;
    }

    // أول مرة بس: احسب واحفظ
    String? fingerprint;
    if (Platform.isWindows) {
      fingerprint = await _getWindowsDeviceFingerprint();
    }

    if (fingerprint != null && fingerprint.isNotEmpty) {
      await prefs.setString(key, fingerprint);
    }

    return fingerprint;
  }

  Future<String?> getDeviceId() {
    return _resolveHardwareDeviceFingerprint();
  }

  Future<String?> getDeviceFingerprint() {
    return _resolveHardwareDeviceFingerprint();
  }

  Future<Map<String, dynamic>?> _readSavedLicenseState() {
    return _storage.readLicenseCache();
  }

  Future<Map<String, dynamic>?> _stabilizeRevalidationAnchor(
    Map<String, dynamic>? cache,
  ) async {
    if (cache == null) return null;
    final prefs = await SharedPreferences.getInstance();
    final firstServerAnchor = prefs.getString(_firstServerRevalidationAnchorKey);
    final saved = prefs.getString(_revalidationAnchorKey);
    final activatedAt = cache['activatedAt']?.toString();
    // Version 1 could have persisted a token's `issuedAt` as the anchor.
    // Migrate it once to the real locally stored activation timestamp.
    final anchorVersion = prefs.getString(_revalidationAnchorVersionKey);
    // Only migrate the pre-versioned/legacy value. Version 3 is the
    // server-derived schedule and must never be overwritten at app startup.
    final needsMigration = anchorVersion == null || anchorVersion == '1';
    final anchor = firstServerAnchor != null && firstServerAnchor.isNotEmpty
        ? firstServerAnchor
        : needsMigration && activatedAt != null && activatedAt.isNotEmpty
        ? activatedAt
        : (saved != null && saved.isNotEmpty)
        ? saved
        : cache['revalidationAnchorAt']?.toString() ?? activatedAt;
    if (anchor == null || anchor.isEmpty) return cache;
    if (needsMigration || saved == null || saved.isEmpty) {
      await prefs.setString(_revalidationAnchorKey, anchor);
    }
    if (needsMigration) {
      await prefs.setString(_revalidationAnchorVersionKey, '2');
    }
    if (cache['revalidationAnchorAt']?.toString() == anchor) return cache;
    final updated = Map<String, dynamic>.from(cache)
      ..['revalidationAnchorAt'] = anchor;
    await _persistCache(updated);
    return updated;
  }

  Future<void> _saveRevalidationAnchor(String anchor) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_revalidationAnchorKey, anchor);
    await prefs.setString(_revalidationAnchorVersionKey, '2');
  }

  Future<Map<String, dynamic>?> _readSavedDatabaseFingerprint() {
    return _storage.readDatabaseFingerprint();
  }

  Future<Map<String, dynamic>> _buildDatabaseFingerprint() async {
    final path = await DBHelper().getDatabasePath();
    final file = File(path);
    if (!await file.exists()) {
      return {'exists': false, 'path': path};
    }

    final bytes = await file.readAsBytes();
    final stat = await file.stat();
    return {
      'exists': true,
      'path': path,
      'name': p.basename(path),
      'size': bytes.length,
      'sha256': sha256.convert(bytes).toString(),
    };
  }

  Future<bool> _isDatabaseFingerprintChanged() async {
    final savedFingerprint = await _readSavedDatabaseFingerprint();
    if (savedFingerprint == null || savedFingerprint.isEmpty) return false;

    final currentFingerprint = await _buildDatabaseFingerprint();
    if (currentFingerprint['exists'] != true) return true;

    final savedHash = savedFingerprint['sha256']?.toString();
    final currentHash = currentFingerprint['sha256']?.toString();
    final savedSize = savedFingerprint['size']?.toString();
    final currentSize = currentFingerprint['size']?.toString();

    return savedHash != currentHash || savedSize != currentSize;
  }

  Future<String?> _readActivationBlockStatus() async {
    final prefs = await SharedPreferences.getInstance();
    final status = prefs.getString(_activationBlockStatusKey)?.trim();
    return status == null || status.isEmpty ? null : status;
  }

  Future<void> _saveActivationBlockStatus(String status) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_activationBlockStatusKey, status);
    await prefs.setString(
      _activationBlockRecordedAtKey,
      DateTime.now().toIso8601String(),
    );
  }

  bool _looksLikeRejectedRequest({
    String? status,
    String? rejectionReason,
    String? message,
  }) {
    const rejectionMarkers = {
      'reject',
      'rejected',
      'rejection',
      'decline',
      'declined',
      'deny',
      'denied',
      'cancel',
      'canceled',
      'cancelled',
      'refused',
    };

    for (final value in [status, rejectionReason, message]) {
      final normalized = value?.trim().toLowerCase();
      if (normalized == null || normalized.isEmpty) continue;
      if (normalized.contains('مرفوض') ||
          normalized.contains('رفض') ||
          normalized.contains('ملغي') ||
          normalized.contains('إلغاء')) {
        return true;
      }
      final words = normalized.split(RegExp(r'[^a-z]+'));
      if (words.any(rejectionMarkers.contains)) return true;
    }

    return false;
  }

  Future<void> _clearActivationBlockStatus() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_activationBlockStatusKey);
    await prefs.remove(_activationBlockRecordedAtKey);
  }

  Map<String, dynamic>? _blockedActivationInfo(String? status) {
    if (!_shouldClearLocalActivationForServerStatus(status)) return null;
    return {
      'has_activation': false,
      'status': 'not_activated',
      'signature_details': status,
    };
  }

  Future<Map<String, dynamic>> getInitialActivationInfo() async {
    try {
      // أي حظر/رفض مسجّل من السيرفر يطغى على الكاش المحلي من أول خطوة،
      // حتى لو الكاش المحلي بيقول "valid".
      // Normalize/migrate the daily slot before *any* caller reads it. This
      // includes the startup scheduler, which otherwise could briefly arm a
      // timer using the old token-issued timestamp.
      final savedState = await _stabilizeRevalidationAnchor(
        await _storage.readLicenseCache(),
      );
      if (savedState == null) {
        final blockStatus = await _readActivationBlockStatus();
        final blocked = _blockedActivationInfo(blockStatus);
        if (blocked != null) {
          return {...blocked, 'activation_type': 'permanent'};
        }
        return {'has_activation': false, 'activation_type': 'permanent'};
      }

      final evaluationResult = await _evaluateLicenseState();
      final cache = evaluationResult['cache'] as Map<String, dynamic>?;
      final evaluation =
          evaluationResult['evaluation'] as LicenseEvaluationResult?;

      if (cache == null) {
        return {'has_activation': false, 'activation_type': 'permanent'};
      }

      final expiresAt = cache['expiresAt']?.toString();
      final remainingDays =
          expiresAt == null || expiresAt.isEmpty
              ? null
              : _calculateRemainingDays(expiresAt);

      final result = {
        'has_activation': true,
        'status': evaluation?.publicStatus ?? 'valid',
        'license_id': cache['licenseId'],
        'activation_type': _resolveLicenseType(cache),
        'activated_at': cache['activatedAt']?.toString(),
        'revalidation_anchor_at': cache['revalidationAnchorAt']?.toString(),
        'expires_at': expiresAt,
        'remaining_days': remainingDays,
        'offline_grace_until':
            evaluation?.offlineGraceUntil?.toIso8601String() ??
            cache['offlineGraceUntil'],
        'next_revalidation_at':
            evaluation?.nextRevalidationAt?.toIso8601String() ??
            _fallbackNextRevalidationAt(cache)?.toIso8601String(),
        'allow_login': evaluation?.allowLogin ?? true,
        'can_use_current_session': evaluation?.canUseCurrentSession ?? true,
      };
      await _clearActivationBlockStatus();
      activationInfoChanged.value = Map<String, dynamic>.from(result);
      return result;
    } catch (_) {
      return {'has_activation': false, 'activation_type': 'permanent'};
    }
  }

  Future<Map<String, dynamic>> _activationInfoFromLocalEvaluation() async {
    final evaluationResult = await _evaluateLicenseState();
    final status = evaluationResult['status']?.toString() ?? 'not_activated';
    final cache = evaluationResult['cache'] as Map<String, dynamic>?;
    final evaluation =
        evaluationResult['evaluation'] as LicenseEvaluationResult?;

    if (status == 'not_activated' || cache == null) {
      return {'has_activation': false, 'status': 'not_activated'};
    }

    final expiresAt = cache['expiresAt']?.toString();
    final remainingDays =
        expiresAt == null || expiresAt.isEmpty
            ? null
            : _calculateRemainingDays(expiresAt);

    final result = {
      'has_activation': true,
      'status': evaluation?.publicStatus ?? status,
      'license_id': cache['licenseId'],
      'activation_type': _resolveLicenseType(cache),
      'activated_at': cache['activatedAt']?.toString(),
      'revalidation_anchor_at': cache['revalidationAnchorAt']?.toString(),
      'expires_at': expiresAt,
      'remaining_days': remainingDays,
      'offline_grace_until':
          evaluation?.offlineGraceUntil?.toIso8601String() ??
          cache['offlineGraceUntil'],
      'next_revalidation_at':
          evaluation?.nextRevalidationAt?.toIso8601String() ??
          _fallbackNextRevalidationAt(cache)?.toIso8601String(),
      'signature_details':
          cache['failureReason']?.toString() ?? evaluation?.reason,
      'verification_status': evaluation?.verificationStatus.name ?? status,
      'security_trust': evaluation?.trustScore?.toPublicMap(),
      'can_use_current_session': evaluation?.canUseCurrentSession == true,
      'allow_login': evaluation?.allowLogin == true,
    };
    activationInfoChanged.value = Map<String, dynamic>.from(result);
    return result;
  }

  Future<void> _saveActivatedLicense({
    required String licenseToken,
    required String deviceId,
    required String deviceFingerprint,
    required Map<String, dynamic> license,
    required Map<String, dynamic> claims,
    Map<String, dynamic>? tokenHeader,
    String? requestId,
  }) async {
    final now = DateTime.now();
    final nowIso = now.toIso8601String();
    // The schedule is derived from the server's explicit revalidation
    // deadline, never from the token's independently changing `issuedAt`.
    final existingCache = await _readSavedLicenseState();
    final prefs = await SharedPreferences.getInstance();
    final firstServerAnchor = prefs.getString(_firstServerRevalidationAnchorKey);
    final existingAnchor = prefs.getString(_revalidationAnchorKey);
    final intervalSeconds =
        int.tryParse(license['revalidationIntervalSeconds']?.toString() ?? '') ??
        86400;
    final serverRevalidateAfter = DateTime.tryParse(
      claims['revalidateAfter']?.toString() ?? '',
    );
    // The API supplies the authoritative first daily deadline only before a
    // local activation exists.  This method is also called by the startup
    // status check; treating that response as a new activation would move the
    // daily slot every time the app opens.
    final useServerSchedule =
        existingCache == null &&
        (firstServerAnchor == null || firstServerAnchor.isEmpty) &&
        serverRevalidateAfter != null;
    final serverActivationAt = serverRevalidateAfter
        ?.subtract(Duration(seconds: intervalSeconds))
        .toIso8601String();
    final licenseType =
        license['type']?.toString() ??
        claims['type']?.toString() ??
        'permanent';
    final licenseId =
        license['licenseId']?.toString() ??
        license['id']?.toString() ??
        claims['licenseId']?.toString();
    final expiresAt =
        license['expiresAt']?.toString() ?? claims['expiresAt']?.toString();
    final activatedAt =
        (useServerSchedule ? serverActivationAt : null) ??
        existingCache?['activatedAt']?.toString() ??
        license['activatedAt']?.toString() ??
        claims['activatedAt']?.toString() ??
        nowIso;
    // A slot is set once from the server deadline and remains immutable for
    // the lifetime of this activation.
    final revalidationAnchor =
        useServerSchedule
            ? serverActivationAt!
            : firstServerAnchor != null && firstServerAnchor.isNotEmpty
            ? firstServerAnchor
            : existingAnchor == null || existingAnchor.isEmpty
            ? (existingCache?['revalidationAnchorAt']?.toString() ??
                activatedAt)
            : existingAnchor;
    final envelope = {
      'license': license,
      'token': licenseToken,
      if (tokenHeader != null) 'tokenHeader': tokenHeader,
      'claims': claims,
    };
    final activationRequestId =
        requestId ??
        license['requestId']?.toString() ??
        license['activationRequestId']?.toString() ??
        claims['requestId']?.toString() ??
        claims['activationRequestId']?.toString();

    await _persistCache({
      'licenseBlob': jsonEncode(envelope),
      'licenseStatus': 'valid',
      'licenseToken': licenseToken,
      'deviceId': deviceId,
      'deviceFingerprint': deviceFingerprint,
      'deviceHash': deviceFingerprint,
      'license': license,
      'claims': claims,
      if (tokenHeader != null) 'tokenHeader': tokenHeader,
      'licenseSource': 'server_token',
      'licenseType': licenseType,
      if (licenseId != null && licenseId.isNotEmpty) 'licenseId': licenseId,
      if (activationRequestId != null && activationRequestId.isNotEmpty)
        'activationRequestId': activationRequestId,
      if (expiresAt != null && expiresAt.isNotEmpty) 'expiresAt': expiresAt,
      'activatedAt': activatedAt,
      // This is deliberately immutable after activation.  A validation or a
      // new login must never move the daily validation slot.
      'revalidationAnchorAt': revalidationAnchor,
      if (claims['revalidateAfter'] != null)
        'serverRevalidateAfter': claims['revalidateAfter']?.toString(),
      if (claims['offlineGraceUntil'] != null)
        'offlineGraceUntil': claims['offlineGraceUntil']?.toString(),
      'offlineGraceUntil':
          _stateManager
              .computeOfflineGraceUntil(now: now, licenseType: licenseType)
              .toIso8601String(),
      'lastValidationTime': nowIso,
      'lastValidationAt': nowIso,
      'lastKnownServerTime': nowIso,
      'serverStatus':
          license['status']?.toString() ?? claims['status']?.toString(),
      'failureReason': null,
      'tamperDetected': false,
    });

    // تفعيل ناجح فعليًا => أي حظر/رفض قديم محفوظ يروح من هنا.
    await prefs.setString(_revalidationAnchorKey, revalidationAnchor);
    if (useServerSchedule) {
      await prefs.setString(
        _firstServerRevalidationAnchorKey,
        revalidationAnchor,
      );
    }
    await prefs.setString(
      _revalidationAnchorVersionKey,
      _serverScheduleVersion,
    );
    await _clearActivationBlockStatus();
  }

  String? _licenseTokenFromCache(Map<String, dynamic>? cache) {
    final token = cache?['licenseToken']?.toString().trim();
    return token == null || token.isEmpty ? null : token;
  }

  String? _activationRequestIdFromCache(Map<String, dynamic>? cache) {
    if (cache == null) return null;

    final license = _mapValue(cache['license']);
    final claims = _mapValue(cache['claims']);
    final requestId =
        _firstTextValue(cache, ['activationRequestId', 'requestId']) ??
        _firstTextValue(license, ['activationRequestId', 'requestId']) ??
        _firstTextValue(claims, ['activationRequestId', 'requestId']);

    return requestId == null || requestId.isEmpty ? null : requestId;
  }

  Future<Map<String, dynamic>?> _rejectIfSavedRequestIsInactive({
    required Map<String, dynamic>? savedState,
    required String deviceId,
  }) async {
    final requestId = _activationRequestIdFromCache(savedState);
    if (requestId == null) return null;

    final response = await _apiClient.getRequestStatus(
      requestId: requestId,
      deviceId: deviceId,
    );
    final statusCode = response['statusCode'] as int;
    final data = response['body'] as Map<String, dynamic>;
    if (statusCode == 404) return null;

    final request = _extractRequestData(data);
    final status = _extractRequestStatus(data, request);
    if (_shouldClearLocalActivationForServerStatus(status)) {
      await clearActivation();
      return {
        'has_activation': false,
        'status': 'not_activated',
        'signature_details': status,
      };
    }

    return null;
  }

  Future<Map<String, dynamic>?> _repairServerTokenCache(
    Map<String, dynamic>? cache,
  ) async {
    if (cache == null) return null;

    final token = _licenseTokenFromCache(cache);
    final blob = cache['licenseBlob']?.toString().trim();
    final license = _mapValue(cache['license']);
    final claims = _mapValue(cache['claims']);
    if (token == null ||
        (blob != null && blob.isNotEmpty) ||
        license == null ||
        claims == null) {
      return cache;
    }

    final repaired = Map<String, dynamic>.from(cache);
    final licenseType =
        license['type']?.toString() ??
        claims['type']?.toString() ??
        'permanent';
    final licenseId =
        license['licenseId']?.toString() ??
        license['id']?.toString() ??
        claims['licenseId']?.toString();
    final expiresAt =
        license['expiresAt']?.toString() ?? claims['expiresAt']?.toString();
    final now = DateTime.now();

    repaired['licenseBlob'] = jsonEncode({
      'license': license,
      'token': token,
      if (cache['tokenHeader'] != null) 'tokenHeader': cache['tokenHeader'],
      'claims': claims,
    });
    repaired['licenseStatus'] = 'valid';
    repaired['licenseSource'] = 'server_token';
    repaired['licenseType'] = licenseType;
    repaired['failureReason'] = null;
    repaired['tamperDetected'] = false;
    repaired['offlineGraceUntil'] =
        repaired['offlineGraceUntil'] ??
        _stateManager
            .computeOfflineGraceUntil(now: now, licenseType: licenseType)
            .toIso8601String();
    if (licenseId != null && licenseId.isNotEmpty) {
      repaired['licenseId'] = licenseId;
    }
    if (expiresAt != null && expiresAt.isNotEmpty) {
      repaired['expiresAt'] = expiresAt;
    }
    repaired['activatedAt'] =
        repaired['activatedAt'] ??
        license['activatedAt']?.toString() ??
        claims['activatedAt']?.toString() ??
        now.toIso8601String();
    repaired['revalidationAnchorAt'] =
        repaired['revalidationAnchorAt'] ?? repaired['activatedAt'];

    await _persistCache(repaired);
    return repaired;
  }

  Map<String, dynamic> _buildLicenseEnvelope({
    required Map<String, dynamic> activationData,
    required String signature,
    required String deviceId,
    String? token,
  }) {
    final license = _extractActivationLicense(activationData) ?? activationData;
    return {
      'license': {
        'deviceId': deviceId,
        'activationCode':
            license['activationCode']?.toString() ??
            license['code']?.toString() ??
            activationData['activationCode']?.toString() ??
            activationData['code']?.toString(),
        'expiresAt':
            license['expiresAt']?.toString() ??
            activationData['expiresAt']?.toString(),
        'activatedAt':
            license['activatedAt']?.toString() ??
            activationData['activatedAt']?.toString(),
        'licenseId':
            license['licenseId']?.toString() ??
            license['id']?.toString() ??
            activationData['licenseId']?.toString() ??
            activationData['id']?.toString(),
        'status':
            license['status']?.toString() ??
            activationData['status']?.toString(),
        'type':
            license['type']?.toString() ?? activationData['type']?.toString(),
      },
      'signature': signature,
      if (token != null && token.isNotEmpty) 'token': token,
    };
  }

  String _classifyLicenseType(Map<String, dynamic> activationData) {
    final code =
        activationData['activationCode']?.toString() ??
        activationData['code']?.toString() ??
        '';
    if (_temporaryActivationPattern.hasMatch(code.trim())) {
      return 'temporary';
    }

    final explicitType =
        activationData['type']?.toString().trim() ??
        activationData['activation_type']?.toString().trim() ??
        activationData['licenseType']?.toString().trim();
    if (explicitType != null && explicitType.isNotEmpty) {
      final normalized = explicitType.toLowerCase();
      if (normalized == 'temporary' || normalized == 'temp') {
        return 'temporary';
      }
      if (RegExp(r'^day-?\d+$', caseSensitive: false).hasMatch(normalized)) {
        return 'temporary';
      }
    }

    return 'permanent';
  }

  int _calculateRemainingDays(String expiresAt) {
    final expiry = DateTime.tryParse(expiresAt);
    if (expiry == null) return 0;

    final remaining = expiry.difference(DateTime.now());
    if (remaining.inSeconds <= 0) return 0;

    return (remaining.inSeconds / Duration.secondsPerDay).ceil();
  }

  DateTime? _fallbackNextRevalidationAt(Map<String, dynamic>? cache) {
    if (cache == null) return null;

    final lastValidatedAt = DateTime.tryParse(
      cache['lastValidationAt']?.toString() ??
          cache['lastValidationTime']?.toString() ??
          '',
    );
    if (lastValidatedAt == null) return null;

    final licenseType = _resolveLicenseType(cache).toLowerCase();
    final interval =
        licenseType == 'temporary'
            ? const Duration(days: 1)
            : const Duration(days: 1);
    final activatedAt = DateTime.tryParse(
      cache['revalidationAnchorAt']?.toString() ??
          cache['activatedAt']?.toString() ??
          '',
    );
    if (activatedAt == null || lastValidatedAt.isBefore(activatedAt)) {
      return lastValidatedAt.add(interval);
    }
    final elapsedIntervals =
        lastValidatedAt.difference(activatedAt).inMicroseconds ~/
        interval.inMicroseconds;
    return activatedAt.add(
      Duration(microseconds: (elapsedIntervals + 1) * interval.inMicroseconds),
    );
  }

  Future<void> _persistCache(Map<String, dynamic> cache) {
    return _stateManager.persistLicenseCache(cache);
  }

  Future<void> _migrateLegacyStateIfNeeded() async {
    final existing = await _storage.readLicenseCache();
    if (existing != null) return;

    final legacy = await _storage.readLegacyActivationState();
    if (legacy == null) return;

    final migrated = <String, dynamic>{
      'licenseBlob': null,
      'licenseStatus': 'needs_revalidation',
      'failureReason': 'legacy_cache_requires_signed_token_refresh',
      'licenseType': legacy['activation_type']?.toString() ?? 'permanent',
      'licenseId': legacy['license_id']?.toString(),
      'deviceHash': legacy['device_id_snapshot']?.toString(),
      'lastValidationAt': legacy['last_verified_at']?.toString(),
      'offlineGraceUntil':
          legacy['last_verified_at']?.toString() == null
              ? null
              : _stateManager
                  .computeOfflineGraceUntil(
                    now:
                        DateTime.tryParse(
                          legacy['last_verified_at']?.toString() ?? '',
                        ) ??
                        DateTime.now(),
                    licenseType:
                        legacy['activation_type']?.toString() ?? 'permanent',
                  )
                  .toIso8601String(),
      'lastKnownServerTime': legacy['last_verified_at']?.toString(),
      'expiresAt': legacy['expires_at']?.toString(),
      'activatedAt': legacy['activated_at']?.toString(),
      'migratedFromLegacyCache': true,
    };

    await _persistCache(migrated);
    await _storage.clearLegacySensitiveState();
  }

  Future<void> _completeLocalActivation({
    required Map<String, dynamic> activationData,
    required String signature,
    String? token,
  }) async {
    final now = DateTime.now();
    final deviceId = await getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw ActivationException('device_fingerprint_unavailable');
    }
    final type = _classifyLicenseType(activationData);
    final envelope = _buildLicenseEnvelope(
      activationData: activationData,
      signature: signature,
      deviceId: deviceId,
      token: token,
    );

    final state = <String, dynamic>{
      // Store only the signed blob + minimal metadata needed for offline policy.
      'licenseBlob': jsonEncode(envelope),
      'licenseStatus': 'valid',
      'failureReason': null,
      'licenseType': type,
      'licenseId':
          activationData['licenseId']?.toString() ??
          activationData['id']?.toString(),
      'deviceHash': deviceId,
      'lastValidationAt': now.toIso8601String(),
      'offlineGraceUntil':
          _stateManager
              .computeOfflineGraceUntil(now: now, licenseType: type)
              .toIso8601String(),
      'lastKnownServerTime': now.toIso8601String(),
      'expiresAt': activationData['expiresAt']?.toString(),
      'activatedAt':
          activationData['activatedAt']?.toString() ?? now.toIso8601String(),
      'revalidationAnchorAt':
          activationData['activatedAt']?.toString() ?? now.toIso8601String(),
      'serverStatus': activationData['status']?.toString(),
      if (token != null && token.isNotEmpty) 'licenseToken': token,
      'tamperDetected': false,
    };

    await _persistCache(state);
    await _saveRevalidationAnchor(state['revalidationAnchorAt'] as String);
    await _storage.saveDatabaseFingerprint(await _buildDatabaseFingerprint());
    await _storage.clearLegacySensitiveState();
    await _storage.clearPendingRequest();
    await _clearActivationBlockStatus();
  }

  Future<void> _completeServerTokenActivation({
    required Map<String, dynamic> activationData,
    required String token,
  }) async {
    final now = DateTime.now();
    final deviceId = await getDeviceId();
    if (deviceId == null || deviceId.isEmpty) {
      throw ActivationException('device_fingerprint_unavailable');
    }

    final serverType = activationData['type']?.toString().trim();
    final type =
        serverType != null && serverType.isNotEmpty
            ? serverType
            : _classifyLicenseType(activationData);
    final envelope = _buildLicenseEnvelope(
      activationData: activationData,
      signature: '',
      deviceId: deviceId,
      token: token,
    );

    final state = <String, dynamic>{
      'licenseBlob': jsonEncode(envelope),
      'licenseStatus': 'valid',
      'failureReason': null,
      'licenseSource': 'server_token',
      'licenseType': type,
      'licenseId':
          activationData['licenseId']?.toString() ??
          activationData['id']?.toString(),
      'deviceHash': deviceId,
      'lastValidationAt': now.toIso8601String(),
      'offlineGraceUntil':
          _stateManager
              .computeOfflineGraceUntil(now: now, licenseType: type)
              .toIso8601String(),
      'lastKnownServerTime': now.toIso8601String(),
      'expiresAt': activationData['expiresAt']?.toString(),
      'activatedAt':
          activationData['activatedAt']?.toString() ?? now.toIso8601String(),
      'revalidationAnchorAt':
          activationData['activatedAt']?.toString() ?? now.toIso8601String(),
      'serverStatus': activationData['status']?.toString(),
      'licenseToken': token,
      'tamperDetected': false,
    };

    await _persistCache(state);
    await _saveRevalidationAnchor(state['revalidationAnchorAt'] as String);
    await _storage.saveDatabaseFingerprint(await _buildDatabaseFingerprint());
    await _storage.clearLegacySensitiveState();
    await _storage.clearPendingRequest();
    await _clearActivationBlockStatus();
  }

  Future<Map<String, dynamic>> _evaluateLicenseState() async {
    await _migrateLegacyStateIfNeeded();
    final evaluation = await _stateManager.evaluate();
    return {
      'has_activation':
          evaluation.verificationStatus !=
          LicenseVerificationStatus.notActivated,
      'status': evaluation.publicStatus,
      'cache': evaluation.cache,
      'evaluation': evaluation,
    };
  }

  Future<Map<String, dynamic>> checkDeviceActivationOnServer() async {
    try {
      final deviceId = await getDeviceId();
      final deviceFingerprint = await getDeviceFingerprint();
      if (deviceId == null ||
          deviceId.isEmpty ||
          deviceFingerprint == null ||
          deviceFingerprint.isEmpty) {
        return {
          'success': false,
          'activated': false,
          'status': 'needs_revalidation',
          'message': 'Unable to read device fingerprint.',
        };
      }

      final response = await _apiClient.getDeviceActivationStatus(
        deviceId: deviceId,
        deviceFingerprint: deviceFingerprint,
      );
      final statusCode = response['statusCode'] as int;
      final data = response['body'] as Map<String, dynamic>;
      final responseData = _mapValue(data['data']);
      final request = _extractRequestData(data);
      final requestStatus =
          _firstTextValue(request, ['status', 'requestStatus']) ??
          _firstTextValue(responseData, ['requestStatus']) ??
          _firstTextValue(data, ['requestStatus']);
      final status =
          (_shouldClearLocalActivationForServerStatus(requestStatus)
              ? requestStatus
              : null) ??
          _firstTextValue(responseData, ['status', 'licenseStatus']) ??
          requestStatus ??
          _extractRequestStatus(data, request, fallback: 'not_activated');
      final activated = _isServerActivated(data, responseData, status);

      if (statusCode == 404) {
        return {
          'success': false,
          'activated': false,
          'status': 'endpoint_not_found',
          'message': 'Device activation status endpoint was not found.',
        };
      }

      if (statusCode != 200 || data['success'] == false) {
        return {
          'success': false,
          'activated': false,
          'status': status,
          'message': _messageOrDefault(
            data['message'],
            'Device activation status check failed.',
          ),
        };
      }

      if (!activated) {
        final rejectionReason = _extractRejectionReason(data, request);
        if (_shouldClearLocalActivationForServerStatus(status)) {
          await clearActivation();
          // السيرفر هو مصدر الحقيقة هنا: سجّل الرفض/الحظر بشكل صريح
          // بدل الاعتماد على أي كاش محلي قديم قد يقول إنه مفعّل.
          await _saveActivationBlockStatus(status);
        }

        return {
          'success': true,
          'activated': false,
          'status': status,
          'rejectionReason': rejectionReason,
          'message': _messageOrDefault(
            data['message'],
            'Device is not active.',
          ),
        };
      }

      // السيرفر أكّد إن الجهاز مفعّل فعليًا، فأي حظر قديم محفوظ يصير لاغيًا.
      await _clearActivationBlockStatus();

      final saved = await _saveServerActivationResponse(
        data: data,
        deviceId: deviceId,
        deviceFingerprint: deviceFingerprint,
      );
      if (saved['success'] == true) {
        return saved;
      }

      final requestId = _extractRequestId(data, request);
      final assignedCode = _extractAssignedCode(data, request);
      if (requestId != null && requestId.isNotEmpty) {
        await _storage.savePendingRequest(
          requestId: requestId,
          status: status,
          assignedCode: assignedCode,
        );
      }

      return {
        ...saved,
        'requestId': requestId,
        'assignedCode': assignedCode,
        'status': status,
      };
    } catch (error, stackTrace) {
      if (ActivationApiClient.isConnectivityError(error)) {
        return {
          'success': false,
          'activated': false,
          'status': 'offline',
          'message': _networkErrorMessage('checking device activation'),
        };
      }

      appLog(
        'Device activation status check failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return {
        'success': false,
        'activated': false,
        'status': 'error',
        'message': 'Unable to check device activation status.',
      };
    }
  }

  Future<Map<String, dynamic>> createActivationRequest() async {
    try {
      final deviceId = await getDeviceId();
      if (deviceId == null || deviceId.isEmpty) {
        return {
          'success': false,
          'status': 'needs_revalidation',
          'message':
              'تعذر قراءة بصمة الجهاز. يلزم التحقق قبل إرسال طلب التفعيل.',
        };
      }
      final response = await _apiClient.createActivationRequest(
        deviceId: deviceId,
      );
      final statusCode = response['statusCode'] as int;
      final data = response['body'] as Map<String, dynamic>;

      if (data['success'] != true) {
        return {
          'success': false,
          'message': _messageOrDefault(data['message'], 'Activation failed'),
        };
      }

      if (statusCode != 200 && statusCode != 201) {
        return {
          'success': false,
          'message': _messageOrDefault(
            data['message'],
            'فشل إرسال طلب التفعيل',
          ),
        };
      }

      final responseData = _mapValue(data['data']);
      final requestId = responseData?['requestId']?.toString();
      final status = responseData?['status']?.toString() ?? 'pending';

      if (requestId == null || requestId.isEmpty) {
        return {
          'success': false,
          'message': 'لم يتم استلام رقم الطلب من الخادم',
        };
      }

      await _storage.savePendingRequest(requestId: requestId, status: status);
      // طلب جديد => امسح أي حظر قديم حتى ما يبقى التطبيق محجوب بسبب رفض سابق.
      await _clearActivationBlockStatus();

      return {
        'success': true,
        'status': status,
        'requestId': requestId,
        'deviceId': responseData?['deviceId']?.toString() ?? deviceId,
        'createdAt': responseData?['createdAt']?.toString(),
        'message': _messageOrDefault(data['message'], 'تم إرسال طلب التفعيل'),
      };
    } catch (error, stackTrace) {
      if (ActivationApiClient.isConnectivityError(error)) {
        return {
          'success': false,
          'message': _networkErrorMessage('إرسال طلب التفعيل'),
        };
      }

      appLog(
        'Activation request failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return {
        'success': false,
        'message': 'تعذر إرسال طلب التفعيل حاليًا. يرجى المحاولة مرة أخرى.',
      };
    }
  }

  Future<Map<String, dynamic>> getRequestStatus({String? requestId}) async {
    try {
      final savedRequest = await _storage.getSavedPendingRequest();
      final effectiveRequestId =
          requestId ?? savedRequest?['requestId']?.toString();
      if (effectiveRequestId == null || effectiveRequestId.isEmpty) {
        return {'success': false, 'message': 'لا يوجد طلب تفعيل محفوظ'};
      }

      final deviceId = await getDeviceId();
      if (deviceId == null || deviceId.isEmpty) {
        return {
          'success': false,
          'status': 'needs_revalidation',
          'message':
              'تعذر قراءة بصمة الجهاز. يلزم إعادة التحقق قبل متابعة حالة التفعيل.',
        };
      }
      final response = await _apiClient.getRequestStatus(
        requestId: effectiveRequestId,
        deviceId: deviceId,
      );
      final statusCode = response['statusCode'] as int;
      final data = response['body'] as Map<String, dynamic>;
      final request = _extractRequestData(data);
      final status = _extractRequestStatus(data, request, fallback: '');
      final assignedCode = _extractAssignedCode(data, request);
      final rejectionReason = _extractRejectionReason(data, request);
      final responseMessage = data['message']?.toString();

      if (statusCode == 404 ||
          rejectionReason != null ||
          _looksLikeRejectedRequest(
            status: status,
            message: responseMessage,
          )) {
        await _storage.clearPendingRequest();
        return {
          'success': true,
          'requestId': effectiveRequestId,
          'status': 'rejected',
          'assignedCode': null,
          'rejectionReason': rejectionReason,
          'message': _messageOrDefault(
            responseMessage,
            'تم رفض الطلب، ويمكنك إرسال طلب جديد.',
          ),
        };
      }

      if (_shouldClearLocalActivationForServerStatus(status)) {
        await _storage.clearPendingRequest();
        return {
          'success': true,
          'requestId': effectiveRequestId,
          'status': status,
          'assignedCode': assignedCode,
          'rejectionReason': rejectionReason,
          'message': _messageOrDefault(
            data['message'],
            'انتهى الطلب السابق. يمكنك إرسال طلب تفعيل جديد.',
          ),
        };
      }

      if (statusCode != 200) {
        return {
          'success': false,
          'message': _messageOrDefault(
            data['message'],
            'فشل التحقق من حالة الطلب',
          ),
        };
      }

      await _storage.savePendingRequest(
        requestId: effectiveRequestId,
        status: status,
        assignedCode: assignedCode,
      );

      return {
        'success': true,
        'requestId': effectiveRequestId,
        'status': status,
        'assignedCode': assignedCode,
        'rejectionReason': rejectionReason,
        'message': _messageOrDefault(data['message'], 'تم تحديث حالة الطلب'),
      };
    } catch (error, stackTrace) {
      if (ActivationApiClient.isConnectivityError(error)) {
        return {
          'success': false,
          'message': _networkErrorMessage('التحقق من حالة طلب التفعيل'),
        };
      }

      appLog(
        'Activation status check failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return {
        'success': false,
        'message': 'تعذر التحقق من حالة الطلب حاليًا. يرجى المحاولة مرة أخرى.',
      };
    }
  }

  Future<Map<String, dynamic>> activateWithRequest({
    required String activationCode,
    String? requestId,
  }) async {
    try {
      final normalizedCode = _normalizeActivationCode(activationCode);
      final savedRequest = await _storage.getSavedPendingRequest();
      final effectiveRequestId =
          requestId ?? savedRequest?['requestId']?.toString();
      if (effectiveRequestId == null || effectiveRequestId.isEmpty) {
        return {'success': false, 'message': 'Missing activation request ID.'};
      }

      final deviceId = await getDeviceId();
      if (deviceId == null || deviceId.isEmpty) {
        return {
          'success': false,
          'status': 'needs_revalidation',
          'message':
              'تعذر قراءة بصمة الجهاز. لا يمكن إكمال التفعيل قبل إعادة التحقق.',
        };
      }
      final deviceFingerprint = await getDeviceFingerprint();
      if (deviceFingerprint == null || deviceFingerprint.isEmpty) {
        return {
          'success': false,
          'status': 'needs_revalidation',
          'message':
              'تعذر قراءة بصمة الجهاز. لا يمكن إكمال التفعيل قبل إعادة التحقق.',
        };
      }
      final response = await _apiClient.activate(
        activationCode: normalizedCode,
        deviceId: deviceId,
        deviceFingerprint: deviceFingerprint,
        requestId: effectiveRequestId,
      );
      final statusCode = response['statusCode'] as int;
      final data = response['body'] as Map<String, dynamic>;
      final apiSuccess = data['success'] == true;

      if (data['success'] == false) {
        return {
          'success': false,
          'message': _messageOrDefault(data['message'], 'Activation failed'),
        };
      }

      if (statusCode != 200 && statusCode != 201 && !apiSuccess) {
        return {
          'success': false,
          'message': _messageOrDefault(data['message'], 'فشل تنفيذ التفعيل'),
        };
      }

      final activation = _extractActivationResponse(data);
      final licenseData = _extractActivationLicense(data) ?? activation;
      final responseData = _mapValue(data['data']);
      final activationMap = activation ?? <String, dynamic>{};
      final licenseMap = licenseData ?? <String, dynamic>{};
      final signature =
          data['signature']?.toString() ??
          responseData?['signature']?.toString() ??
          activation?['signature']?.toString();
      final token =
          data['token']?.toString() ??
          responseData?['token']?.toString() ??
          activation?['token']?.toString();

      final license =
          _mapValue(data['license']) ??
          _mapValue(data['activation']) ??
          _mapValue(responseData?['license']) ??
          _mapValue(responseData?['activation']) ??
          licenseData ??
          activation;
      final claims =
          _mapValue(data['claims']) ??
          _mapValue(responseData?['claims']) ??
          _mapValue(activation?['claims']) ??
          license;

      if (activation == null || activation.isEmpty) {
        return {
          'success': false,
          'message': 'تعذر استلام بيانات الترخيص من الخادم.',
        };
      }

      // التحقق من البيانات إذا كانت موجودة
      final responseDeviceId =
          licenseMap['deviceId']?.toString() ??
          activationMap['deviceId']?.toString();
      if (responseDeviceId != null &&
          responseDeviceId.isNotEmpty &&
          responseDeviceId != deviceId) {
        return {
          'success': false,
          'message': 'بيانات التفعيل المستلمة لا تطابق هذا الجهاز.',
        };
      }

      final signedCode =
          licenseMap['activationCode']?.toString() ??
          licenseMap['code']?.toString() ??
          activationMap['activationCode']?.toString() ??
          activationMap['code']?.toString();
      if (signedCode != null &&
          _normalizeActivationCode(signedCode) != normalizedCode) {
        return {
          'success': false,
          'message': 'كود التفعيل المستلم من السيرفر غير مطابق.',
        };
      }

      // إذا كانت هناك signature، تحقق من التوقيع الرقمي
      if (signature != null && signature.isNotEmpty) {
        final validation = await _stateManager.validateLicenseEnvelope(
          licenseEnvelope: _buildLicenseEnvelope(
            activationData: activation,
            signature: signature,
            deviceId: deviceId,
            token: token,
          ),
          now: DateTime.now(),
        );

        if (!validation.isValid) {
          return {
            'success': false,
            'message': 'تعذر التحقق من التوقيع الرقمي للترخيص.',
          };
        }
      }

      // حفظ البيانات محليا
      try {
        if (signature != null && signature.isNotEmpty) {
          await _completeLocalActivation(
            activationData: activation,
            signature: signature,
            token: token,
          );
        } else if (token != null && token.isNotEmpty) {
          await _completeServerTokenActivation(
            activationData: activation,
            token: token,
          );
        } else {
          final now = DateTime.now();
          final type =
              activation['type']?.toString() ??
              _classifyLicenseType(activation);
          final envelope = _buildLicenseEnvelope(
            activationData: activation,
            signature: '',
            deviceId: deviceId,
          );
          final state = <String, dynamic>{
            'licenseBlob': jsonEncode(envelope),
            'licenseStatus': 'valid',
            'failureReason': null,
            'licenseType': type,
            'licenseId':
                activation['licenseId']?.toString() ??
                activation['id']?.toString(),
            'deviceHash': deviceId,
            'lastValidationAt': now.toIso8601String(),
            'offlineGraceUntil':
                _stateManager
                    .computeOfflineGraceUntil(now: now, licenseType: type)
                    .toIso8601String(),
            'lastKnownServerTime': now.toIso8601String(),
            'expiresAt': activation['expiresAt']?.toString(),
            'activatedAt':
                activation['activatedAt']?.toString() ?? now.toIso8601String(),
            'revalidationAnchorAt':
                activation['activatedAt']?.toString() ?? now.toIso8601String(),
            'serverStatus': activation['status']?.toString(),
            'tamperDetected': false,
          };
          await _persistCache(state);
          await _storage.clearLegacySensitiveState();
          await _storage.clearPendingRequest();
          await _clearActivationBlockStatus();
        }
      } catch (saveError, saveStackTrace) {
        appLog(
          'Activation succeeded on server but local persistence failed.',
          name: 'ActivationService',
          error: saveError,
          stackTrace: saveStackTrace,
        );
      }

      return {
        'success': true,
        'message': _messageOrDefault(data['message'], 'تم التفعيل بنجاح'),
      };
    } catch (error, stackTrace) {
      if (ActivationApiClient.isConnectivityError(error)) {
        return {
          'success': false,
          'message': _networkErrorMessage('تنفيذ التفعيل'),
        };
      }

      appLog(
        'Activation failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return {
        'success': false,
        'message': 'تعذر تنفيذ التفعيل حاليًا. يرجى المحاولة مرة أخرى.',
      };
    }
  }

  Future<bool> activate(String activationCode) async {
    final result = await activateWithRequest(activationCode: activationCode);
    return result['success'] == true;
  }

  Future<bool> isActivated() async {
    final info = await getActivationInfo();
    final status = info['status']?.toString();
    return status == 'valid' || status == 'grace_period';
  }

  Future<bool> checkActivationSilently() async {
    try {
      return await isActivated();
    } catch (_) {
      return false;
    }
  }

  Future<void> clearActivation() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await _storage.clearLicenseCache();
      await _storage.clearLegacySensitiveState();
      await _storage.clearPendingRequest();
      await prefs.remove(_criticalOperationDepthKey);
      await prefs.remove(_sessionStartedAtKey);
      // A later, genuinely new activation needs its own first-activation
      // slot; retaining this would incorrectly reuse the old license's time.
      await prefs.remove(_revalidationAnchorKey);
      await prefs.remove(_revalidationAnchorVersionKey);
      await prefs.remove(_firstServerRevalidationAnchorKey);
      activationInfoChanged.value = <String, dynamic>{
        'has_activation': false,
        'status': 'not_activated',
      };
    } catch (_) {}
  }

  Future<Map<String, dynamic>> getActivationInfo({
    bool forceServerValidation = false,
  }) async {
    Map<String, dynamic>? savedState;
    try {
      // A scheduled check must reach the server. Local block/evaluation data
      // may be used for passive startup only, never as its final decision.
      savedState = await _readSavedLicenseState();
      savedState = await _stabilizeRevalidationAnchor(savedState);
      savedState = await _repairServerTokenCache(savedState);
      if (!forceServerValidation && savedState == null) {
        final blockStatus = await _readActivationBlockStatus();
        final blocked = _blockedActivationInfo(blockStatus);
        if (blocked != null) return blocked;
      }
      final savedToken = _licenseTokenFromCache(savedState);
      if (savedToken == null) {
        return _activationInfoFromLocalEvaluation();
      }

      // Startup and passive checks should be quick: evaluate the local license
      // state and only contact the server when the caller explicitly asks.
      if (!forceServerValidation) {
        return _activationInfoFromLocalEvaluation();
      }

      // Cache is stale or empty, proceed with network validation
      final savedDeviceId =
          savedState?['deviceId']?.toString() ?? await getDeviceId();
      final savedDeviceFingerprint =
          savedState?['deviceFingerprint']?.toString() ??
          await getDeviceFingerprint();

      if (savedDeviceId == null ||
          savedDeviceId.isEmpty ||
          savedDeviceFingerprint == null ||
          savedDeviceFingerprint.isEmpty) {
        await clearActivation();
        return {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details': 'device_fingerprint_unavailable',
        };
      }

      // The device-status endpoint is the server's current source of truth
      // for this deployment. It is also the endpoint used by the activation
      // screen, whereas license/validate currently rejects issued tokens with
      // 401. Use the same authoritative status check for startup and daily
      // revalidation.
      final serverStatus = await checkDeviceActivationOnServer();
      if (serverStatus['success'] == true &&
          serverStatus['activated'] == true) {
        final localInfo = await _activationInfoFromLocalEvaluation();
        // Publish the server-confirmed state so screens can render this
        // session from the local snapshot without issuing their own request.
        activationInfoChanged.value = Map<String, dynamic>.from(localInfo);
        return {
          ...localInfo,
          'server_validated': true,
        };
      }
      if (serverStatus['status']?.toString() == 'not_activated') {
        final inactiveInfo = {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details': serverStatus['message']?.toString(),
        };
        activationInfoChanged.value = Map<String, dynamic>.from(inactiveInfo);
        return inactiveInfo;
      }

      // The token-validation endpoint is authoritative for an existing
      // activation. Request/device status endpoints are used by the
      // activation UI, but may not yet reflect a newly issued token; they
      // must not erase a valid local license before token validation gets a
      // chance to run.
      final validation = await _apiClient.validateLicense(
        licenseToken: savedToken,
        deviceId: savedDeviceId,
        deviceFingerprint: savedDeviceFingerprint,
        clientTime: DateTime.now().toUtc().toIso8601String(),
      );
      final statusCode = validation['statusCode'] as int;
      final body = validation['body'] as Map<String, dynamic>;
      final responseData = _mapValue(body['data']);
      final validationStatus = _firstTextValue(
        responseData,
        ['status', 'licenseStatus'],
      ) ?? _firstTextValue(body, ['status', 'licenseStatus']);
      // Backend versions may report a successful validation by status rather
      // than a boolean `valid` field. Treat both response shapes as valid.
      final isValid =
          responseData?['valid'] == true ||
          body['valid'] == true ||
          _isActiveServerStatus(validationStatus);

      if (statusCode != 200 || body['success'] == false || !isValid) {
        await clearActivation();
        return {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details':
              responseData?['status']?.toString() ??
              body['message']?.toString() ??
              'license_validation_failed',
        };
      }

      final refreshedToken = responseData?['token']?.toString();
      final tokenHeader = _mapValue(responseData?['tokenHeader']);
      final claims = _mapValue(responseData?['claims']);
      final updatedState = Map<String, dynamic>.from(savedState ?? {});
      if (refreshedToken != null && refreshedToken.isNotEmpty) {
        updatedState['licenseToken'] = refreshedToken;
      }
      if (tokenHeader != null) {
        updatedState['tokenHeader'] = tokenHeader;
      }
      if (claims != null) {
        updatedState['claims'] = claims;
      }
      updatedState['deviceId'] = savedDeviceId;
      updatedState['deviceFingerprint'] = savedDeviceFingerprint;
      final validatedAt = DateTime.now().toUtc().toIso8601String();
      updatedState['lastValidationTime'] = validatedAt;
      updatedState['lastValidationAt'] = validatedAt;
      updatedState['lastKnownServerTime'] = validatedAt;
      updatedState['offlineGraceUntil'] =
          _stateManager
              .computeOfflineGraceUntil(
                now: DateTime.parse(validatedAt),
                licenseType: _resolveLicenseType(updatedState),
              )
              .toIso8601String();
      updatedState['licenseStatus'] = 'valid';
      await _persistCache(updatedState);
      await _clearActivationBlockStatus();
      final validatedInfo = {
        'has_activation': true,
        'status': 'valid',
        'activation_type': _resolveLicenseTypeFromActivation({
          'type': claims?['type'],
          'expiresAt': updatedState['expiresAt'],
          'licenseType': updatedState['licenseType'],
        }),
        'license_id': claims?['licenseId']?.toString(),
        'expires_at': updatedState['expiresAt']?.toString(),
        'remaining_days':
            updatedState['expiresAt']?.toString() == null
                ? null
                : _calculateRemainingDays(updatedState['expiresAt'].toString()),
      };
      activationInfoChanged.value = Map<String, dynamic>.from(validatedInfo);

      return {
        ...validatedInfo,
        // This distinguishes a real server response from a local fallback
        // after a transport failure. Scheduled checks must never accept the
        // latter as success.
        'server_validated': true,
        'activation_type': _resolveLicenseTypeFromActivation({
          'type': claims?['type'],
          'expiresAt': updatedState['expiresAt'],
          'licenseType': updatedState['licenseType'],
        }),
        'license_id': claims?['licenseId']?.toString(),
        'next_revalidation_at':
            _fallbackNextRevalidationAt(updatedState)?.toIso8601String(),
        'signature_details': responseData?['status']?.toString(),
        'allow_login': true,
        'can_use_current_session': true,
      };
    } catch (error, stackTrace) {
      appLog(
        'Activation info read failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );

      final savedToken = _licenseTokenFromCache(savedState);
      final localLicenseBlob = savedState?['licenseBlob']?.toString().trim();

      if (savedToken == null) {
        return {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details': 'no_saved_activation',
        };
      }

      if (localLicenseBlob == null || localLicenseBlob.isEmpty) {
        await clearActivation();
        return {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details': 'stale_activation_without_local_license',
        };
      }

      // أي خطأ غير متوقع هنا (سواء انقطاع اتصال أو غيره) ما لازم يمنح
      // دخول تلقائي. نرجع لقواعد تقييم الكاش المحلي الواضحة (فترة
      // السماح دون اتصال، درجة الثقة...)، وإذا فشل التقييم نفسه
      // نرفض الدخول (fail-closed) بدل منحه.
      try {
        final result = await _evaluateLicenseState();
        final status = result['status']?.toString() ?? 'not_activated';
        final cache = result['cache'] as Map<String, dynamic>?;
        final evaluation = result['evaluation'] as LicenseEvaluationResult?;

        if (status == 'not_activated' || cache == null) {
          await clearActivation();
          return {'has_activation': false, 'status': 'not_activated'};
        }

        final expiresAt = cache['expiresAt']?.toString();
        final remainingDays =
            expiresAt == null || expiresAt.isEmpty
                ? null
                : _calculateRemainingDays(expiresAt);

        return {
          'has_activation': true,
          'status': evaluation?.publicStatus ?? status,
          'license_id': cache['licenseId'],
          'activation_type': _resolveLicenseType(cache),
          'expires_at': expiresAt,
          'remaining_days': remainingDays,
          'offline_grace_until':
              evaluation?.offlineGraceUntil?.toIso8601String() ??
              cache['offlineGraceUntil'],
          'next_revalidation_at':
              evaluation?.nextRevalidationAt?.toIso8601String(),
          'signature_details':
              cache['failureReason']?.toString() ?? evaluation?.reason,
          'verification_status': evaluation?.verificationStatus.name ?? status,
          'security_trust': evaluation?.trustScore?.toPublicMap(),
          'can_use_current_session': evaluation?.canUseCurrentSession == true,
          'allow_login': evaluation?.allowLogin == true,
        };
      } catch (_) {
        // فشل حتى تقييم الكاش المحلي => رفض الدخول، لا منحه أبدًا.
        return {
          'has_activation': false,
          'status': 'not_activated',
          'signature_details': 'license_check_failed',
        };
      }
    }
  }

  Future<Map<String, dynamic>?> getServerActivationInfo() async {
    try {
      final savedState = await _readSavedLicenseState();
      final savedDeviceId =
          savedState?['deviceId']?.toString() ?? await getDeviceId();
      final savedDeviceFingerprint =
          savedState?['deviceFingerprint']?.toString() ??
          await getDeviceFingerprint();

      if (savedDeviceId == null ||
          savedDeviceId.isEmpty ||
          savedDeviceFingerprint == null ||
          savedDeviceFingerprint.isEmpty) {
        return null;
      }

      final response = await _apiClient.getDeviceActivationStatus(
        deviceId: savedDeviceId,
        deviceFingerprint: savedDeviceFingerprint,
      );
      final statusCode = response['statusCode'] as int;
      final body = response['body'] as Map<String, dynamic>;
      final responseData = _mapValue(body['data']) ?? body;
      final status = responseData?['status']?.toString().trim().toLowerCase();
      final activated =
          body['activated'] == true ||
          responseData?['activated'] == true ||
          _isActiveServerStatus(status);

      if (statusCode != 200 || body['success'] != true || !activated) {
        return null;
      }

      final claims = _mapValue(responseData?['claims']);
      final license = _mapValue(responseData?['license']);
      final activationType =
          responseData?['activation_type']?.toString().trim() ??
          license?['type']?.toString().trim() ??
          claims?['licenseType']?.toString().trim();
      final expiresAt =
          license?['expiresAt']?.toString() ?? claims?['expiresAt']?.toString();
      final remainingDays =
          expiresAt == null || expiresAt.isEmpty
              ? null
              : _calculateRemainingDays(expiresAt);

      return {
        'has_activation': true,
        'status': status ?? 'active',
        'activation_type':
            activationType == null || activationType.isEmpty
                ? null
                : activationType,
        'license_id':
            license?['id']?.toString() ?? claims?['licenseId']?.toString(),
        'expires_at': expiresAt,
        'remaining_days': remainingDays,
        'allow_login': true,
        'can_use_current_session': true,
      };
    } catch (error, stackTrace) {
      appLog(
        'Server-only activation lookup failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return null;
    }
  }

  Future<void> beginCriticalOperation() async {
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getInt(_criticalOperationDepthKey) ?? 0;
    await prefs.setInt(_criticalOperationDepthKey, current + 1);
  }

  Future<void> endCriticalOperation() async {
    final prefs = await SharedPreferences.getInstance();
    final current = prefs.getInt(_criticalOperationDepthKey) ?? 0;
    if (current <= 1) {
      await prefs.remove(_criticalOperationDepthKey);
      return;
    }
    await prefs.setInt(_criticalOperationDepthKey, current - 1);
  }

  Future<bool> isInCriticalOperation() async {
    final prefs = await SharedPreferences.getInstance();
    return (prefs.getInt(_criticalOperationDepthKey) ?? 0) > 0;
  }

  Future<void> markSessionStarted() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _sessionStartedAtKey,
      DateTime.now().toIso8601String(),
    );
  }

  Future<Map<String, dynamic>> attemptBackgroundRevalidation() async {
    if (await isInCriticalOperation()) {
      return {
        'success': false,
        'status': 'deferred',
        'message': 'تم تأجيل فحص الترخيص لأن هناك عملية حساسة جارية.',
      };
    }

    try {
      final savedState = await _readSavedLicenseState();
      final savedToken = _licenseTokenFromCache(savedState);
      if (savedToken == null) {
        return {
          'success': false,
          'status': 'not_activated',
          'message': 'لا يوجد licenseToken محفوظ.',
        };
      }

      final deviceId =
          savedState?['deviceId']?.toString() ?? await getDeviceId();
      final deviceFingerprint =
          savedState?['deviceFingerprint']?.toString() ??
          await getDeviceFingerprint();

      if (deviceId == null ||
          deviceId.isEmpty ||
          deviceFingerprint == null ||
          deviceFingerprint.isEmpty) {
        await clearActivation();
        return {
          'success': false,
          'status': 'not_activated',
          'message': 'تعذر قراءة بصمة الجهاز.',
        };
      }

      final validation = await _apiClient.validateLicense(
        licenseToken: savedToken,
        deviceId: deviceId,
        deviceFingerprint: deviceFingerprint,
        clientTime: DateTime.now().toUtc().toIso8601String(),
      );
      final body = validation['body'] as Map<String, dynamic>;
      final data = _mapValue(body['data']);

      if (body['success'] != true || data?['valid'] != true) {
        await clearActivation();
        return {
          'success': false,
          'status': data?['status']?.toString() ?? 'invalid',
          'message': _messageOrDefault(body['message'], 'License invalid'),
        };
      }

      final updated = Map<String, dynamic>.from(savedState ?? {});
      final refreshedToken = data?['token']?.toString();
      if (refreshedToken != null && refreshedToken.isNotEmpty) {
        updated['licenseToken'] = refreshedToken;
      }
      final tokenHeader = _mapValue(data?['tokenHeader']);
      final claims = _mapValue(data?['claims']);
      if (tokenHeader != null) updated['tokenHeader'] = tokenHeader;
      if (claims != null) updated['claims'] = claims;
      updated['deviceId'] = deviceId;
      updated['deviceFingerprint'] = deviceFingerprint;
      updated['lastValidationTime'] = DateTime.now().toIso8601String();
      updated['licenseStatus'] = 'valid';
      await _persistCache(updated);
      activationInfoChanged.value = {
        'has_activation': true,
        'status': 'valid',
        'activation_type': updated['licenseType']?.toString() ?? 'permanent',
        'license_id': updated['licenseId']?.toString(),
        'expires_at': updated['expiresAt']?.toString(),
        'remaining_days':
            updated['expiresAt']?.toString() == null
                ? null
                : _calculateRemainingDays(updated['expiresAt'].toString()),
      };

      return {
        'success': true,
        'status': data?['status']?.toString() ?? 'valid',
        'message': _messageOrDefault(
          body['message'],
          'License revalidated successfully',
        ),
      };
    } catch (error, stackTrace) {
      appLog(
        'License revalidation failed.',
        name: 'ActivationService',
        error: error,
        stackTrace: stackTrace,
      );
      return {
        'success': false,
        'status': 'validation_failed',
        'message': 'تعذر إعادة التحقق من الترخيص.',
      };
    }
  }

  Future<Map<String, dynamic>?> getSavedPendingRequest() {
    return _storage.getSavedPendingRequest();
  }

  Future<void> clearPendingRequest() {
    return _storage.clearPendingRequest();
  }

  Future<void> clearPendingRequestCode() {
    return _storage.clearPendingRequestCode();
  }

  Future<void> checkDatabase() async {
    // Legacy no-op retained for backward compatibility.
  }
}
