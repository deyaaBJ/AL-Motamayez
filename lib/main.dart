import 'dart:async';
import 'dart:io';
import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:motamayez/constant/constant.dart';
import 'package:motamayez/providers/debt_provider.dart';
import 'package:motamayez/providers/cashier_activity_provider.dart';
import 'package:motamayez/screens/purchase_invoices_list_page.dart';
import 'package:motamayez/screens/sales_history_screen.dart';
import 'package:motamayez/screens/cashier_activity_screen.dart';
import 'package:motamayez/screens/csuppliers_list_page.dart';
import 'package:provider/provider.dart';
import 'package:window_manager/window_manager.dart';
import 'package:sqflite_common_ffi/sqflite_ffi.dart';
import 'dart:developer';

import 'db/db_helper.dart';
import 'providers/auth_provider.dart';
import 'providers/customer_provider.dart';
import 'providers/sales_provider.dart';
import 'providers/reports_provider.dart';
import 'providers/settings_provider.dart';
import 'providers/product_provider.dart';
import 'providers/sidebar_provider.dart';
import 'providers/purchase_invoice_provider.dart';
import 'providers/purchase_item_provider.dart';
import 'providers/supplier_provider.dart';
import 'providers/expense_provider.dart';
import 'providers/temporary_invoice_provider.dart';
import 'providers/batch_provider.dart';
import 'providers/opening_balance_provider.dart';
import 'services/local_backup_service.dart';

import 'screens/auth/login.dart';
import 'screens/home.dart';
import 'screens/products.dart';
import 'screens/pos/pos_screen.dart';
import 'screens/customers_screen.dart';
import 'screens/reports_screen.dart';
import 'screens/settings/settings_screen.dart';
import 'screens/purchase_invoice_page.dart';

import 'screens/expenses_page.dart';
import 'screens/activation_page.dart';
import 'screens/internet_connection_check_screen.dart';
import 'screens/batches_screen.dart';
import 'screens/opening_balance_screen.dart';
import 'services/activation_service.dart';
import 'package:intl/date_symbol_data_local.dart';

final GlobalKey<NavigatorState> navigatorKey = GlobalKey<NavigatorState>();
final RouteObserver<ModalRoute<void>> routeObserver =
    RouteObserver<ModalRoute<void>>();

void main() async {
  // تهيئة التواريخ العربية
  await initializeDateFormatting('ar', null);

  // تهيئة Flutter
  WidgetsFlutterBinding.ensureInitialized();

  // ========== تهيئة Windows ==========
  if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
    // تهيئة قاعدة البيانات
    sqfliteFfiInit();
    databaseFactory = databaseFactoryFfi;

    // تهيئة النافذة
    await windowManager.ensureInitialized();
    await windowManager.setTitle('المتميز');
    await windowManager.setMinimumSize(const Size(1000, 600));
  }

  if (Platform.isWindows) {
    FlutterError.onError = (FlutterErrorDetails details) {
      final errorMessage = details.exceptionAsString();

      if (errorMessage.contains('viewId') ||
          errorMessage.contains('Accessibility') ||
          errorMessage.contains('accessibility_plugin') ||
          errorMessage.contains('FlutterViewId')) {
        return;
      }

      FlutterError.dumpErrorToConsole(details);
    };

    PlatformDispatcher.instance.onError = (error, stack) {
      final errorStr = error.toString();
      if (errorStr.contains('viewId') ||
          errorStr.contains('Accessibility') ||
          errorStr.contains('accessibility_plugin')) {
        return true;
      }
      return false;
    };
  }

  // ========== تهيئة قاعدة البيانات ==========
  final dbHelper = DBHelper();
  await dbHelper.db;

  // ========== تهيئة Auth Provider ==========
  final authProvider = AuthProvider();

  // ========== تشغيل التطبيق ==========
  runApp(
    MultiProvider(
      providers: [
        ChangeNotifierProvider.value(value: authProvider),
        ChangeNotifierProvider(create: (_) => CustomerProvider()),
        ChangeNotifierProvider(create: (_) => SalesProvider()),
        ChangeNotifierProvider(create: (_) => ReportsProvider()),
        ChangeNotifierProvider(create: (_) => SettingsProvider()),
        ChangeNotifierProvider(create: (_) => ProductProvider()),
        ChangeNotifierProvider(create: (_) => SideBarProvider()),
        ChangeNotifierProvider(create: (_) => DebtProvider()),
        ChangeNotifierProvider(create: (_) => PurchaseInvoiceProvider()),
        ChangeNotifierProvider(create: (_) => PurchaseItemProvider()),
        ChangeNotifierProvider(create: (_) => SupplierProvider()),
        ChangeNotifierProvider(create: (_) => ExpenseProvider()),
        ChangeNotifierProvider(create: (_) => TemporaryInvoiceProvider()),
        ChangeNotifierProvider(create: (_) => BatchProvider()),
        ChangeNotifierProvider(create: (_) => OpeningBalanceProvider()),
        ChangeNotifierProvider(create: (_) => CashierActivityProvider()),
        ChangeNotifierProvider(create: (_) => LocalBackupService()),
      ],
      child: const MotamayezApp(),
    ),
  );
}

class MotamayezApp extends StatefulWidget {
  const MotamayezApp({super.key});

  @override
  State<MotamayezApp> createState() => _MotamayezAppState();
}

class _MotamayezAppState extends State<MotamayezApp> with WindowListener {
  @override
  void initState() {
    super.initState();
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.addListener(this);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) async {
      await context.read<LocalBackupService>().init();
    });
  }

  @override
  void dispose() {
    if (Platform.isWindows || Platform.isLinux || Platform.isMacOS) {
      windowManager.removeListener(this);
    }
    super.dispose();
  }

  @override
  void onWindowClose() async {
    final authProvider = context.read<AuthProvider>();

    if (authProvider.isLoggedIn) {
      log('🔄 Creating backup before window close...');
      await authProvider.backupAndCleanOnClose();
    }

    await windowManager.destroy();
  }

  // main.dart
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      navigatorKey: navigatorKey,
      navigatorObservers: [routeObserver],
      debugShowCheckedModeBanner: false,
      title: 'المتميز',
      builder: (context, child) {
        return _ActivationWarningAppOverlay(child: child!);
      },
      theme: ThemeData(
        primarySwatch: Colors.purple,
        fontFamily: 'Poppins',
        useMaterial3: true,
      ),
      home: const AppEntry(),
      routes: {
        '/login': (_) => const LoginScreen(),
        '/home': (_) => const MainScreen(),
        '/product': (_) => const ProductsScreen(),
        '/products': (_) => const ProductsScreen(), // ✅ أضف هذا
        '/pos': (_) => const PosScreen(),
        '/customer': (_) => const CustomersScreen(),
        '/customers': (_) => const CustomersScreen(), // ✅ أضف هذا
        '/salesHistory': (_) => const SalesHistoryScreen(),
        '/report': (_) => const ReportsScreen(),
        '/settings': (_) => const SettingsScreen(),
        '/purchaseInvoice': (_) => const PurchaseInvoicePage(),
        '/purchaseInvoicesList': (_) => const PurchaseInvoicesListPage(),
        '/suppliers': (_) => const SuppliersListPage(),
        '/expenses': (_) => const ExpensesPage(),
        '/activation': (_) => const ActivationPage(),
        '/batches': (_) => const BatchesScreen(),
        '/openingBalance': (_) => const OpeningBalanceScreen(),
        '/cashier': (_) => const CashierActivityScreen(),
      },
    );
  }
}

/// =================================================
/// App Entry - نقطة الدخول مع فحص التفعيل
/// =================================================
class AppEntry extends StatefulWidget {
  const AppEntry({super.key});

  @override
  State<AppEntry> createState() => _AppEntryState();
}

class _AppEntryState extends State<AppEntry> with WidgetsBindingObserver {
  static const bool _showActivationWarningPreview = false;
  late Future<Map<String, dynamic>> _activationCheck = Future.value({
    'status': 'loading',
  });
  String? _activationWarningLabel;
  bool _showActivationWarning = false;
  DateTime? _warningDeadline;
  bool _lastKnownInternet = true;
  bool _requiresActivationCheckGate = false;
  Timer? _activationWarningTimer;
  Timer? _activationDeadlineTimer;
  int _activationPageSeed = DateTime.now().microsecondsSinceEpoch;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrapActivationFlow();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _activationWarningTimer?.cancel();
    _activationDeadlineTimer?.cancel();
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      unawaited(_refreshActivationGateOnResume());
    }
  }

  Future<void> _bootstrapActivationFlow() async {
    final localInfo = await ActivationService().getInitialActivationInfo();
    if (!mounted) return;

    final hasInternet = await _hasInternetConnection();
    if (!mounted) return;
    _lastKnownInternet = hasInternet;
    final activationDeadline = _activationDeadline(localInfo);
    _requiresActivationCheckGate =
        _needsActivationGate(localInfo) ||
        (activationDeadline != null &&
            !activationDeadline.isAfter(DateTime.now()));

    if (hasInternet) {
      // The server is authoritative at startup so a remotely deactivated
      // device cannot enter using an old local license cache.  Do not arm a
      // local timer first: this request may replace an old schedule with the
      // one derived from the server's revalidateAfter value.
      _activationCheck = _checkActivation(forceServerValidation: true);
    } else {
      _updateActivationWarning(localInfo);
      _activationCheck = Future.value(_activationInfoForStartup(localInfo));
    }
    setState(() {});
  }

  Future<void> _refreshActivationGateOnResume() async {
    final localInfo = await ActivationService().getInitialActivationInfo();
    if (!mounted) return;

    final deadline = _activationDeadline(localInfo);
    if (deadline == null || deadline.isAfter(DateTime.now())) return;

    final hasInternet = await _hasInternetConnection();
    if (!mounted) return;

    setState(() {
      _lastKnownInternet = hasInternet;
      _requiresActivationCheckGate = true;
      if (hasInternet) {
        _activationPageSeed = DateTime.now().microsecondsSinceEpoch;
      }
    });

    await _runScheduledActivationCheck();
  }

  DateTime? _activationDeadline(Map<String, dynamic> info) {
    final status = info['status']?.toString();
    final values = <DateTime>[];

    final expiresAt = info['expires_at']?.toString();
    final expires = expiresAt == null ? null : DateTime.tryParse(expiresAt);
    if (expires != null) values.add(expires);

    final nextRevalidationAt = info['next_revalidation_at']?.toString();
    final nextRevalidation =
        nextRevalidationAt == null
            ? null
            : DateTime.tryParse(nextRevalidationAt);
    if (nextRevalidation != null) values.add(nextRevalidation);

    if (status == 'grace_period') {
      final offlineGraceUntil = info['offline_grace_until']?.toString();
      final offlineGrace =
          offlineGraceUntil == null
              ? null
              : DateTime.tryParse(offlineGraceUntil);
      if (offlineGrace != null) values.add(offlineGrace);
    }

    if (values.isEmpty) return null;
    values.sort();
    return values.first;
  }

  bool _needsActivationGate(Map<String, dynamic> info) {
    final status = info['status']?.toString();
    return status == 'session_only' ||
        status == 'needs_revalidation' ||
        status == 'clock_tampering_detected' ||
        status == 'runtime_suspicious';
  }

  void _updateActivationWarning(Map<String, dynamic> info) {
    _activationWarningTimer?.cancel();
    _activationWarningTimer = null;
    _activationDeadlineTimer?.cancel();
    _activationDeadlineTimer = null;

    final status = info['status']?.toString();
    final now = DateTime.now();

    DateTime? deadline;
    if (status == 'expired') {
      final expiresAt = info['expires_at']?.toString();
      deadline = expiresAt == null ? null : DateTime.tryParse(expiresAt);
    } else {
      final nextRevalidationAt = info['next_revalidation_at']?.toString();
      deadline =
          nextRevalidationAt == null
              ? null
              : DateTime.tryParse(nextRevalidationAt);
      // Offline grace is relevant only after the daily validation is due.
      // For a valid license it is commonly the activation timestamp (and may
      // already be in the past), so treating it as a deadline causes an
      // immediate, erroneous validation.
      if (status == 'grace_period') {
        final offlineGraceUntil = info['offline_grace_until']?.toString();
        final graceDeadline =
            offlineGraceUntil == null
                ? null
                : DateTime.tryParse(offlineGraceUntil);
        if (graceDeadline != null) deadline = graceDeadline;
      }
    }

    final warningAt =
        deadline == null ? null : deadline.subtract(const Duration(minutes: 5));
    print(
      '[ActivationSchedule] stored next_revalidation_at: '
      '${info['next_revalidation_at']} | activated_at: ${info['activated_at']} | '
      'revalidation_anchor_at: ${info['revalidation_anchor_at']} | '
      'expires_at: ${info['expires_at']} | '
      'offline_grace_until: ${info['offline_grace_until']} | status: $status | '
      'deadline: $deadline | warningAt: $warningAt | now: $now',
    );
    final shouldShowWarning =
        _showActivationWarningPreview ||
        (warningAt != null &&
            !warningAt.isAfter(now) &&
            deadline != null &&
            deadline.isAfter(now));

    if (!mounted) return;
    setState(() {
      _warningDeadline = deadline;
      _showActivationWarning = shouldShowWarning;
      _activationWarningLabel =
          shouldShowWarning
              ? 'تنبيه: حان موعد الفحص، يلزم الاتصال بالإنترنت'
              : null;
    });

    if (warningAt != null) {
      final warningDelay =
          warningAt.isAfter(now) ? warningAt.difference(now) : Duration.zero;
      _activationWarningTimer = Timer(warningDelay, () {
        print(
          '[ActivationSchedule] warning timer fired at ${DateTime.now()} '
          'for deadline $deadline',
        );
        if (!mounted) return;
        setState(() {
          _showActivationWarning = true;
          _activationWarningLabel =
              'تنبيه: حان موعد الفحص، يلزم الاتصال بالإنترنت';
        });
      });
    }

    if (deadline != null) {
      final delay =
          deadline.isAfter(now) ? deadline.difference(now) : Duration.zero;
      _activationDeadlineTimer = Timer(delay, () {
        print(
          '[ActivationSchedule] validation timer fired at ${DateTime.now()} '
          'for deadline $deadline',
        );
        unawaited(_runScheduledActivationCheck());
      });
    }
  }

  Future<void> _runScheduledActivationCheck() async {
    print(
      '[ActivationSchedule] starting required server validation at ${DateTime.now()}',
    );
    final hasInternet = await _hasInternetConnection();
    if (!mounted) return;

    if (!hasInternet) {
      print('[ActivationSchedule] no internet at scheduled validation');
      setState(() {
        _lastKnownInternet = false;
        _requiresActivationCheckGate = true;
        _showActivationWarning = false;
        _activationWarningLabel = null;
      });
      return;
    }

    setState(() {
      _lastKnownInternet = true;
      _requiresActivationCheckGate = true;
      _activationPageSeed = DateTime.now().microsecondsSinceEpoch;
      _showActivationWarning = false;
      _activationWarningLabel = null;
    });

    final result = await _checkActivation(forceServerValidation: true);
    print('[ActivationSchedule] server validation result: $result');
    if (!mounted) return;

    // A DNS lookup alone is not proof that the activation server was reached.
    // Do not allow a cached "valid" result to pass a due scheduled check.
    final status = result['status']?.toString();
    if ((status == 'valid' || status == 'grace_period') &&
        result['server_validated'] != true) {
      setState(() {
        _lastKnownInternet = false;
        _requiresActivationCheckGate = true;
      });
      return;
    }

    setState(() {
      _activationCheck = Future.value(result);
      if (status == 'not_activated' ||
          status == 'expired' ||
          status == 'error') {
        _activationPageSeed = DateTime.now().microsecondsSinceEpoch;
      }
    });
  }

  Map<String, dynamic> _offlineActivationResult(Map<String, dynamic> info) {
    final status = info['status']?.toString() ?? 'not_activated';
    if (status == 'valid' || status == 'grace_period') {
      return {
        'status': status,
        'activation_type': info['activation_type'],
        'remaining_days': info['remaining_days'],
        'message': info['signature_details']?.toString(),
      };
    }

    if (status == 'expired') {
      return {
        'status': 'expired',
        'message':
            'انتهت مدة الاشتراك. يرجى إرسال طلب تجديد ثم إدخال كود التفعيل الجديد بعد الموافقة.',
      };
    }

    if (status == 'needs_revalidation' ||
        status == 'session_only' ||
        status == 'clock_tampering_detected' ||
        status == 'runtime_suspicious') {
      return {
        'status': status,
        'message': info['signature_details']?.toString(),
      };
    }

    return {'status': status};
  }

  Map<String, dynamic> _activationInfoForStartup(
    Map<String, dynamic> localInfo,
  ) {
    final status =
        localInfo['status']?.toString() ??
        (localInfo['has_activation'] == true ? 'valid' : null);
    final canUseCurrentSession = localInfo['can_use_current_session'] == true;
    final allowLogin = localInfo['allow_login'] == true;

    if (status == 'valid' || status == 'grace_period') {
      return {
        'status': status,
        'activation_type': localInfo['activation_type'],
        'remaining_days': localInfo['remaining_days'],
        'message': localInfo['signature_details']?.toString(),
      };
    }

    if (status == 'not_activated') {
      return {'status': 'not_activated'};
    }

    if (status == 'expired') {
      return {
        'status': 'expired',
        'message': localInfo['signature_details']?.toString(),
      };
    }

    if (status == 'session_only' ||
        status == 'needs_revalidation' ||
        status == 'clock_tampering_detected' ||
        status == 'runtime_suspicious') {
      return {
        'status': status,
        'message': localInfo['signature_details']?.toString(),
        'can_use_current_session': canUseCurrentSession,
        'allow_login': allowLogin,
      };
    }

    return {
      'status': status ?? 'not_activated',
      'message': localInfo['signature_details']?.toString(),
    };
  }

  Future<bool> _retryConnectivityAndActivation() async {
    final hasInternet = await _hasInternetConnection();
    if (!mounted) return false;

    if (!hasInternet) {
      setState(() {
        _lastKnownInternet = false;
      });
      return false;
    }

    final result = await _checkActivation(forceServerValidation: true);
    if (!mounted) return false;

    final status = result['status']?.toString();
    final serverCheckSucceeded =
        (status == 'valid' || status == 'grace_period') &&
        result['server_validated'] == true;
    final serverReturnedFinalStatus =
        status == 'not_activated' || status == 'expired';

    // DNS being available is not enough. Keep this screen visible when the
    // activation request itself failed, so a temporary outage cannot become
    // an activation request screen or a loading loop.
    if (!serverCheckSucceeded && !serverReturnedFinalStatus) {
      setState(() {
        _lastKnownInternet = false;
        _requiresActivationCheckGate = true;
      });
      return false;
    }

    setState(() {
      _lastKnownInternet = true;
      _activationPageSeed = DateTime.now().microsecondsSinceEpoch;
      _activationCheck = Future.value(result);
    });
    return true;
  }

  // main.dart - AppEntry
  Future<Map<String, dynamic>> _checkActivation({
    bool forceServerValidation = false,
  }) async {
    try {
      final activationService = ActivationService();
      var info = await activationService.getActivationInfo(
        forceServerValidation: forceServerValidation,
      );

      var status = info['status'];
      var signatureDetails = info['signature_details']?.toString();

      var hasActivation = info['has_activation'] == true;

      if (!forceServerValidation &&
          status is String &&
          (status == 'session_only' ||
              status == 'needs_revalidation' ||
              status == 'clock_tampering_detected' ||
              status == 'runtime_suspicious')) {
        final serverInfo = await activationService.getActivationInfo(
          forceServerValidation: true,
        );
        final serverStatus = serverInfo['status'];
        if (serverStatus == 'valid' || serverStatus == 'grace_period') {
          return {
            'status': serverStatus,
            'activation_type': serverInfo['activation_type'],
            'remaining_days': serverInfo['remaining_days'],
            'message': serverInfo['signature_details']?.toString(),
          };
        }

        info = serverInfo;
        status = info['status'];
        signatureDetails = info['signature_details']?.toString();
        hasActivation = info['has_activation'] == true;
      }

      if (!hasActivation) {
        _updateActivationWarning(info);
        return {'status': 'not_activated'};
      }

      switch (status) {
        case 'valid':
        case 'grace_period':
          _updateActivationWarning(info);
          return {
            'status': status,
            'server_validated': info['server_validated'] == true,
            'activation_type': info['activation_type'],
            'remaining_days': info['remaining_days'],
            'message': signatureDetails ?? info['message']?.toString(),
          };

        case 'session_only':
        case 'needs_revalidation':
        case 'clock_tampering_detected':
        case 'runtime_suspicious':
        case 'not_activated':
          _updateActivationWarning(info);
          return {
            'status': status,
            'message': signatureDetails ?? info['message']?.toString(),
          };

        case 'invalid':
        case 'expired':
          _updateActivationWarning(info);
          return {
            'status': 'expired',
            'message':
                info['message']?.toString() ??
                signatureDetails ??
                'انتهت مدة الاشتراك. يرجى إرسال طلب تجديد ثم إدخال كود التفعيل الجديد بعد الموافقة.',
          };

        case 'error':
          _updateActivationWarning(info);
          return {
            'status': hasActivation ? 'error' : 'not_activated',
            'error':
                info['error']?.toString() ??
                signatureDetails ??
                status?.toString(),
          };

        default:
          _updateActivationWarning(info);
          return {
            'status': 'error',
            'error':
                info['error']?.toString() ??
                signatureDetails ??
                status?.toString(),
          };
      }
    } catch (e) {
      final errorText = e.toString();
      return {'status': 'error', 'error': errorText, 'offline': true};
    }
  }

  Future<bool> _hasInternetConnection() async {
    try {
      final uri = Uri.parse(AppConstants.activationBaseUrl);
      final host = uri.host;
      if (host.isEmpty) return false;

      final addresses = await InternetAddress.lookup(host);
      return addresses.isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  @override
  Widget build(BuildContext context) {
    final content =
        !_lastKnownInternet && _requiresActivationCheckGate
            ? InternetConnectionCheckScreen(
              onRetry: _retryConnectivityAndActivation,
            )
            : FutureBuilder<Map<String, dynamic>>(
              future: _activationCheck,
              builder: (context, snapshot) {
                if (snapshot.connectionState == ConnectionState.waiting) {
                  return _buildLoadingScreen();
                }

                if (snapshot.hasError) {
                  return _buildErrorScreen(snapshot.error.toString());
                }

                final data = snapshot.data ?? const <String, dynamic>{};
                final status = data['status']?.toString();

                switch (status) {
                  case 'valid':
                  case 'grace_period':
                    return const LoginScreen();
                  case 'expired':
                    return ActivationPage(
                      initialMessage: data['message']?.toString(),
                      renewalMode: true,
                    );
                  case 'session_only':
                  case 'needs_revalidation':
                  case 'clock_tampering_detected':
                  case 'runtime_suspicious':
                  case 'not_activated':
                    return _lastKnownInternet
                        ? ActivationPage(
                          initialMessage: data['message']?.toString(),
                        )
                        : InternetConnectionCheckScreen(
                          onRetry: _retryConnectivityAndActivation,
                        );
                  case 'error':
                    return _lastKnownInternet
                        ? ActivationPage(
                          initialMessage:
                              data['error']?.toString() ??
                              'تعذر قراءة حالة التفعيل',
                        )
                        : InternetConnectionCheckScreen(
                          onRetry: _retryConnectivityAndActivation,
                        );
                  default:
                    return _buildLoadingScreen();
                }
              },
            );

    return content;
  }

  Widget _buildLoadingScreen() {
    return const Scaffold(
      body: Center(
        child: Column(
          mainAxisAlignment: MainAxisAlignment.center,
          children: [
            CircularProgressIndicator(
              valueColor: AlwaysStoppedAnimation<Color>(Colors.purple),
            ),
            SizedBox(height: 20),
            Text('جاري فحص التفعيل...', style: TextStyle(fontSize: 18)),
          ],
        ),
      ),
    );
  }

  Widget _buildErrorScreen(String error) {
    return Scaffold(
      body: Center(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              const Icon(Icons.warning, size: 60, color: Colors.orange),
              const SizedBox(height: 20),
              const Text(
                'خطأ في فحص التفعيل',
                style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
              ),
              const SizedBox(height: 10),
              Text(
                error,
                textAlign: TextAlign.center,
                style: const TextStyle(color: Colors.grey),
              ),
              const SizedBox(height: 30),
              ElevatedButton(
                onPressed: () {
                  setState(() {
                    _activationCheck = _checkActivation();
                  });
                },
                child: const Text('إعادة المحاولة'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _ActivationWarningAppOverlay extends StatefulWidget {
  const _ActivationWarningAppOverlay({required this.child});

  final Widget child;

  @override
  State<_ActivationWarningAppOverlay> createState() =>
      _ActivationWarningAppOverlayState();
}

class _ActivationWarningAppOverlayState
    extends State<_ActivationWarningAppOverlay> {
  static const _label = 'تنبيه: حان موعد الفحص، يلزم الاتصال بالإنترنت';
  Timer? _warningTimer;
  Timer? _hideTimer;
  bool _wasLoggedIn = false;
  bool _showWarning = false;
  DateTime? _warningDeadline;
  final ValueNotifier<double> _horizontalOffset = ValueNotifier(0);

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final isLoggedIn = context.read<AuthProvider>().isLoggedIn;

    if (isLoggedIn && !_wasLoggedIn) {
      _wasLoggedIn = true;
      _scheduleWarning();
    } else if (!isLoggedIn && _wasLoggedIn) {
      _wasLoggedIn = false;
      _showWarning = false;
      _warningTimer?.cancel();
      _hideTimer?.cancel();
      _warningTimer = null;
      _hideTimer = null;
    }
  }

  Future<void> _scheduleWarning() async {
    _warningTimer?.cancel();
    _hideTimer?.cancel();
    if (mounted) setState(() => _showWarning = false);

    final info = await ActivationService().getInitialActivationInfo();
    if (!mounted || !context.read<AuthProvider>().isLoggedIn) return;

    final deadline = _getWarningDeadline(info);
    if (deadline == null) return;
    _warningDeadline = deadline;

    final now = DateTime.now();
    final warningAt = deadline.subtract(const Duration(minutes: 5));
    if (now.isBefore(warningAt)) {
      _warningTimer = Timer(warningAt.difference(now), _showScheduledWarning);
    } else if (now.isBefore(deadline)) {
      _showScheduledWarning();
    }

    final hideDelay = deadline.difference(now);
    if (!hideDelay.isNegative) {
      _hideTimer = Timer(hideDelay, () {
        if (!mounted) return;
        setState(() {
          _showWarning = false;
          _warningDeadline = null;
        });
      });
    }
  }

  void _showScheduledWarning() {
    if (!mounted) return;
    setState(() => _showWarning = true);
  }

  DateTime? _getWarningDeadline(Map<String, dynamic> info) {
    final status = info['status']?.toString();
    final dates = <DateTime>[];

    final nextRevalidation = DateTime.tryParse(
      info['next_revalidation_at']?.toString() ?? '',
    );
    if (nextRevalidation != null) dates.add(nextRevalidation);

    final expiresAt = DateTime.tryParse(info['expires_at']?.toString() ?? '');
    if (expiresAt != null) dates.add(expiresAt);

    final offlineGrace = DateTime.tryParse(
      info['offline_grace_until']?.toString() ?? '',
    );
    if (status == 'grace_period' && offlineGrace != null) {
      dates.add(offlineGrace);
    }

    if (dates.isEmpty) return null;
    dates.sort();
    return dates.first;
  }

  @override
  void dispose() {
    _hideTimer?.cancel();
    _horizontalOffset.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isLoggedIn = context.watch<AuthProvider>().isLoggedIn;
    if (isLoggedIn && !_wasLoggedIn) {
      _wasLoggedIn = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _scheduleWarning();
      });
    } else if (!isLoggedIn && _wasLoggedIn) {
      _wasLoggedIn = false;
      _showWarning = false;
      _warningTimer?.cancel();
      _hideTimer?.cancel();
      _warningTimer = null;
      _hideTimer = null;
    }

    return Stack(
      children: [
        widget.child,
        if (isLoggedIn && _showWarning)
          Positioned(
            top: 12,
            left: 16,
            right: 16,
            child: Align(
              alignment: Alignment.topCenter,
              child: ConstrainedBox(
                constraints: BoxConstraints(maxWidth: 520),
                child: MouseRegion(
                  cursor: SystemMouseCursors.grab,
                  child: GestureDetector(
                    behavior: HitTestBehavior.opaque,
                    onPanUpdate: (details) {
                      final maxOffset =
                          (MediaQuery.sizeOf(context).width - 64) / 2;
                      final nextOffset =
                          _horizontalOffset.value + details.delta.dx;
                      _horizontalOffset.value =
                          nextOffset.clamp(-maxOffset, maxOffset).toDouble();
                    },
                    child: ValueListenableBuilder<double>(
                      valueListenable: _horizontalOffset,
                      builder: (context, offset, child) {
                        return Transform.translate(
                          offset: Offset(offset, 0),
                          child: child,
                        );
                      },
                      child: _ActivationWarningStrip(
                        label: _label,
                        deadline: _warningDeadline,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
      ],
    );
  }
}

class _ActivationWarningStrip extends StatefulWidget {
  const _ActivationWarningStrip({required this.label, required this.deadline});

  final String label;
  final DateTime? deadline;

  @override
  State<_ActivationWarningStrip> createState() =>
      _ActivationWarningStripState();
}

class _ActivationWarningStripState extends State<_ActivationWarningStrip> {
  Timer? _countdownTimer;
  Duration _remaining = Duration.zero;

  @override
  void initState() {
    super.initState();
    _refreshRemaining();
    _countdownTimer = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted) _refreshRemaining();
    });
  }

  @override
  void didUpdateWidget(covariant _ActivationWarningStrip oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.deadline != widget.deadline) _refreshRemaining();
  }

  @override
  void dispose() {
    _countdownTimer?.cancel();
    super.dispose();
  }

  void _refreshRemaining() {
    final deadline = widget.deadline;
    final remaining =
        deadline == null ? Duration.zero : deadline.difference(DateTime.now());
    setState(
      () => _remaining = remaining.isNegative ? Duration.zero : remaining,
    );
  }

  String get _countdownLabel {
    final minutes = _remaining.inMinutes
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    final seconds = _remaining.inSeconds
        .remainder(60)
        .toString()
        .padLeft(2, '0');
    return '$minutes:$seconds';
  }

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: Material(
        elevation: 10,
        borderRadius: BorderRadius.circular(14),
        color: const Color(0xFFFFF7ED),
        child: Container(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(14),
            border: Border.all(color: const Color(0xFFF59E0B)),
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(
                Icons.notifications_active_rounded,
                color: Color(0xFFC2410C),
              ),
              const SizedBox(width: 10),
              Flexible(
                child: Text(
                  widget.deadline == null
                      ? widget.label
                      : '${widget.label} — المتبقي: $_countdownLabel',
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(
                    color: Color(0xFF9A3412),
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
