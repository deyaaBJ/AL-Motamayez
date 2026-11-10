import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:motamayez/constant/constant.dart';
import 'package:motamayez/providers/auth_provider.dart';
import 'package:motamayez/screens/activation_page.dart';
import 'package:motamayez/screens/internet_connection_check_screen.dart';
import 'package:motamayez/services/activation_service.dart';
import 'package:motamayez/services/local_backup_service.dart';
import 'package:motamayez/utils/app_logger.dart';

class LicenseSessionGuard with WidgetsBindingObserver {
  LicenseSessionGuard._();

  static final LicenseSessionGuard instance = LicenseSessionGuard._();
  final ActivationService _activationService = ActivationService();
  Timer? _timer;
  bool _checking = false;
  void start({
    required AuthProvider authProvider,
    required NavigatorState navigator,
  }) {
    stop();
    unawaited(_scheduleNext(authProvider: authProvider, navigator: navigator));
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _checking = false;
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {}

  @override
  void didChangeViewFocus(dynamic event) {}

  Future<void> _scheduleNext({
    required AuthProvider authProvider,
    required NavigatorState navigator,
  }) async {
    if (!authProvider.isLoggedIn) return;

    Map<String, dynamic> info;
    try {
      info = await _activationService.getActivationInfo(
        forceServerValidation: false,
      );
    } catch (error, stackTrace) {
      appLog(
        'License session guard could not read the local schedule.',
        name: 'LicenseSessionGuard',
        error: error,
        stackTrace: stackTrace,
      );
      // A missing local schedule means the next action is an immediate
      // server check, not permission to keep using the current session.
      info = <String, dynamic>{};
    }
    if (!authProvider.isLoggedIn) return;

    final status = info['status']?.toString();
    if (info['has_activation'] != true ||
        (status != 'valid' && status != 'grace_period')) {
      print(
        '[LicenseSessionGuard] no valid activation; '
        'no validation timer will be scheduled. status: $status',
      );
      return;
    }

    final deadline = _nextImportantDeadline(info);
    print(
      '[LicenseSessionGuard] stored next_revalidation_at: '
      '${info['next_revalidation_at']} | '
      'revalidation_anchor_at: ${info['revalidation_anchor_at']} | '
      'deadline: ${deadline?.time} | '
      'now: ${DateTime.now()}',
    );
    if (deadline == null) {
      // Login must not trigger a server validation. If the local schedule is
      // unavailable, use the temporary recheck interval as a safe fallback.
      final licenseType = info['activation_type']?.toString().toLowerCase();
      final interval =
          licenseType == 'temporary'
              ? const Duration(days: 1)
              : const Duration(days: 1);
      _timer = Timer(interval, () {
        unawaited(
          _handleDueTime(authProvider: authProvider, navigator: navigator),
        );
      });
      return;
    }

    final now = DateTime.now();
    final nextCheckAt = deadline.time;
    final delay =
        nextCheckAt.isAfter(now)
            ? nextCheckAt.difference(now)
            : const Duration(seconds: 1);

    _timer = Timer(delay, () {
      print(
        '[LicenseSessionGuard] validation timer fired at ${DateTime.now()} '
        'for deadline $nextCheckAt',
      );
      unawaited(
        _handleDueTime(authProvider: authProvider, navigator: navigator),
      );
    });
  }

  _LicenseSessionDeadline? _nextImportantDeadline(Map<String, dynamic> info) {
    final candidates = <_LicenseSessionDeadline>[];
    final status = info['status']?.toString();

    final expiresAt = _parseDate(info['expires_at']);
    if (expiresAt != null) {
      candidates.add(_LicenseSessionDeadline(time: expiresAt));
    }

    if (status == 'grace_period') {
      final offlineGraceUntil = _parseDate(info['offline_grace_until']);
      if (offlineGraceUntil != null) {
        candidates.add(_LicenseSessionDeadline(time: offlineGraceUntil));
      }
    } else {
      final nextRevalidationAt = _parseDate(info['next_revalidation_at']);
      if (nextRevalidationAt != null) {
        candidates.add(_LicenseSessionDeadline(time: nextRevalidationAt));
      }
    }

    if (candidates.isEmpty) return null;
    candidates.sort((a, b) => a.time.compareTo(b.time));
    return candidates.first;
  }

  DateTime? _parseDate(dynamic value) {
    final raw = value?.toString();
    if (raw == null || raw.isEmpty) return null;
    return DateTime.tryParse(raw);
  }

  Future<bool> _handleDueTime({
    required AuthProvider authProvider,
    required NavigatorState navigator,
  }) async {
    if (_checking || !authProvider.isLoggedIn) return false;

    print(
      '[LicenseSessionGuard] starting required server validation at ${DateTime.now()}',
    );

    _checking = true;
    try {
      final hasInternet = await _hasInternetConnection();
      if (!hasInternet) {
        _checking = false;
        if (!navigator.mounted) return false;
        navigator.pushAndRemoveUntil(
          MaterialPageRoute(
            builder:
                (_) => InternetConnectionCheckScreen(
                  onRetry: () async {
                    final retryHasInternet = await _hasInternetConnection();
                    if (!retryHasInternet) {
                      return false;
                    }
                    final validated = await _handleDueTime(
                      authProvider: authProvider,
                      navigator: navigator,
                    );
                    if (validated && navigator.mounted) {
                      navigator.pushNamedAndRemoveUntil(
                        '/home',
                        (route) => false,
                      );
                    }
                    return validated;
                  },
                ),
          ),
          (route) => false,
        );
        return false;
      }

      // Never accept the local cache as the result of a scheduled check.
      // The server is the authority once the scheduled recheck deadline is reached.
      final info = await _activationService.getActivationInfo(
        forceServerValidation: true,
      );

      if (!authProvider.isLoggedIn) return false;

      final status = info['status']?.toString();
      if ((status == 'valid' || status == 'grace_period') &&
          info['server_validated'] == true) {
        _checking = false;
        await _scheduleNext(authProvider: authProvider, navigator: navigator);
        return true;
      }

      // The service can return a local cache as a safe fallback after a
      // transport error. At a due time that is not a successful check: require
      // the connection screen instead of treating it as an invalid license.
      if (status == 'valid' || status == 'grace_period') {
        _checking = false;
        if (!navigator.mounted) return false;
        navigator.pushAndRemoveUntil(
          MaterialPageRoute(
            builder:
                (_) => InternetConnectionCheckScreen(
                  onRetry: () async {
                    final retryHasInternet = await _hasInternetConnection();
                    if (!retryHasInternet) return false;
                    final validated = await _handleDueTime(
                      authProvider: authProvider,
                      navigator: navigator,
                    );
                    if (validated && navigator.mounted) {
                      navigator.pushNamedAndRemoveUntil(
                        '/home',
                        (route) => false,
                      );
                    }
                    return validated;
                  },
                ),
          ),
          (route) => false,
        );
        return false;
      }

      await _endSession(
        authProvider: authProvider,
        navigator: navigator,
        info: info,
      );
      return false;
    } catch (error, stackTrace) {
      appLog(
        'License session guard failed.',
        name: 'LicenseSessionGuard',
        error: error,
        stackTrace: stackTrace,
      );
      _checking = false;
      await _endSession(
        authProvider: authProvider,
        navigator: navigator,
        info: {
          'status': 'error',
          'signature_details': 'server_validation_failed',
        },
      );
      return false;
    }
  }

  Future<void> _endSession({
    required AuthProvider authProvider,
    required NavigatorState navigator,
    required Map<String, dynamic> info,
  }) async {
    stop();
    if (!authProvider.isLoggedIn) return;

    await authProvider.logout(
      beforeLogoutBackup: () async {
        final localBackup = LocalBackupService();
        await localBackup.init();
        await localBackup.backupNow();
      },
    );
    if (!navigator.mounted) return;

    final status = info['status']?.toString();
    final reason = info['signature_details']?.toString();
    final expired =
        status == 'expired' ||
        reason == 'license_expired' ||
        reason == 'temporary_license_expired';

    navigator.pushAndRemoveUntil(
      MaterialPageRoute(
        builder:
            (_) => ActivationPage(
              initialMessage:
                  expired
                      ? 'انتهت مدة الاشتراك. يرجى إرسال طلب تجديد ثم إدخال كود التفعيل الجديد بعد الموافقة.'
                      : reason ??
                          'تحتاج عملية التفعيل إلى إعادة تحقق من السيرفر.',
              renewalMode: expired,
            ),
      ),
      (route) => false,
    );
  }

  Future<bool> _hasInternetConnection() async {
    try {
      final host = Uri.parse(AppConstants.activationBaseUrl).host;
      final addresses = await InternetAddress.lookup(host);
      return addresses.isNotEmpty;
    } catch (_) {
      return false;
    }
  }
}

class _LicenseSessionDeadline {
  const _LicenseSessionDeadline({required this.time});

  final DateTime time;
}
