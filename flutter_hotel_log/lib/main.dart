import 'dart:async';
import 'dart:convert';
import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_web_plugins/url_strategy.dart';
import 'package:intl/intl.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/admin_access.dart';
import 'models/auth_session.dart';
import 'models/key_issuance.dart';
import 'models/staff_roster_member.dart';
import 'services/api_service.dart';
import 'services/browser_connectivity.dart';
import 'utils/file_download.dart';
import 'utils/key_log_document_export.dart';
import 'utils/key_log_export.dart';
import 'widgets/inventory_distribution_chart.dart';
import 'widgets/key_status_badge.dart';
import 'widgets/staff_performance_chart.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  usePathUrlStrategy();
  runApp(const RamadaKeyLogApp());
}

/// Ramada by Wyndham Brand Theme Colors
class RamadaColors {
  static const Color burgundy = Color(0xFF7A1426);
  static const Color burgundyDark = Color(0xFF520B18);
  static const Color burgundyLight = Color(0xFF9E1F35);
  static const Color gold = Color(0xFFC5A059);
  static const Color goldLight = Color(0xFFDFBA76);
  static const Color goldContainer = Color(0xFFF9F3E8);
  static const Color charcoalDark = Color(0xFF101820);
  static const Color charcoalSurface = Color(0xFF18232D);
  static const Color charcoalRaised = Color(0xFF202D38);
  static const Color charcoalBorder = Color(0xFF344451);
  static const Color charcoalMuted = Color(0xFFA8B5C2);
  static const Color creamBg = Color(0xFFFBF9F5);
  static const Color white = Colors.white;

  // Status Colors
  static const Color success = Color(0xFF1B8755);
  static const Color successText = Color(0xFF166534);
  static const Color successBg = Color(0xFFE8F5E9);
  static const Color warning = Color(0xFFD97706);
  static const Color warningText = Color(0xFF92400E);
  static const Color warningBg = Color(0xFFFEF3C7);
  static const Color danger = Color(0xFFDC2626);
  static const Color dangerText = Color(0xFFB91C1C);
  static const Color dangerBg = Color(0xFFFEE2E2);
  static const Color carried = Color(0xFF7C3AED);
  static const Color carriedBg = Color(0xFFF3E8FF);
}

class RamadaLoadingView extends StatelessWidget {
  final String message;

  const RamadaLoadingView({
    super.key,
    required this.message,
  });

  @override
  Widget build(BuildContext context) => Scaffold(
        backgroundColor: RamadaColors.creamBg,
        body: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 300),
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 76,
                    height: 76,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [
                          RamadaColors.burgundyDark,
                          RamadaColors.burgundy,
                        ],
                      ),
                      borderRadius: BorderRadius.circular(24),
                      border: Border.all(
                        color: RamadaColors.gold.withValues(alpha: 0.75),
                        width: 2,
                      ),
                    ),
                    child: const Icon(
                      Icons.vpn_key_rounded,
                      color: RamadaColors.goldLight,
                      size: 36,
                    ),
                  ),
                  const SizedBox(height: 18),
                  const Text(
                    'RAMADA KEYS',
                    style: TextStyle(
                      color: RamadaColors.burgundyDark,
                      fontSize: 16,
                      fontWeight: FontWeight.w900,
                      letterSpacing: 2,
                    ),
                  ),
                  const SizedBox(height: 6),
                  Text(
                    message,
                    textAlign: TextAlign.center,
                    style: const TextStyle(
                      color: Colors.blueGrey,
                      fontSize: 13,
                    ),
                  ),
                  const SizedBox(height: 24),
                  const SizedBox(
                    width: 34,
                    height: 34,
                    child: CircularProgressIndicator(
                      strokeWidth: 3,
                      color: RamadaColors.gold,
                      backgroundColor: RamadaColors.goldContainer,
                      semanticsLabel: 'Loading',
                    ),
                  ),
                  const SizedBox(height: 20),
                  ClipRRect(
                    borderRadius: BorderRadius.circular(8),
                    child: const LinearProgressIndicator(
                      minHeight: 5,
                      color: RamadaColors.burgundy,
                      backgroundColor: RamadaColors.goldContainer,
                      semanticsLabel: 'Loading progress',
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );
}

class _NoInternetDialog extends StatelessWidget {
  final bool isChecking;
  final VoidCallback onRetry;

  const _NoInternetDialog({
    required this.isChecking,
    required this.onRetry,
  });

  @override
  Widget build(BuildContext context) => AlertDialog(
        icon: const Icon(Icons.wifi_off_rounded, color: RamadaColors.danger),
        title: const Text('No Internet'),
        content: Row(
          children: [
            if (isChecking) ...[
              const SizedBox(
                width: 20,
                height: 20,
                child: CircularProgressIndicator(strokeWidth: 2),
              ),
              const SizedBox(width: 14),
            ],
            Expanded(
              child: Text(
                isChecking
                    ? 'Reconnecting...'
                    : 'Connection lost. Waiting for the network to return.',
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: isChecking ? null : onRetry,
            child: Text(isChecking ? 'Reconnecting...' : 'Retry now'),
          ),
        ],
      );
}

class RamadaKeyLogApp extends StatefulWidget {
  final ApiService? apiService;

  const RamadaKeyLogApp({super.key, this.apiService});

  @override
  State<RamadaKeyLogApp> createState() => _RamadaKeyLogAppState();
}

class _RamadaKeyLogAppState extends State<RamadaKeyLogApp>
    with WidgetsBindingObserver {
  static const _idleLogoutDuration = Duration(minutes: 10);
  static const _themePreferenceKey = 'app_theme_mode';

  ThemeMode _themeMode = ThemeMode.system;
  late final ApiService _apiService;
  late final BrowserConnectivityMonitor _browserConnectivity;
  final GlobalKey<_HotelDashboardScreenState> _dashboardKey =
      GlobalKey<_HotelDashboardScreenState>();
  AuthSession? _session;
  bool _isRestoringSession = true;
  bool _isOffline = false;
  bool _isCheckingConnection = false;
  String? _authError;
  Timer? _idleLogoutTimer;
  DateTime? _lastActivityAt;
  StreamSubscription<bool>? _connectivitySubscription;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _apiService = widget.apiService ?? ApiService();
    _apiService.onConnectivityChanged = _handleConnectivityChange;
    _browserConnectivity = BrowserConnectivityMonitor();
    _isOffline = !_browserConnectivity.isOnline;
    _connectivitySubscription =
        _browserConnectivity.changes.listen(_handleBrowserConnectivityChange);
    _restoreSession();
  }

  @override
  void dispose() {
    _idleLogoutTimer?.cancel();
    _connectivitySubscription?.cancel();
    unawaited(_browserConnectivity.dispose());
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangePlatformBrightness() {
    if (_themeMode == ThemeMode.system) setState(() {});
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed && _session != null) {
      _scheduleIdleLogout();
    }
  }

  void _recordUserActivity() {
    if (_session == null) return;
    _lastActivityAt = DateTime.now();
    _scheduleIdleLogout();
  }

  void _scheduleIdleLogout() {
    _idleLogoutTimer?.cancel();
    if (_session == null) return;

    final lastActivity = _lastActivityAt ?? DateTime.now();
    _lastActivityAt = lastActivity;
    final remaining =
        _idleLogoutDuration - DateTime.now().difference(lastActivity);
    if (remaining <= Duration.zero) {
      unawaited(_logoutForInactivity());
      return;
    }
    _idleLogoutTimer =
        Timer(remaining, () => unawaited(_logoutForInactivity()));
  }

  Future<void> _logoutForInactivity() async {
    final session = _session;
    if (session == null) return;

    _idleLogoutTimer?.cancel();
    _idleLogoutTimer = null;
    _lastActivityAt = null;
    _apiService.accessToken = null;
    if (mounted) {
      setState(() {
        _session = null;
        _authError =
            'Signed out after 10 minutes of inactivity. Please sign in again.';
      });
    }

    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove('auth_access_token');
    } catch (error, stackTrace) {
      debugPrint('Could not clear the idle session token: $error\n$stackTrace');
    }
    unawaited(() async {
      try {
        await _apiService.logout(token: session.accessToken);
      } catch (error, stackTrace) {
        debugPrint('Server idle sign-out failed: $error\n$stackTrace');
      }
    }());
  }

  Future<void> _restoreSession() async {
    final preferences = await SharedPreferences.getInstance();
    final savedTheme = preferences.getString(_themePreferenceKey);
    if (mounted) {
      setState(() {
        _themeMode = switch (savedTheme) {
          'light' => ThemeMode.light,
          'dark' => ThemeMode.dark,
          _ => ThemeMode.system,
        };
      });
    }
    final token = preferences.getString('auth_access_token');
    if (token == null || token.isEmpty) {
      if (mounted) setState(() => _isRestoringSession = false);
      return;
    }

    try {
      final user = await _apiService.getCurrentUser(token: token);
      _apiService.accessToken = token;
      if (mounted) {
        setState(() {
          _session = AuthSession(accessToken: token, user: user);
          _isRestoringSession = false;
        });
        _lastActivityAt = DateTime.now();
        _scheduleIdleLogout();
      }
    } catch (error, stackTrace) {
      debugPrint('Could not restore sign-in session: $error\n$stackTrace');
      await preferences.remove('auth_access_token');
      _apiService.accessToken = null;
      if (mounted) {
        setState(() {
          _authError = error is ApiException && error.statusCode != 401
              ? 'Could not verify the saved session. Check the server and try again.'
              : null;
          _isRestoringSession = false;
        });
      }
    }
  }

  Future<void> _acceptSession(AuthSession session) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString('auth_access_token', session.accessToken);
    _apiService.accessToken = session.accessToken;
    if (!mounted) return;
    setState(() {
      _authError = null;
      _session = session;
    });
    _lastActivityAt = DateTime.now();
    _scheduleIdleLogout();
  }

  Future<void> _signOut() async {
    final session = _session;
    if (session == null) return;
    _idleLogoutTimer?.cancel();
    _idleLogoutTimer = null;
    _lastActivityAt = null;
    try {
      await _apiService.logout(token: session.accessToken);
    } catch (error, stackTrace) {
      debugPrint(
          'Server sign-out failed; clearing local session: $error\n$stackTrace');
    } finally {
      final preferences = await SharedPreferences.getInstance();
      await preferences.remove('auth_access_token');
      _apiService.accessToken = null;
      if (mounted) setState(() => _session = null);
    }
  }

  Future<void> _expireSession() async {
    _idleLogoutTimer?.cancel();
    _idleLogoutTimer = null;
    _lastActivityAt = null;
    final preferences = await SharedPreferences.getInstance();
    await preferences.remove('auth_access_token');
    _apiService.accessToken = null;
    if (mounted) setState(() => _session = null);
  }

  bool get _isDarkTheme =>
      _themeMode == ThemeMode.dark ||
      (_themeMode == ThemeMode.system &&
          WidgetsBinding.instance.platformDispatcher.platformBrightness ==
              Brightness.dark);

  void toggleTheme(Brightness currentBrightness) {
    final nextMode =
        currentBrightness == Brightness.dark ? ThemeMode.light : ThemeMode.dark;
    setState(() {
      _themeMode = nextMode;
    });
    unawaited(_persistTheme(nextMode));
  }

  Future<void> _persistTheme(ThemeMode mode) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setString(
        _themePreferenceKey,
        mode == ThemeMode.dark ? 'dark' : 'light',
      );
    } catch (error, stackTrace) {
      debugPrint('Could not save the selected theme: $error\n$stackTrace');
    }
  }

  void _handleBrowserConnectivityChange(bool isOnline) {
    if (!isOnline) {
      _handleConnectivityChange(false);
    } else if (_isOffline) {
      unawaited(_retryConnection());
    }
  }

  void _handleConnectivityChange(bool isOnline) {
    if (!mounted) {
      _isOffline = !isOnline;
      return;
    }
    if (!isOnline) {
      if (!_isOffline) setState(() => _isOffline = true);
      return;
    }
    if (!_isOffline) return;
    setState(() {
      _isOffline = false;
      _isCheckingConnection = false;
    });
    unawaited(_refreshAfterReconnect());
  }

  Future<void> _retryConnection() async {
    if (_isCheckingConnection) return;
    setState(() => _isCheckingConnection = true);
    try {
      await _apiService.wakeBackend();
    } finally {
      if (mounted && _isOffline) {
        setState(() => _isCheckingConnection = false);
      }
    }
  }

  Future<void> _refreshAfterReconnect() async {
    if (_session == null) return;
    await _dashboardKey.currentState?.refreshAfterReconnect();
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Ramada Keys - Doha Old Town',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      builder: (context, child) {
        Widget content = child ?? const SizedBox.shrink();
        if (_session != null) {
          content = Listener(
            behavior: HitTestBehavior.translucent,
            onPointerDown: (_) => _recordUserActivity(),
            onPointerMove: (_) => _recordUserActivity(),
            onPointerHover: (_) => _recordUserActivity(),
            onPointerSignal: (_) => _recordUserActivity(),
            child: Focus(
              canRequestFocus: false,
              onKeyEvent: (_, event) {
                if (event is KeyDownEvent || event is KeyRepeatEvent) {
                  _recordUserActivity();
                }
                return KeyEventResult.ignored;
              },
              child: content,
            ),
          );
        }
        if (!_isOffline) return content;
        return Stack(
          fit: StackFit.expand,
          children: [
            Positioned.fill(child: content),
            const ModalBarrier(
              dismissible: false,
              color: Color(0x99000000),
            ),
            Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: _NoInternetDialog(
                  isChecking: _isCheckingConnection,
                  onRetry: () => unawaited(_retryConnection()),
                ),
              ),
            ),
          ],
        );
      },
      theme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.light,
        scaffoldBackgroundColor: RamadaColors.creamBg,
        dividerColor: const Color(0xFFE2E8F0),
        textTheme: const TextTheme(
          displayLarge: TextStyle(color: Color(0xFF1F2937)),
          displayMedium: TextStyle(color: Color(0xFF1F2937)),
          displaySmall: TextStyle(color: Color(0xFF1F2937)),
          headlineLarge: TextStyle(color: Color(0xFF1F2937)),
          headlineMedium: TextStyle(color: Color(0xFF1F2937)),
          headlineSmall: TextStyle(color: Color(0xFF1F2937)),
          titleLarge: TextStyle(color: Color(0xFF1F2937)),
          titleMedium: TextStyle(color: Color(0xFF1F2937)),
          titleSmall: TextStyle(color: Color(0xFF1F2937)),
          bodyLarge: TextStyle(color: Color(0xFF1F2937)),
          bodyMedium: TextStyle(color: Color(0xFF1F2937)),
          bodySmall: TextStyle(color: Color(0xFF475569)),
          labelLarge: TextStyle(color: Color(0xFF1F2937)),
          labelMedium: TextStyle(color: Color(0xFF334155)),
          labelSmall: TextStyle(color: Color(0xFF475569)),
        ),
        cardTheme: const CardThemeData(
          color: Colors.white,
          surfaceTintColor: Colors.transparent,
        ),
        colorScheme: ColorScheme.fromSeed(
          seedColor: RamadaColors.burgundy,
          primary: RamadaColors.burgundy,
          secondary: RamadaColors.gold,
          surface: Colors.white,
        ),
        dataTableTheme: const DataTableThemeData(
          headingTextStyle: TextStyle(
            color: RamadaColors.burgundyDark,
            fontWeight: FontWeight.bold,
          ),
          dataTextStyle: TextStyle(color: Color(0xFF1F2937)),
        ),
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        brightness: Brightness.dark,
        scaffoldBackgroundColor: RamadaColors.charcoalDark,
        dividerColor: RamadaColors.charcoalBorder,
        cardTheme: const CardThemeData(
          color: RamadaColors.charcoalSurface,
          surfaceTintColor: Colors.transparent,
          elevation: 0,
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: RamadaColors.charcoalRaised,
          hintStyle: const TextStyle(color: RamadaColors.charcoalMuted),
          labelStyle: const TextStyle(color: RamadaColors.charcoalMuted),
          border: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: RamadaColors.charcoalBorder),
          ),
          enabledBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: RamadaColors.charcoalBorder),
          ),
          focusedBorder: OutlineInputBorder(
            borderRadius: BorderRadius.circular(8),
            borderSide: const BorderSide(color: RamadaColors.gold, width: 1.4),
          ),
        ),
        colorScheme: ColorScheme.fromSeed(
          seedColor: RamadaColors.burgundy,
          brightness: Brightness.dark,
          primary: RamadaColors.goldLight,
          secondary: RamadaColors.gold,
          surface: RamadaColors.charcoalSurface,
        ),
        dataTableTheme: const DataTableThemeData(
          headingRowColor: WidgetStatePropertyAll(RamadaColors.charcoalRaised),
          headingTextStyle: TextStyle(
            color: RamadaColors.goldLight,
            fontWeight: FontWeight.bold,
          ),
          dataRowColor: WidgetStatePropertyAll(RamadaColors.charcoalSurface),
          dataTextStyle: TextStyle(color: Color(0xFFF1F1F1)),
          dividerThickness: 0.8,
        ),
      ),
      home: _isRestoringSession
          ? const RamadaLoadingView(
              message: 'Restoring your secure session...',
            )
          : _session == null
              ? AuthScreen(
                  apiService: _apiService,
                  initialError: _authError,
                  onAuthenticated: _acceptSession,
                  onToggleTheme: toggleTheme,
                  isDark: _isDarkTheme,
                )
              : HotelDashboardScreen(
                  key: _dashboardKey,
                  session: _session!,
                  onLogout: _signOut,
                  onSessionExpired: _expireSession,
                  onToggleTheme: toggleTheme,
                  isDark: _isDarkTheme,
                  apiService: _apiService,
                ),
    );
  }
}

class AuthScreen extends StatefulWidget {
  final ApiService apiService;
  final Future<void> Function(AuthSession session) onAuthenticated;
  final ValueChanged<Brightness> onToggleTheme;
  final bool isDark;
  final String? initialError;

  const AuthScreen({
    super.key,
    required this.apiService,
    required this.onAuthenticated,
    required this.onToggleTheme,
    required this.isDark,
    this.initialError,
  });

  @override
  State<AuthScreen> createState() => _AuthScreenState();
}

class _AuthScreenState extends State<AuthScreen> {
  final _formKey = GlobalKey<FormState>();
  final _usernameController = TextEditingController();
  final _displayNameController = TextEditingController();
  final _passwordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isSignUp = false;
  bool _obscurePassword = true;
  bool _obscureConfirmPassword = true;
  bool _isSubmitting = false;
  bool _rememberUsername = false;
  bool _isWarmingBackend = true;
  bool _backendWarmupFailed = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _errorMessage = widget.initialError;
    unawaited(_restoreRememberedUsername());
    unawaited(_warmBackend());
  }

  @override
  void dispose() {
    _usernameController.dispose();
    _displayNameController.dispose();
    _passwordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  String? _validateUsername(String? value) {
    final username = value?.trim() ?? '';
    if (username.length < 3 || username.length > 64) {
      return 'Use 3 to 64 characters.';
    }
    if (!RegExp(r'^[a-zA-Z0-9._-]+$').hasMatch(username)) {
      return 'Use letters, numbers, dots, underscores or hyphens.';
    }
    return null;
  }

  String? _validatePassword(String? value) {
    if ((value ?? '').length < 8) return 'Use at least 8 characters.';
    if ((value ?? '').length > 128) return 'Password is too long.';
    return null;
  }

  Future<void> _warmBackend() async {
    final isAvailable = await widget.apiService.wakeBackend();
    if (!mounted) return;
    setState(() {
      _isWarmingBackend = false;
      _backendWarmupFailed = !isAvailable;
    });
  }

  Future<void> _restoreRememberedUsername() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      final remember = preferences.getBool('remember_username') ?? false;
      if (!mounted) return;
      setState(() {
        _rememberUsername = remember;
        if (remember) {
          _usernameController.text =
              preferences.getString('remembered_username') ?? '';
        }
      });
    } catch (error, stackTrace) {
      debugPrint('Could not restore remembered username: $error\n$stackTrace');
    }
  }

  Future<void> _setRememberUsername(bool remember) async {
    setState(() => _rememberUsername = remember);
    try {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool('remember_username', remember);
      if (!remember) await preferences.remove('remembered_username');
    } catch (error, stackTrace) {
      debugPrint('Could not update remembered username: $error\n$stackTrace');
    }
  }

  Future<void> _saveRememberedUsername() async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (_rememberUsername) {
        await preferences.setString(
          'remembered_username',
          _usernameController.text.trim(),
        );
      } else {
        await preferences.remove('remembered_username');
      }
    } catch (error, stackTrace) {
      debugPrint('Could not save remembered username: $error\n$stackTrace');
    }
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });
    try {
      final session = _isSignUp
          ? await widget.apiService.signUp(
              username: _usernameController.text.trim(),
              displayName: _displayNameController.text.trim(),
              password: _passwordController.text,
            )
          : await widget.apiService.login(
              username: _usernameController.text.trim(),
              password: _passwordController.text,
            );
      if (!_isSignUp) await _saveRememberedUsername();
      await widget.onAuthenticated(session);
    } catch (error, stackTrace) {
      debugPrint('Authentication request failed: $error\n$stackTrace');
      if (mounted) setState(() => _errorMessage = _userFriendlyError(error));
    } finally {
      if (mounted) setState(() => _isSubmitting = false);
    }
  }

  String _userFriendlyError(Object error) {
    if (error is ApiException) {
      if (error.statusCode == 401) return 'Username or password is incorrect.';
      if (error.statusCode == 409) {
        return 'That username is already registered. Please sign in.';
      }
      if (error.statusCode == 429) {
        return 'Too many attempts. Please wait 15 minutes and try again.';
      }
      if (error.statusCode >= 500) {
        return 'The sign-in service is temporarily unavailable.';
      }
      return error.message;
    }
    return 'Could not reach the sign-in service. Check your connection.';
  }

  Future<void> _showForgotPassword() async {
    var requestedUsername = '';
    var isSubmitting = false;
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          backgroundColor: RamadaColors.charcoalSurface,
          surfaceTintColor: Colors.transparent,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: const BorderSide(color: RamadaColors.charcoalBorder),
          ),
          title: Row(
            children: [
              Container(
                width: 42,
                height: 42,
                decoration: BoxDecoration(
                  color: RamadaColors.burgundy.withValues(alpha: 0.3),
                  borderRadius: BorderRadius.circular(12),
                  border: Border.all(
                    color: RamadaColors.gold.withValues(alpha: 0.5),
                  ),
                ),
                child: const Icon(
                  Icons.lock_reset_rounded,
                  color: RamadaColors.goldLight,
                ),
              ),
              const SizedBox(width: 12),
              const Expanded(
                child: Text(
                  'Forgot password?',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: 20,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'Enter your username. A reset request will be sent to a hotel administrator.',
                  style: TextStyle(
                    color: RamadaColors.charcoalMuted,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 18),
                TextField(
                  key: const ValueKey('forgot-username'),
                  autofocus: true,
                  textInputAction: TextInputAction.done,
                  onChanged: (value) => requestedUsername = value,
                  style: const TextStyle(
                    color: Colors.white,
                    fontWeight: FontWeight.w500,
                  ),
                  decoration: InputDecoration(
                    labelText: 'Username',
                    labelStyle:
                        const TextStyle(color: RamadaColors.charcoalMuted),
                    floatingLabelStyle:
                        const TextStyle(color: RamadaColors.goldLight),
                    filled: true,
                    fillColor: RamadaColors.charcoalRaised,
                    contentPadding: const EdgeInsets.symmetric(
                      horizontal: 16,
                      vertical: 16,
                    ),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide:
                          const BorderSide(color: RamadaColors.charcoalBorder),
                    ),
                    enabledBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide:
                          const BorderSide(color: RamadaColors.charcoalBorder),
                    ),
                    focusedBorder: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                      borderSide:
                          const BorderSide(color: RamadaColors.gold, width: 2),
                    ),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              style: TextButton.styleFrom(
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
              ),
              onPressed:
                  isSubmitting ? null : () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              style: FilledButton.styleFrom(
                backgroundColor: RamadaColors.burgundy,
                foregroundColor: Colors.white,
                padding:
                    const EdgeInsets.symmetric(horizontal: 18, vertical: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(10),
                ),
              ),
              onPressed: isSubmitting
                  ? null
                  : () async {
                      if (requestedUsername.trim().isEmpty) return;
                      setDialogState(() => isSubmitting = true);
                      try {
                        await widget.apiService.requestPasswordReset(
                          username: requestedUsername.trim(),
                        );
                        if (dialogContext.mounted) {
                          FocusScope.of(dialogContext).unfocus();
                          Navigator.pop(dialogContext);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              behavior: SnackBarBehavior.floating,
                              backgroundColor: RamadaColors.charcoalSurface,
                              elevation: 8,
                              margin: EdgeInsets.fromLTRB(20, 0, 20, 20),
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.all(Radius.circular(12)),
                                side: BorderSide(
                                  color: RamadaColors.gold,
                                  width: 0.7,
                                ),
                              ),
                              duration: Duration(seconds: 5),
                              content: Text(
                                'If the account exists, an administrator will receive the reset request.',
                                style: TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                            ),
                          );
                        }
                      } catch (error, stackTrace) {
                        debugPrint(
                          'Password reset request failed: $error\n$stackTrace',
                        );
                        if (dialogContext.mounted) {
                          setDialogState(() => isSubmitting = false);
                        }
                        if (mounted) {
                          ScaffoldMessenger.of(this.context).showSnackBar(
                            const SnackBar(
                              behavior: SnackBarBehavior.floating,
                              backgroundColor: RamadaColors.charcoalSurface,
                              elevation: 8,
                              margin: EdgeInsets.fromLTRB(20, 0, 20, 20),
                              shape: RoundedRectangleBorder(
                                borderRadius:
                                    BorderRadius.all(Radius.circular(12)),
                                side: BorderSide(
                                  color: RamadaColors.danger,
                                  width: 0.7,
                                ),
                              ),
                              content: Text(
                                'Could not submit the request. Please contact the hotel administrator.',
                                style: TextStyle(color: Colors.white),
                              ),
                            ),
                          );
                        }
                      }
                    },
              child: isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Request reset'),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: DecoratedBox(
        decoration: const BoxDecoration(
          image: DecorationImage(
            image: AssetImage('assets/images/ramada_hotel_bg.jpg'),
            fit: BoxFit.cover,
            alignment: Alignment.center,
          ),
        ),
        child: Stack(
          fit: StackFit.expand,
          children: [
            DecoratedBox(
              decoration: BoxDecoration(
                gradient: LinearGradient(
                  begin: Alignment.centerLeft,
                  end: Alignment.centerRight,
                  colors: [
                    const Color(0xFF081326).withValues(alpha: 0.79),
                    const Color(0xFF101F3D).withValues(alpha: 0.55),
                    const Color(0xFF081326).withValues(alpha: 0.48),
                  ],
                  stops: const [0, 0.52, 1],
                ),
              ),
            ),
            SafeArea(
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final isWide = constraints.maxWidth >= 900;
                  return Column(
                    children: [
                      Expanded(
                        child: isWide
                            ? Padding(
                                padding: EdgeInsets.symmetric(
                                  horizontal:
                                      constraints.maxWidth >= 1280 ? 72 : 32,
                                  vertical: 24,
                                ),
                                child: Row(
                                  children: [
                                    Expanded(
                                      flex: 11,
                                      child: Padding(
                                        padding:
                                            const EdgeInsets.only(right: 40),
                                        child: _buildBrandPanel(),
                                      ),
                                    ),
                                    Expanded(
                                      flex: 9,
                                      child: Center(
                                        child: ConstrainedBox(
                                          constraints: const BoxConstraints(
                                              maxWidth: 480),
                                          child: _buildLoginPanel(),
                                        ),
                                      ),
                                    ),
                                  ],
                                ),
                              )
                            : SingleChildScrollView(
                                padding:
                                    const EdgeInsets.fromLTRB(20, 20, 20, 24),
                                child: Center(
                                  child: ConstrainedBox(
                                    constraints:
                                        const BoxConstraints(maxWidth: 480),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        _buildBrandPanel(compact: true),
                                        const SizedBox(height: 22),
                                        _buildLoginPanel(compact: true),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                      ),
                      _buildLoginFooter(
                        isWide: isWide && constraints.maxWidth >= 1200,
                      ),
                    ],
                  );
                },
              ),
            ),
            Positioned(
              top: 8,
              right: 8,
              child: SafeArea(
                child: IconButton(
                  tooltip: widget.isDark ? 'Light theme' : 'Dark theme',
                  onPressed: () => widget.onToggleTheme(
                    Theme.of(context).brightness,
                  ),
                  icon: Icon(
                    widget.isDark ? Icons.light_mode : Icons.dark_mode,
                    color: Colors.white,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildLoginPanel({bool compact = false}) => _buildFormCard(
        compact: compact,
      );

  Widget _buildLoginFooter({required bool isWide}) {
    const brand = Text(
      '◈  Ramada by Wyndham  ·  Doha Old Town',
      key: ValueKey('login-footer-brand'),
      style: TextStyle(color: Color(0xFFD4DCE9), fontSize: 11),
    );
    final privacyButton = TextButton(
      style: TextButton.styleFrom(
        foregroundColor: const Color(0xFFD4DCE9),
        minimumSize: const Size(44, 40),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 11),
      ),
      onPressed: () => _showLegalDialog(
        title: 'Privacy Policy',
        sections: _privacySections,
      ),
      child: const Text('Privacy Policy'),
    );
    final termsButton = TextButton(
      style: TextButton.styleFrom(
        foregroundColor: const Color(0xFFD4DCE9),
        minimumSize: const Size(44, 40),
        padding: const EdgeInsets.symmetric(horizontal: 8),
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
        textStyle: const TextStyle(fontSize: 11),
      ),
      onPressed: () => _showLegalDialog(
        title: 'Terms & Conditions',
        sections: _termsSections,
      ),
      child: const Text('Terms & Conditions'),
    );
    const poweredBy = Text(
      'Powered by R & L Studio',
      style: TextStyle(color: Color(0xFF9EABC0), fontSize: 10),
    );

    return Container(
      width: double.infinity,
      decoration: BoxDecoration(
        color: const Color(0xFF071123).withValues(alpha: 0.82),
        border: Border(
          top: BorderSide(color: Colors.white.withValues(alpha: 0.12)),
        ),
      ),
      padding: EdgeInsets.symmetric(
        horizontal: isWide ? 48 : 16,
        vertical: isWide ? 6 : 8,
      ),
      child: isWide
          ? Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                brand,
                Row(
                  key: const ValueKey('login-footer-links'),
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    privacyButton,
                    const SizedBox(width: 8),
                    termsButton,
                    const SizedBox(width: 16),
                    poweredBy,
                  ],
                ),
              ],
            )
          : Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                brand,
                const SizedBox(height: 4),
                Wrap(
                  crossAxisAlignment: WrapCrossAlignment.center,
                  spacing: 4,
                  runSpacing: 0,
                  children: [
                    privacyButton,
                    termsButton,
                    poweredBy,
                  ],
                ),
              ],
            ),
    );
  }

  static const _privacySections = <(String, String)>[
    (
      'Hotel operational data',
      'This application records key-card and system-access activity for hotel operations, including room references, staff actions and handover details. Only enter information required to manage access.',
    ),
    (
      'Access and confidentiality',
      'Use your own authorized account, keep credentials private, and sign out when your shift ends or you leave a shared workstation. Do not disclose guest or operational information to people who are not authorized to receive it.',
    ),
    (
      'Data security and retention',
      'Access is limited by account permissions and activity is handled by the hotel-managed service. Hotel management is responsible for account provisioning, retention schedules and responding to data access or correction requests.',
    ),
    (
      'Security concerns',
      'Report a lost device, suspected account compromise or incorrect access record promptly to hotel management. Do not use this application as an emergency communication channel.',
    ),
  ];

  static const _termsSections = <(String, String)>[
    (
      'Permitted use',
      'The hotel grants authorized staff a limited, non-exclusive, non-transferable permission to use this key-management log for Ramada by Wyndham Doha Old Town operations, subject to their assigned account role.',
    ),
    (
      'Account responsibility',
      'You are responsible for activity performed through your account. Do not share credentials, attempt to bypass role restrictions, or enter false or unnecessary records. Admin access is provisioned by hotel management.',
    ),
    (
      'Restrictions and ownership',
      'The application and its branding remain the property of their respective owners. You may not copy, redistribute, resell, reverse engineer or modify the software except as permitted by applicable law or with written authorization.',
    ),
    (
      'Availability and changes',
      'Hotel management may update, suspend or revoke access when operationally necessary. The service is provided for internal record keeping and does not replace physical key-control procedures, hotel policies or emergency protocols.',
    ),
  ];

  Future<void> _showLegalDialog({
    required String title,
    required List<(String, String)> sections,
  }) =>
      showDialog<void>(
        context: context,
        builder: (dialogContext) => Dialog(
          child: ConstrainedBox(
            constraints: BoxConstraints(
              maxWidth: 560,
              maxHeight: MediaQuery.sizeOf(dialogContext).height * 0.82,
            ),
            child: Padding(
              padding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Text(
                    title,
                    style: Theme.of(dialogContext)
                        .textTheme
                        .headlineSmall
                        ?.copyWith(
                          color: RamadaColors.burgundyDark,
                          fontWeight: FontWeight.w800,
                        ),
                  ),
                  const SizedBox(height: 12),
                  Flexible(
                    child: SingleChildScrollView(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          for (final (heading, body) in sections) ...[
                            Text(
                              heading,
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                color: RamadaColors.burgundy,
                              ),
                            ),
                            const SizedBox(height: 4),
                            Text(body),
                            const SizedBox(height: 16),
                          ],
                        ],
                      ),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: () => Navigator.pop(dialogContext),
                      child: const Text('Close'),
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      );

  Widget _buildBrandPanel({bool compact = false}) {
    final headlineFontSize =
        MediaQuery.sizeOf(context).width < 1180 ? 34.0 : 42.0;
    return Column(
      crossAxisAlignment:
          compact ? CrossAxisAlignment.center : CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Container(
              width: compact ? 48 : 68,
              height: compact ? 48 : 68,
              decoration: BoxDecoration(
                border: Border.all(
                  color: const Color(0xFFD8A84E).withValues(alpha: 0.8),
                  width: 1.4,
                ),
                borderRadius: BorderRadius.circular(18),
                color: Colors.white.withValues(alpha: 0.045),
              ),
              child: Center(
                child: Text(
                  'R',
                  style: TextStyle(
                    color: const Color(0xFFE9B755),
                    fontSize: compact ? 34 : 48,
                    height: 1,
                    fontFamily: 'serif',
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'RAMADA',
                  style: TextStyle(
                    color: Colors.white,
                    fontSize: compact ? 22 : 32,
                    height: 1,
                    fontWeight: FontWeight.w800,
                    letterSpacing: compact ? 3 : 4.5,
                    fontFamily: 'serif',
                  ),
                ),
                const SizedBox(height: 5),
                Text(
                  'BY WYNDHAM',
                  style: TextStyle(
                    color: const Color(0xFFE1E7F0),
                    fontSize: compact ? 9 : 11,
                    letterSpacing: compact ? 3.2 : 4.4,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ],
            ),
          ],
        ),
        const SizedBox(height: 22),
        Container(
          width: compact ? 170 : 230,
          height: 1,
          color: const Color(0xFFD8A84E).withValues(alpha: 0.72),
        ),
        const SizedBox(height: 10),
        Text(
          'DOHA OLD TOWN   ·   KEY & ACCESS LOG',
          textAlign: compact ? TextAlign.center : TextAlign.start,
          style: TextStyle(
            color: const Color(0xFFE7B658),
            fontSize: compact ? 9 : 11,
            fontWeight: FontWeight.w700,
            letterSpacing: compact ? 1 : 1.8,
          ),
        ),
        if (!compact) ...[
          const SizedBox(height: 38),
          ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 570),
            child: RichText(
              text: TextSpan(
                style: TextStyle(
                  color: const Color(0xFFF7F8FA),
                  fontSize: headlineFontSize,
                  height: 1.16,
                  fontWeight: FontWeight.w700,
                  fontFamily: 'serif',
                ),
                children: const [
                  TextSpan(text: 'A secure handover starts\n'),
                  TextSpan(
                    text: 'with a clear record.',
                    style: TextStyle(color: Color(0xFFEAB653)),
                  ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 18),
          const SizedBox(
            width: 430,
            child: Text(
              'Sign in to manage key cards, guest access and shift handovers.',
              style: TextStyle(
                color: Color(0xFFD8E0ED),
                height: 1.5,
                fontSize: 16,
              ),
            ),
          ),
          const SizedBox(height: 30),
          Wrap(
            spacing: 14,
            runSpacing: 12,
            children: [
              _roleBadge(
                Icons.room_service_outlined,
                'Key operations',
                'Issue, return and hand over\nhotel keys',
              ),
              _roleBadge(
                Icons.verified_user_outlined,
                'Administration',
                'Manage access, settings\nand audit activity',
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _roleBadge(IconData icon, String label, String detail) => Container(
        width: 224,
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: Colors.white.withValues(alpha: 0.055),
          borderRadius: BorderRadius.circular(15),
          border: Border.all(color: Colors.white.withValues(alpha: 0.12)),
        ),
        child: Row(
          children: [
            Container(
              width: 44,
              height: 44,
              decoration: BoxDecoration(
                border: Border.all(
                  color: const Color(0xFFD8A84E).withValues(alpha: 0.65),
                ),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Icon(icon, size: 22, color: const Color(0xFFE5B351)),
            ),
            const SizedBox(width: 11),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    label,
                    style: const TextStyle(
                      color: Colors.white,
                      fontSize: 12,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 4),
                  Text(
                    detail,
                    style: const TextStyle(
                      color: Color(0xFFBAC6D8),
                      height: 1.3,
                      fontSize: 10,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
      );

  Widget _buildFormCard({bool compact = false}) {
    return Card(
      elevation: 28,
      shadowColor: Colors.black.withValues(alpha: 0.38),
      color: const Color(0xFFFCFCFD),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(compact ? 22 : 26),
        side: BorderSide(color: Colors.white.withValues(alpha: 0.85)),
      ),
      child: Padding(
        padding: EdgeInsets.all(compact ? 23 : 34),
        child: Form(
          key: _formKey,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Container(
                    width: 40,
                    height: 40,
                    decoration: BoxDecoration(
                      color: const Color(0xFFF7F0E3),
                      borderRadius: BorderRadius.circular(12),
                    ),
                    child: const Icon(
                      Icons.lock_person_outlined,
                      color: Color(0xFFC7963D),
                      size: 22,
                    ),
                  ),
                  const SizedBox(width: 13),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          _isSignUp ? 'Create your account' : 'Welcome Back',
                          style: TextStyle(
                            color: const Color(0xFF0D1D3A),
                            fontSize: compact ? 23 : 27,
                            height: 1.1,
                            fontWeight: FontWeight.w800,
                            fontFamily: 'serif',
                          ),
                        ),
                        const SizedBox(height: 7),
                        Text(
                          _isSignUp
                              ? 'New accounts are created with Reception access.'
                              : 'Sign in to continue to the hotel key log.',
                          style: const TextStyle(
                            color: Color(0xFF475569),
                            fontSize: 13,
                            height: 1.4,
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              SizedBox(height: compact ? 21 : 26),
              if (_isSignUp) ...[
                TextFormField(
                  key: const ValueKey('auth:Full name'),
                  controller: _displayNameController,
                  style: const TextStyle(color: Color(0xFF0D1D3A)),
                  textCapitalization: TextCapitalization.words,
                  decoration: _authDecoration(
                    'Full name',
                    Icons.badge_outlined,
                  ),
                  validator: (value) => (value?.trim().length ?? 0) < 2
                      ? 'Enter your name.'
                      : null,
                ),
                const SizedBox(height: 15),
              ],
              TextFormField(
                key: const ValueKey('auth:Username'),
                controller: _usernameController,
                style: const TextStyle(color: Color(0xFF0D1D3A)),
                textInputAction: TextInputAction.next,
                autocorrect: false,
                decoration: _authDecoration('Username', Icons.person_outline),
                validator: _validateUsername,
              ),
              const SizedBox(height: 15),
              TextFormField(
                key: const ValueKey('auth:Password'),
                controller: _passwordController,
                style: const TextStyle(color: Color(0xFF0D1D3A)),
                obscureText: _obscurePassword,
                textInputAction:
                    _isSignUp ? TextInputAction.next : TextInputAction.done,
                onFieldSubmitted: (_) => _isSignUp ? null : _submit(),
                decoration: _authDecoration(
                  'Password',
                  Icons.lock_outline,
                  suffix: IconButton(
                    tooltip:
                        _obscurePassword ? 'Show password' : 'Hide password',
                    onPressed: () => setState(
                      () => _obscurePassword = !_obscurePassword,
                    ),
                    icon: Icon(
                      _obscurePassword
                          ? Icons.visibility_outlined
                          : Icons.visibility_off_outlined,
                    ),
                  ),
                ),
                validator: _isSignUp ? _validatePassword : null,
              ),
              if (!_isSignUp)
                CheckboxListTile(
                  key: const ValueKey('auth:remember-username'),
                  value: _rememberUsername,
                  onChanged: _isSubmitting
                      ? null
                      : (value) {
                          if (value != null) {
                            unawaited(_setRememberUsername(value));
                          }
                        },
                  title: const Text(
                    'Remember username on this device',
                    style: TextStyle(
                      color: RamadaColors.charcoalDark,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                  activeColor: RamadaColors.burgundy,
                  checkColor: Colors.white,
                  controlAffinity: ListTileControlAffinity.leading,
                  contentPadding: EdgeInsets.zero,
                  dense: true,
                  visualDensity: VisualDensity.compact,
                ),
              if (_isSignUp) ...[
                const SizedBox(height: 14),
                TextFormField(
                  key: const ValueKey('auth:Re-type password'),
                  controller: _confirmPasswordController,
                  style: const TextStyle(color: Color(0xFF0D1D3A)),
                  obscureText: _obscureConfirmPassword,
                  textInputAction: TextInputAction.done,
                  onFieldSubmitted: (_) => _submit(),
                  decoration: _authDecoration(
                    'Re-type password',
                    Icons.lock_reset_outlined,
                    suffix: IconButton(
                      tooltip: _obscureConfirmPassword
                          ? 'Show password'
                          : 'Hide password',
                      onPressed: () => setState(
                        () =>
                            _obscureConfirmPassword = !_obscureConfirmPassword,
                      ),
                      icon: Icon(
                        _obscureConfirmPassword
                            ? Icons.visibility_outlined
                            : Icons.visibility_off_outlined,
                      ),
                    ),
                  ),
                  validator: (value) => value != _passwordController.text
                      ? 'Passwords do not match.'
                      : null,
                ),
              ],
              if (!_isSignUp)
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    style: TextButton.styleFrom(
                      foregroundColor: const Color(0xFF7A1426),
                      textStyle: const TextStyle(
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                    onPressed: _isSubmitting ? null : _showForgotPassword,
                    child: const Text('Forgot password?'),
                  ),
                ),
              if (_errorMessage != null) ...[
                Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 13,
                    vertical: 12,
                  ),
                  decoration: BoxDecoration(
                    color: const Color(0xFFFCECEF),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: const Color(0xFFF3CDD4)),
                  ),
                  child: Semantics(
                    liveRegion: true,
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        const Padding(
                          padding: EdgeInsets.only(top: 1),
                          child: Icon(
                            Icons.warning_amber_rounded,
                            color: Color(0xFFB4233C),
                            size: 19,
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: Text(
                            _errorMessage!,
                            style: const TextStyle(
                              color: Color(0xFF9D1C33),
                              height: 1.45,
                              fontSize: 12,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
                const SizedBox(height: 12),
              ],
              const SizedBox(height: 8),
              SizedBox(
                height: 52,
                child: FilledButton(
                  style: ButtonStyle(
                    backgroundColor: WidgetStateProperty.resolveWith((states) {
                      if (states.contains(WidgetState.disabled)) {
                        return const Color(0xFF9B6670);
                      }
                      if (states.contains(WidgetState.pressed)) {
                        return const Color(0xFF780E22);
                      }
                      if (states.contains(WidgetState.hovered)) {
                        return const Color(0xFFBE1D3D);
                      }
                      return const Color(0xFFA9142F);
                    }),
                    foregroundColor: const WidgetStatePropertyAll(Colors.white),
                    shape: WidgetStatePropertyAll(
                      RoundedRectangleBorder(
                        borderRadius: BorderRadius.circular(11),
                      ),
                    ),
                    elevation: WidgetStateProperty.resolveWith((states) =>
                        states.contains(WidgetState.hovered) ? 7 : 3),
                    shadowColor: const WidgetStatePropertyAll(
                      Color(0x55A9142F),
                    ),
                    minimumSize: const WidgetStatePropertyAll(
                      Size(double.infinity, 52),
                    ),
                    overlayColor: const WidgetStatePropertyAll(
                      Color(0x22FFFFFF),
                    ),
                  ),
                  onPressed: _isSubmitting ? null : _submit,
                  child: _isSubmitting
                      ? const SizedBox(
                          width: 22,
                          height: 22,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Text(
                              _isSignUp ? 'Sign Up' : 'Login',
                              style: const TextStyle(
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.3,
                              ),
                            ),
                            const SizedBox(width: 10),
                            const Icon(Icons.arrow_forward_rounded, size: 19),
                          ],
                        ),
                ),
              ),
              if (_isWarmingBackend || _isSubmitting) ...[
                const SizedBox(height: 8),
                Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    const SizedBox(
                      width: 13,
                      height: 13,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    ),
                    const SizedBox(width: 8),
                    Flexible(
                      child: Text(
                        _isSubmitting
                            ? 'Connecting securely…'
                            : 'Connecting to sign-in service…',
                        textAlign: TextAlign.center,
                        style: const TextStyle(
                          color: Color(0xFF475569),
                          fontSize: 12,
                        ),
                      ),
                    ),
                  ],
                ),
              ] else if (_backendWarmupFailed) ...[
                const SizedBox(height: 8),
                const Text(
                  'Service may be starting. Sign-in retries automatically.',
                  textAlign: TextAlign.center,
                  style: TextStyle(
                    color: Color(0xFF475569),
                    fontSize: 11,
                  ),
                ),
              ],
              const SizedBox(height: 12),
              TextButton(
                style: TextButton.styleFrom(
                  foregroundColor: const Color(0xFF7A1426),
                  textStyle: const TextStyle(fontWeight: FontWeight.w600),
                ),
                onPressed: _isSubmitting
                    ? null
                    : () => setState(() {
                          _isSignUp = !_isSignUp;
                          _errorMessage = null;
                          _formKey.currentState?.reset();
                          _passwordController.clear();
                          _confirmPasswordController.clear();
                        }),
                child: Text(
                  _isSignUp
                      ? 'Already registered? Sign in'
                      : 'New staff member? Create account',
                ),
              ),
              const SizedBox(height: 4),
              const Text(
                'Admin access is provisioned by hotel management.',
                textAlign: TextAlign.center,
                style: TextStyle(fontSize: 11, color: Colors.black54),
              ),
            ],
          ),
        ),
      ),
    );
  }

  InputDecoration _authDecoration(
    String label,
    IconData icon, {
    Widget? suffix,
  }) =>
      InputDecoration(
        labelText: label,
        labelStyle: const TextStyle(
          color: Color(0xFF475569),
          fontWeight: FontWeight.w500,
        ),
        floatingLabelStyle: const TextStyle(
          color: Color(0xFF274A78),
          fontWeight: FontWeight.w600,
        ),
        hintText: 'Enter your ${label.toLowerCase()}',
        hintStyle: const TextStyle(
          color: Color(0xFF526174),
          fontSize: 13,
        ),
        prefixIcon: Icon(icon, color: const Color(0xFF526174)),
        suffixIcon: suffix,
        errorStyle: const TextStyle(
          color: Color(0xFF9D1C33),
          fontSize: 12,
          fontWeight: FontWeight.w500,
        ),
        filled: true,
        fillColor: Colors.white,
        errorMaxLines: 2,
        contentPadding:
            const EdgeInsets.symmetric(horizontal: 14, vertical: 16),
        border: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFD8E0EB)),
        ),
        enabledBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFD8E0EB)),
        ),
        focusedBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFF274A78), width: 1.6),
        ),
        errorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFB4233C)),
        ),
        focusedErrorBorder: OutlineInputBorder(
          borderRadius: BorderRadius.circular(10),
          borderSide: const BorderSide(color: Color(0xFFB4233C), width: 1.6),
        ),
      );
}

class HotelDashboardScreen extends StatefulWidget {
  final ValueChanged<Brightness> onToggleTheme;
  final bool isDark;
  final ApiService apiService;
  final AuthSession session;
  final Future<void> Function() onLogout;
  final Future<void> Function() onSessionExpired;

  const HotelDashboardScreen(
      {super.key,
      required this.onToggleTheme,
      required this.isDark,
      required this.apiService,
      required this.session,
      required this.onLogout,
      required this.onSessionExpired});

  @override
  State<HotelDashboardScreen> createState() => _HotelDashboardScreenState();
}

class _HotelDashboardScreenState extends State<HotelDashboardScreen> {
  static const Duration _inventoryRefreshInterval = Duration(seconds: 5);

  int totalInventory = 70;
  final ScrollController _dashboardScrollController =
      ScrollController(keepScrollOffset: false);
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();
  String dutyStaffName = "";
  String selectedDate = DateFormat('yyyy-MM-dd').format(DateTime.now());
  String selectedShift = "Morning (08:00 - 17:00)";
  String searchQuery = "";
  String activeFilter = "ALL"; // ALL, PENDING, RETURNED, MISSING, CARRIED
  bool _showTimeline = false;
  int _selectedDashboardSection = 0;
  bool _isLoading = true;
  String? _storageError;
  String? _staffRosterSyncError;
  String? _inventorySyncError;
  bool _isRefreshingInventory = false;
  bool _isDownloadingDailyReport = false;
  String? _dailyReportError;
  String? _lastActiveDate;
  String? _lastActiveShift;
  Timer? _inventoryRefreshTimer;
  Timer? _activeShiftTimer;

  final List<String> shifts = [
    "Morning (08:00 - 17:00)",
    "Afternoon (15:00 - 00:00)",
    "Swing/Evening (18:00 - 03:00)",
    "Night (00:00 - 09:00)",
    "All Shifts"
  ];

  List<KeyIssuanceItem> issuances = [];
  List<StaffRosterMember> staffRoster = [];
  List<AdminUserAccount> _adminUsers = [];
  List<AdminShiftAssignment> _adminShiftAssignments = [];
  List<LogAuditEntry> _adminAuditEntries = [];
  bool _isLoadingAdminConsole = false;
  String? _adminConsoleError;
  String _adminShiftDate = DateFormat('yyyy-MM-dd').format(DateTime.now());

  @override
  void initState() {
    super.initState();
    _loadSavedData();
    _inventoryRefreshTimer = Timer.periodic(
      _inventoryRefreshInterval,
      (_) => _refreshSharedInventory(),
    );
    _activeShiftTimer = Timer.periodic(
      const Duration(minutes: 1),
      (_) => _refreshActiveShift(),
    );
  }

  Future<void> refreshAfterReconnect() async {
    await _loadSavedData();
    if (!mounted) return;
    await _loadAdminConsole();
  }

  @override
  void dispose() {
    _inventoryRefreshTimer?.cancel();
    _activeShiftTimer?.cancel();
    _dashboardScrollController.dispose();
    _searchController.dispose();
    _searchFocusNode.dispose();
    super.dispose();
  }

  String _shiftFor(DateTime dateTime) {
    final hour = dateTime.hour;
    if (hour < 9) return shifts[3];
    if (hour < 15) return shifts[0];
    if (hour < 18) return shifts[1];
    return shifts[2];
  }

  String _localDutyShiftKey(String shiftDate) =>
      'duty_shift_${widget.session.user.id}_$shiftDate';

  Future<String?> _loadLocalDutyShift(String shiftDate) async {
    final preferences = await SharedPreferences.getInstance();
    final shift = preferences.getString(_localDutyShiftKey(shiftDate));
    return shifts.take(4).contains(shift) ? shift : null;
  }

  Future<bool> _saveLocalDutyShift(String shiftDate, String shift) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      return await preferences.setString(_localDutyShiftKey(shiftDate), shift);
    } catch (error, stackTrace) {
      debugPrint('Could not save local duty shift: $error\n$stackTrace');
      return false;
    }
  }

  Future<void> _refreshActiveShift() async {
    if (_isLoading) return;
    final now = DateTime.now();
    final today = DateFormat('yyyy-MM-dd').format(now);
    final currentShift = _shiftFor(now);
    if (_lastActiveDate == today && _lastActiveShift == currentShift) return;
    _lastActiveDate = today;
    _lastActiveShift = currentShift;

    try {
      var shiftForToday = currentShift;
      if (!widget.session.user.isAdmin) {
        String? assignedShift;
        try {
          assignedShift = await widget.apiService.getStaffShiftAssignment(
            shiftDate: today,
            token: widget.session.accessToken,
          );
        } catch (error, stackTrace) {
          debugPrint('Could not refresh assigned shift: $error\n$stackTrace');
        }
        assignedShift ??= await _loadLocalDutyShift(today);
        if (assignedShift != null && shifts.take(4).contains(assignedShift)) {
          shiftForToday = assignedShift;
        }
      }
      if (!mounted) return;
      setState(() {
        selectedDate = today;
        selectedShift = shiftForToday;
      });
      issuances = await widget.apiService.getLogs();
      await _syncCarryForward();
      if (mounted) setState(() => _storageError = null);
    } catch (error, stackTrace) {
      _reportApiError(error, stackTrace);
    }
  }

  Future<void> _loadSavedData() async {
    final now = DateTime.now();
    selectedDate = DateFormat('yyyy-MM-dd').format(now);
    selectedShift = _shiftFor(now);
    _lastActiveDate = selectedDate;
    _lastActiveShift = _shiftFor(now);
    try {
      final preferences = await SharedPreferences.getInstance();
      dutyStaffName = preferences.getString('duty_staff_name') ?? dutyStaffName;
    } catch (error, stackTrace) {
      debugPrint(
          'Failed to load local dashboard preferences: $error\n$stackTrace');
    }

    var logsLoaded = false;
    try {
      issuances = await widget.apiService.getLogs();
      logsLoaded = true;
      _storageError = null;
    } catch (error, stackTrace) {
      debugPrint('Failed to load key logs from API: $error\n$stackTrace');
      _storageError = 'Key logs could not be loaded from the API: $error';
    }
    if (mounted) setState(() => _isLoading = false);

    try {
      staffRoster = await widget.apiService.getStaffRoster(
        token: widget.session.accessToken,
      );
      _staffRosterSyncError = null;
    } catch (error, stackTrace) {
      debugPrint('Failed to load staff roster from API: $error\n$stackTrace');
      _staffRosterSyncError = 'Staff roster could not be loaded: $error';
      if (error is ApiException && error.statusCode == 401) {
        unawaited(widget.onSessionExpired());
      }
    }

    try {
      totalInventory = await widget.apiService.getInventoryLimit(
        token: widget.session.accessToken,
      );
      _inventorySyncError = null;
    } catch (error, stackTrace) {
      debugPrint('Failed to load shared inventory: $error\n$stackTrace');
      _inventorySyncError = 'Shared inventory could not be loaded: $error';
      if (error is ApiException && error.statusCode == 401) {
        unawaited(widget.onSessionExpired());
      }
    }

    if (!widget.session.user.isAdmin) {
      String? assignedShift;
      try {
        assignedShift = await widget.apiService.getStaffShiftAssignment(
          shiftDate: selectedDate,
          token: widget.session.accessToken,
        );
      } catch (error, stackTrace) {
        debugPrint('Could not restore assigned shift: $error\n$stackTrace');
      }
      assignedShift ??= await _loadLocalDutyShift(selectedDate);
      if (assignedShift != null && shifts.take(4).contains(assignedShift)) {
        selectedShift = assignedShift;
      }
    }
    if (logsLoaded) {
      try {
        await _syncCarryForward();
      } catch (error, stackTrace) {
        _reportApiError(error, stackTrace);
      }
    }
    if (mounted) setState(() => _isLoading = false);
  }

  Future<void> _downloadLatestDailyReport() async {
    if (!widget.session.user.isAdmin ||
        _isLoading ||
        _isDownloadingDailyReport) {
      return;
    }
    setState(() {
      _isDownloadingDailyReport = true;
      _dailyReportError = null;
    });
    try {
      final report = await widget.apiService.getLatestDailyReport();
      if (!mounted) return;
      if (report == null) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('No daily report is available yet.')),
        );
        return;
      }

      downloadTextFile(
        report.csvContent,
        'ramada-key-log-daily-${report.reportDate}.csv',
        'text/csv;charset=utf-8',
      );
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content:
              Text('Daily key log report downloaded (${report.reportDate}).'),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint(
          'Failed to retrieve daily key log report: $error\n$stackTrace');
      if (!mounted) return;
      final message = 'Daily report unavailable: $error';
      if (_dailyReportError != message) {
        setState(() => _dailyReportError = message);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(message)),
        );
      }
      if (error is ApiException && error.statusCode == 401) {
        unawaited(widget.onSessionExpired());
      }
    } finally {
      if (mounted) {
        setState(() => _isDownloadingDailyReport = false);
      }
    }
  }

  Future<void> _refreshLogs() async {
    final loadedLogs = await widget.apiService.getLogs();
    if (!mounted) return;
    setState(() {
      issuances = loadedLogs;
      _storageError = null;
    });
  }

  Future<void> _refreshSharedInventory() async {
    if (_isLoading || _isRefreshingInventory) return;
    _isRefreshingInventory = true;
    try {
      final refreshedInventory = await widget.apiService.getInventoryLimit(
        token: widget.session.accessToken,
      );
      if (!mounted) return;
      if (refreshedInventory != totalInventory || _inventorySyncError != null) {
        setState(() {
          totalInventory = refreshedInventory;
          _inventorySyncError = null;
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to sync shared key inventory: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _inventorySyncError = 'Shared inventory could not be refreshed: $error';
      });
      if (error is ApiException && error.statusCode == 401) {
        unawaited(widget.onSessionExpired());
      }
    } finally {
      _isRefreshingInventory = false;
    }
  }

  int get _minimumInventoryLimit {
    final carriedEntryIds =
        issuances.map((item) => item.carriedFromId).whereType<String>().toSet();
    return issuances
        .where((item) => !carriedEntryIds.contains(item.id))
        .fold(0, (total, item) => total + item.remainingUnreturnedQty);
  }

  Future<void> _openInventoryLimitDialog() async {
    if (!widget.session.user.isAdmin) return;
    final updatedInventory = await showDialog<int>(
      context: context,
      builder: (context) => AdminInventoryLimitDialog(
        currentInventory: totalInventory,
        minimumInventory: _minimumInventoryLimit,
      ),
    );
    if (updatedInventory == null || !mounted) return;

    try {
      await widget.apiService.updateInventoryLimit(
        totalInventory: updatedInventory,
        token: widget.session.accessToken,
      );
      if (!mounted) return;
      setState(() => totalInventory = updatedInventory);
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Key stock limit updated.')),
      );
    } catch (error, stackTrace) {
      debugPrint('Failed to update key stock limit: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              error is ApiException
                  ? error.message
                  : 'Key stock limit could not be saved. Try again.',
            ),
          ),
        );
      }
    }
  }

  Future<int> _syncCarryForward() async {
    if (selectedShift == 'All Shifts' || selectedDate == 'ALL') return 0;
    final carriedCount = await widget.apiService.carryForwardLogs(
      shiftDate: selectedDate,
      shiftPeriod: selectedShift,
      issuedDateTime: DateFormat('dd-MMM-yyyy hh:mm a').format(DateTime.now()),
      staffName: dutyStaffName.isEmpty
          ? widget.session.user.displayName
          : dutyStaffName,
      token: widget.session.accessToken,
    );
    await _refreshLogs();
    return carriedCount;
  }

  Future<void> _selectShift(String shift) async {
    setState(() => selectedShift = shift);
    if (widget.session.user.isAdmin) return;
    if (shift == 'All Shifts' || selectedDate == 'ALL') return;
    await _saveLocalDutyShift(selectedDate, shift);
    try {
      final savedRemotely = await widget.apiService.setStaffShiftAssignment(
        shiftDate: selectedDate,
        shiftPeriod: shift,
        token: widget.session.accessToken,
      );
      if (!savedRemotely) {
        debugPrint(
          'Duty shift endpoint is unavailable; using the device-local selection.',
        );
      } else {
        await _refreshLogs();
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to save selected duty shift: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
              'Shift selected on this device; remote sync is unavailable.',
            ),
          ),
        );
      }
    }
  }

  Future<void> _openManageStaffRoster() async {
    await showDialog<void>(
      context: context,
      builder: (context) => AdminStaffRosterDialog(
        apiService: widget.apiService,
        accessToken: widget.session.accessToken,
        readOnly: !widget.session.user.isAdmin,
      ),
    );
    if (!mounted) return;
    try {
      final refreshedRoster = await widget.apiService.getStaffRoster(
        token: widget.session.accessToken,
      );
      setState(() => staffRoster = refreshedRoster);
    } catch (error, stackTrace) {
      _reportApiError(error, stackTrace);
    }
  }

  Future<void> _loadAdminConsole() async {
    if (!widget.session.user.isAdmin || _isLoadingAdminConsole) return;
    setState(() {
      _isLoadingAdminConsole = true;
      _adminConsoleError = null;
    });
    try {
      final users = await widget.apiService.getAdminUsers(
        token: widget.session.accessToken,
      );
      final assignments = await widget.apiService.getAdminShiftAssignments(
        shiftDate: _adminShiftDate,
        token: widget.session.accessToken,
      );
      final auditEntries = await widget.apiService.getAdminLogAudit(
        token: widget.session.accessToken,
      );
      if (!mounted) return;
      setState(() {
        _adminUsers = users;
        _adminShiftAssignments = assignments;
        _adminAuditEntries = auditEntries;
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to load Admin console: $error\n$stackTrace');
      if (mounted) {
        setState(
            () => _adminConsoleError = 'Admin tools could not load: $error');
      }
    } finally {
      if (mounted) setState(() => _isLoadingAdminConsole = false);
    }
  }

  Future<void> _reloadAdminShiftAssignments() async {
    try {
      final assignments = await widget.apiService.getAdminShiftAssignments(
        shiftDate: _adminShiftDate,
        token: widget.session.accessToken,
      );
      if (mounted) setState(() => _adminShiftAssignments = assignments);
    } catch (error, stackTrace) {
      debugPrint('Failed to load Admin shift assignments: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Shift assignments could not load: $error')),
        );
      }
    }
  }

  Future<void> _updateAdminUser(
    AdminUserAccount user, {
    String? role,
    bool? isActive,
  }) async {
    try {
      final updated = await widget.apiService.updateAdminUser(
        userId: user.id,
        role: role ?? user.role,
        isActive: isActive ?? user.isActive,
        token: widget.session.accessToken,
      );
      if (!mounted) return;
      setState(() {
        _adminUsers = [
          for (final account in _adminUsers)
            if (account.id == updated.id) updated else account,
        ];
      });
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('${updated.displayName} access updated.')),
      );
    } catch (error, stackTrace) {
      debugPrint('Failed to update user access: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('User access could not be updated: $error')),
        );
      }
    }
  }

  Future<void> _assignStaffShift(
    AdminShiftAssignment assignment,
    String shiftPeriod,
  ) async {
    try {
      await widget.apiService.setAdminStaffShiftAssignment(
        userId: assignment.userId,
        shiftDate: _adminShiftDate,
        shiftPeriod: shiftPeriod,
        token: widget.session.accessToken,
      );
      await _reloadAdminShiftAssignments();
    } catch (error, stackTrace) {
      debugPrint('Failed to set staff shift assignment: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
              content: Text('Shift assignment could not be saved: $error')),
        );
      }
    }
  }

  Future<void> _selectAdminShiftDate() async {
    final initialDate = DateTime.tryParse(_adminShiftDate) ?? DateTime.now();
    final selected = await showDatePicker(
      context: context,
      initialDate: initialDate,
      firstDate: DateTime(2020),
      lastDate: DateTime(2100),
    );
    if (selected == null || !mounted) return;
    setState(() => _adminShiftDate = DateFormat('yyyy-MM-dd').format(selected));
    await _reloadAdminShiftAssignments();
  }

  void _reportApiError(Object error, StackTrace stackTrace) {
    debugPrint('Key log API request failed: $error\n$stackTrace');
    if (!mounted) return;
    setState(() {
      _storageError = 'API request failed: $error';
      if (error is ApiException && error.statusCode == 401) {
        unawaited(widget.onSessionExpired());
      }
    });
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(_storageError!)),
    );
  }

  // Real-time calculation metrics
  KeyLogMetrics get _metrics => KeyLogMetrics.calculate(
        issuances,
        totalInventory: totalInventory,
        shiftDate: selectedDate == 'ALL' ? null : selectedDate,
        shiftPeriod: selectedShift,
      );

  int get handoverToGuest => _metrics.handoverToGuest;
  int get returnFromGuest => _metrics.returnFromGuest;
  int get missingKeys => _metrics.missingKeys;
  int get currentlyWithGuest => _metrics.currentlyWithGuest;
  int get remainingInFd => _metrics.remainingInFd;
  List<StaffIssueMetric> get _staffPerformanceMetrics =>
      StaffPerformanceChart.calculateMetrics(
        entries: issuances,
        staffRoster: staffRoster,
      );

  List<KeyIssuanceItem> get filteredList {
    return issuances.where((item) {
      final matchesDate =
          selectedDate == "ALL" || item.shiftDate == selectedDate;
      final matchesShift =
          selectedShift == "All Shifts" || item.shiftPeriod == selectedShift;
      final matchesQuery = searchQuery.isEmpty ||
          item.roomOrAccess.toLowerCase().contains(searchQuery.toLowerCase()) ||
          item.guestOrHolderName
              .toLowerCase()
              .contains(searchQuery.toLowerCase()) ||
          item.issuingStaff.toLowerCase().contains(searchQuery.toLowerCase());
      final matchesFilter = switch (activeFilter) {
        "PENDING" => item.isPending,
        "RETURNED" => item.isFullyReturned,
        "MISSING" => item.isMissing,
        "CARRIED" => item.isCarriedForward,
        _ => true,
      };
      return matchesDate && matchesShift && matchesQuery && matchesFilter;
    }).toList();
  }

  List<KeyIssuanceItem> get _quickFilterEntries => issuances.where((item) {
        final matchesDate =
            selectedDate == 'ALL' || item.shiftDate == selectedDate;
        final matchesShift =
            selectedShift == 'All Shifts' || item.shiftPeriod == selectedShift;
        final matchesQuery = searchQuery.isEmpty ||
            item.roomOrAccess
                .toLowerCase()
                .contains(searchQuery.toLowerCase()) ||
            item.guestOrHolderName
                .toLowerCase()
                .contains(searchQuery.toLowerCase()) ||
            item.issuingStaff.toLowerCase().contains(searchQuery.toLowerCase());
        return matchesDate && matchesShift && matchesQuery;
      }).toList();

  int _quickFilterCount(String filter) => switch (filter) {
        'PENDING' => _quickFilterEntries.where((item) => item.isPending).length,
        'RETURNED' =>
          _quickFilterEntries.where((item) => item.isFullyReturned).length,
        'MISSING' => _quickFilterEntries.where((item) => item.isMissing).length,
        'CARRIED' =>
          _quickFilterEntries.where((item) => item.isCarriedForward).length,
        _ => _quickFilterEntries.length,
      };

  Future<void> _triggerAutoCarryForward() async {
    if (selectedShift == 'All Shifts' || selectedDate == 'ALL') {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Select a specific date and shift before syncing.'),
        ),
      );
      return;
    }
    try {
      final carriedCount = await _syncCarryForward();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
              'Auto Carry-Forward Engine: $carriedCount unreturned keys synchronized into active shift.'),
          backgroundColor: RamadaColors.carried,
        ),
      );
    } catch (error, stackTrace) {
      _reportApiError(error, stackTrace);
    }
  }

  void _openAddDialog() {
    if (remainingInFd <= 0) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('No keys are currently available at FD.')),
      );
      return;
    }
    showDialog(
      context: context,
      builder: (ctx) => AddIssuanceDialog(
        initialStaffName: dutyStaffName,
        staffRoster: staffRoster.where((staff) => staff.isActive).toList(),
        availableQuantity: remainingInFd,
        onAdd: (room, guest, qty, cat, remarks, staff, checkOutDate) async {
          final nowFmt =
              DateFormat('dd-MMM-yyyy hh:mm a').format(DateTime.now());
          final item = KeyIssuanceItem(
            id: '',
            sNo: issuances.length + 1,
            shiftDate: selectedDate,
            shiftPeriod: selectedShift,
            issuedDateTime: nowFmt,
            checkOutDate: checkOutDate,
            issuingStaff: staff,
            roomOrAccess: room,
            guestOrHolderName: guest,
            qtyIssued: qty,
            category: cat,
            remarks: remarks,
          );
          try {
            await widget.apiService.createLog(item);
            dutyStaffName = staff;
            final preferences = await SharedPreferences.getInstance();
            await preferences.setString('duty_staff_name', staff);
            await _refreshLogs();
          } catch (error, stackTrace) {
            _reportApiError(error, stackTrace);
            rethrow;
          }
        },
      ),
    );
  }

  void _openReturnDialog(KeyIssuanceItem item) {
    int pending = item.qtyIssued - item.qtyReturned;
    int returnQty = pending;
    final activeRoster = staffRoster.where((staff) => staff.isActive).toList();
    String? receiver = activeRoster.any((staff) => staff.name == dutyStaffName)
        ? dutyStaffName
        : null;
    String notes = "";
    var isSubmitting = false;
    final receiverFormKey = GlobalKey<FormState>();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Mark Key as Returned',
              style: TextStyle(
                  color: RamadaColors.success, fontWeight: FontWeight.bold)),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Room / Access: ${item.roomOrAccess}',
                    style: const TextStyle(fontWeight: FontWeight.bold)),
                Text('Pending Return: $pending pcs',
                    style: const TextStyle(color: Colors.grey)),
                const SizedBox(height: 12),
                Row(
                  mainAxisAlignment: MainAxisAlignment.spaceBetween,
                  children: [
                    const Text('Qty Returning:'),
                    Row(
                      children: [
                        IconButton(
                          onPressed: returnQty > 1
                              ? () => setDialogState(() => returnQty--)
                              : null,
                          icon: const Icon(Icons.remove),
                        ),
                        Text('$returnQty',
                            style: const TextStyle(
                                fontWeight: FontWeight.bold, fontSize: 16)),
                        IconButton(
                          onPressed: returnQty < pending
                              ? () => setDialogState(() => returnQty++)
                              : null,
                          icon: const Icon(Icons.add),
                        ),
                      ],
                    ),
                  ],
                ),
                Form(
                  key: receiverFormKey,
                  child: DropdownButtonFormField<String>(
                    key: const ValueKey('return:staff-name'),
                    initialValue: receiver,
                    decoration: const InputDecoration(
                      labelText: 'Key Received By *',
                    ),
                    items: activeRoster
                        .map(
                          (staff) => DropdownMenuItem(
                            value: staff.name,
                            child: Text('${staff.name} (${staff.hours})'),
                          ),
                        )
                        .toList(),
                    onChanged: (value) =>
                        setDialogState(() => receiver = value),
                    validator: (value) =>
                        value == null ? 'Select a staff member.' : null,
                  ),
                ),
                TextField(
                  decoration: const InputDecoration(labelText: 'Return Notes'),
                  onChanged: (v) => notes = v,
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('Cancel')),
            ElevatedButton(
              style: ElevatedButton.styleFrom(
                  backgroundColor: RamadaColors.success),
              onPressed: isSubmitting
                  ? null
                  : () async {
                      if (!receiverFormKey.currentState!.validate()) return;
                      final selectedReceiver = receiver;
                      if (selectedReceiver == null) return;
                      final updatedItem = KeyIssuanceItem.fromMap(item.toMap())
                        ..qtyReturned = item.qtyReturned + returnQty
                        ..returnedDateTime = DateFormat('dd-MMM-yyyy hh:mm a')
                            .format(DateTime.now())
                        ..keyReceivedBy = selectedReceiver
                        ..remarks = notes.isEmpty
                            ? item.remarks
                            : "${item.remarks} | $notes";
                      setDialogState(() => isSubmitting = true);
                      try {
                        await widget.apiService.updateLog(updatedItem);
                        dutyStaffName = selectedReceiver;
                        final preferences =
                            await SharedPreferences.getInstance();
                        await preferences.setString(
                            'duty_staff_name', dutyStaffName);
                        await _refreshLogs();
                        if (ctx.mounted) Navigator.pop(ctx);
                      } catch (error, stackTrace) {
                        _reportApiError(error, stackTrace);
                      } finally {
                        if (ctx.mounted) {
                          setDialogState(() => isSubmitting = false);
                        }
                      }
                    },
              child: isSubmitting
                  ? const SizedBox(
                      width: 18,
                      height: 18,
                      child: CircularProgressIndicator(strokeWidth: 2),
                    )
                  : const Text('Confirm Return',
                      style: TextStyle(color: Colors.white)),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _confirmDeleteLog(KeyIssuanceItem item) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(
          widget.session.user.isAdmin
              ? 'Delete key log?'
              : 'Delete key log with audit record?',
        ),
        content: Text(
          widget.session.user.isAdmin
              ? 'Delete the entry for ${item.roomOrAccess}? This cannot be undone.'
              : 'Delete the entry for ${item.roomOrAccess}? The before-image and your account will be recorded in the audit log.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            style: FilledButton.styleFrom(
              backgroundColor: RamadaColors.danger,
              foregroundColor: Colors.white,
            ),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;

    try {
      if (widget.session.user.isAdmin) {
        await widget.apiService.adminDeleteLog(
          item.id,
          accessToken: widget.session.accessToken,
        );
      } else {
        await widget.apiService.deleteLog(
          item.id,
          accessToken: widget.session.accessToken,
        );
      }
      await _refreshLogs();
    } catch (error, stackTrace) {
      _reportApiError(error, stackTrace);
    }
  }

  Future<void> _openEditDialog(KeyIssuanceItem item) async {
    final isAdmin = widget.session.user.isAdmin;
    final updatedItem = await showDialog<KeyIssuanceItem>(
      context: context,
      builder: (dialogContext) => isAdmin
          ? AdminEditDialog(item: item)
          : StaffCorrectionDialog(item: item),
    );
    if (updatedItem == null) return;
    try {
      if (isAdmin) {
        await widget.apiService.adminUpdateLog(
          updatedItem,
          accessToken: widget.session.accessToken,
        );
      } else {
        await widget.apiService.correctLog(
          updatedItem,
          accessToken: widget.session.accessToken,
        );
      }
      await _refreshLogs();
    } catch (error, stackTrace) {
      _reportApiError(error, stackTrace);
    }
  }

  void _openPasswordResetRequests() {
    if (!widget.session.user.isAdmin) return;
    showDialog<void>(
      context: context,
      builder: (context) => AdminPasswordResetRequestsDialog(
        apiService: widget.apiService,
        accessToken: widget.session.accessToken,
      ),
    );
  }

  Future<void> _openChangePasswordDialog() async {
    if (!widget.session.user.isAdmin) return;
    final changed = await showDialog<bool>(
      context: context,
      builder: (context) => AdminChangePasswordDialog(
        apiService: widget.apiService,
        accessToken: widget.session.accessToken,
      ),
    );
    if (changed == true && mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Your password has been updated.')),
      );
    }
  }

  void _openExportDialog() {
    final sb = StringBuffer();
    sb.writeln("RAMADA BY WYNDHAM DOHA OLD TOWN - KEY LOG");
    sb.writeln("Date: $selectedDate | Shift: $selectedShift");
    sb.writeln(
        "Inventory: Total=$totalInventory, Issued=$handoverToGuest, Returned=$returnFromGuest, Missing=$missingKeys, At FD=$remainingInFd");
    sb.writeln("-" * 40);
    for (var it in filteredList) {
      sb.writeln(
          "${it.sNo}. ${it.roomOrAccess} | Issued: ${it.qtyIssued} | Ret: ${it.qtyReturned} | Status: ${it.isMissing ? 'MISSING' : (it.isFullyReturned ? 'RETURNED' : 'PENDING')} | Staff: ${it.issuingStaff}");
    }

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Export & Backup Log'),
        content: SizedBox(
          width: 500,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: 200,
                padding: const EdgeInsets.all(8),
                color: Colors.grey.withOpacity(0.1),
                child: SingleChildScrollView(
                  child: Text(sb.toString(),
                      style: const TextStyle(
                          fontFamily: 'monospace', fontSize: 12)),
                ),
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  ElevatedButton.icon(
                    onPressed: () {
                      final content = sb.toString();
                      Clipboard.setData(ClipboardData(text: content));
                      downloadTextFile(
                        content,
                        'key-log-$selectedDate.txt',
                        'text/plain;charset=utf-8',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('Text log downloaded and copied.')),
                      );
                    },
                    icon: const Icon(Icons.copy),
                    label: const Text('Text'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final jsonStr =
                          jsonEncode(issuances.map((e) => e.toMap()).toList());
                      Clipboard.setData(ClipboardData(text: jsonStr));
                      downloadTextFile(
                        jsonStr,
                        'key-log-$selectedDate.json',
                        'application/json;charset=utf-8',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content:
                                Text('JSON backup downloaded and copied.')),
                      );
                    },
                    icon: const Icon(Icons.data_object),
                    label: const Text('JSON'),
                  ),
                  OutlinedButton.icon(
                    onPressed: () {
                      final csv = KeyLogExport.toCsv(filteredList);
                      Clipboard.setData(ClipboardData(text: csv));
                      downloadTextFile(
                        csv,
                        'key-log-$selectedDate.csv',
                        'text/csv;charset=utf-8',
                      );
                      ScaffoldMessenger.of(context).showSnackBar(
                        const SnackBar(
                            content: Text('CSV downloaded and copied.')),
                      );
                    },
                    icon: const Icon(Icons.table_chart),
                    label: const Text('CSV'),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.pop(ctx), child: const Text('Close')),
        ],
      ),
    );
  }

  void _navigateToDashboardSection(int section) {
    if (!widget.session.user.isAdmin && section > 1) return;
    if (section > (widget.session.user.isAdmin ? 3 : 1)) return;
    if (_dashboardScrollController.hasClients) {
      _dashboardScrollController.jumpTo(0);
    }
    setState(() => _selectedDashboardSection = section);
    if (section == 3) unawaited(_loadAdminConsole());
  }

  Widget _buildOperationsRail({required bool extended}) => Container(
        width: extended ? 232 : 76,
        decoration: const BoxDecoration(
          color: RamadaColors.charcoalSurface,
          border: Border(
            right: BorderSide(color: RamadaColors.charcoalBorder),
          ),
        ),
        child: SafeArea(
          child: Column(
            children: [
              Padding(
                padding: EdgeInsets.fromLTRB(
                  extended ? 18 : 10,
                  20,
                  extended ? 18 : 10,
                  20,
                ),
                child: Row(
                  mainAxisAlignment: extended
                      ? MainAxisAlignment.start
                      : MainAxisAlignment.center,
                  children: [
                    Container(
                      width: 40,
                      height: 40,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [
                            RamadaColors.burgundy,
                            RamadaColors.burgundyDark,
                          ],
                          begin: Alignment.topLeft,
                          end: Alignment.bottomRight,
                        ),
                        borderRadius: BorderRadius.circular(12),
                        border: Border.all(
                          color: RamadaColors.gold.withValues(alpha: 0.55),
                        ),
                      ),
                      child: const Icon(
                        Icons.vpn_key_rounded,
                        color: RamadaColors.goldLight,
                        size: 20,
                      ),
                    ),
                    if (extended) ...[
                      const SizedBox(width: 11),
                      const Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              'RAMADA',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: Colors.white,
                                fontSize: 13,
                                fontWeight: FontWeight.w900,
                                letterSpacing: 1.1,
                              ),
                            ),
                            SizedBox(height: 2),
                            Text(
                              'KEY OPERATIONS',
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: RamadaColors.charcoalMuted,
                                fontSize: 9,
                                fontWeight: FontWeight.w700,
                                letterSpacing: 0.7,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ],
                ),
              ),
              if (extended)
                Padding(
                  padding: const EdgeInsets.fromLTRB(20, 2, 16, 10),
                  child: Row(
                    children: [
                      Text(
                        'WORKSPACE',
                        style: TextStyle(
                          color: RamadaColors.charcoalMuted.withValues(
                            alpha: 0.72,
                          ),
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1.15,
                        ),
                      ),
                      const SizedBox(width: 10),
                      const Expanded(child: Divider(height: 1)),
                    ],
                  ),
                ),
              Expanded(
                child: NavigationRail(
                  backgroundColor: Colors.transparent,
                  extended: extended,
                  minWidth: 76,
                  minExtendedWidth: 232,
                  groupAlignment: -1,
                  labelType: extended
                      ? NavigationRailLabelType.none
                      : NavigationRailLabelType.all,
                  selectedIndex: _selectedDashboardSection,
                  onDestinationSelected: _navigateToDashboardSection,
                  indicatorColor: RamadaColors.burgundy.withValues(alpha: 0.35),
                  selectedIconTheme: const IconThemeData(
                    color: RamadaColors.goldLight,
                    size: 20,
                  ),
                  unselectedIconTheme: const IconThemeData(
                    color: RamadaColors.charcoalMuted,
                    size: 19,
                  ),
                  indicatorShape: RoundedRectangleBorder(
                    borderRadius: BorderRadius.circular(10),
                  ),
                  selectedLabelTextStyle: const TextStyle(
                    color: Colors.white,
                    fontSize: 12,
                    fontWeight: FontWeight.w700,
                  ),
                  unselectedLabelTextStyle: const TextStyle(
                    color: RamadaColors.charcoalMuted,
                    fontSize: 11,
                  ),
                  destinations: [
                    NavigationRailDestination(
                      icon: Icon(Icons.space_dashboard_outlined),
                      selectedIcon: Icon(Icons.space_dashboard_rounded),
                      label: const Text('Overview'),
                    ),
                    NavigationRailDestination(
                      icon: Icon(Icons.vpn_key_outlined),
                      selectedIcon: Icon(Icons.vpn_key_rounded),
                      label: const Text('Key log'),
                    ),
                    if (widget.session.user.isAdmin) ...[
                      const NavigationRailDestination(
                        icon: Icon(Icons.analytics_outlined),
                        selectedIcon: Icon(Icons.analytics_rounded),
                        label: Text('Reports'),
                      ),
                      const NavigationRailDestination(
                        icon: Icon(Icons.admin_panel_settings_outlined),
                        selectedIcon: Icon(Icons.admin_panel_settings),
                        label: Text('Admin tools'),
                      ),
                    ],
                  ],
                ),
              ),
              Padding(
                padding: EdgeInsets.fromLTRB(
                  extended ? 14 : 8,
                  10,
                  extended ? 14 : 8,
                  14,
                ),
                child: extended
                    ? Container(
                        padding: const EdgeInsets.all(11),
                        decoration: BoxDecoration(
                          color: RamadaColors.charcoalRaised,
                          borderRadius: BorderRadius.circular(12),
                          border: Border.all(
                            color: RamadaColors.charcoalBorder,
                          ),
                        ),
                        child: Row(
                          children: [
                            CircleAvatar(
                              radius: 17,
                              backgroundColor:
                                  RamadaColors.burgundy.withValues(alpha: 0.32),
                              child: Text(
                                widget.session.user.displayName.isEmpty
                                    ? '?'
                                    : widget.session.user.displayName[0]
                                        .toUpperCase(),
                                style: const TextStyle(
                                  color: RamadaColors.goldLight,
                                  fontSize: 12,
                                  fontWeight: FontWeight.w800,
                                ),
                              ),
                            ),
                            const SizedBox(width: 10),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    widget.session.user.displayName,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: Colors.white,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w700,
                                    ),
                                  ),
                                  const SizedBox(height: 3),
                                  Text(
                                    widget.session.user.roleLabel,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: RamadaColors.charcoalMuted,
                                      fontSize: 10,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      )
                    : Tooltip(
                        message: widget.session.user.displayName,
                        child: const Icon(
                          Icons.account_circle_outlined,
                          color: RamadaColors.charcoalMuted,
                        ),
                      ),
              ),
            ],
          ),
        ),
      );

  Future<void> _openQuickIssue() async {
    if (_selectedDashboardSection != 1) {
      _navigateToDashboardSection(1);
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _openAddDialog();
      });
      return;
    }
    _openAddDialog();
  }

  void _focusRoomSearch() {
    if (_selectedDashboardSection != 1) {
      _navigateToDashboardSection(1);
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted) return;
      _searchFocusNode.requestFocus();
    });
  }

  Future<void> _exportDocument({required bool asPdf}) async {
    try {
      final entries = filteredList;
      final filename = 'ramada-key-log-$selectedDate';
      final bytes = asPdf
          ? await KeyLogDocumentExport.toPdf(entries)
          : KeyLogDocumentExport.toExcel(entries);
      downloadBinaryFile(
        bytes,
        '$filename.${asPdf ? 'pdf' : 'xlsx'}',
        asPdf
            ? 'application/pdf'
            : 'application/vnd.openxmlformats-officedocument.spreadsheetml.sheet',
      );
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            '${asPdf ? 'PDF' : 'Excel'} export downloaded '
            '(${entries.length} records).',
          ),
        ),
      );
    } catch (error, stackTrace) {
      debugPrint('Key log document export failed: $error\n$stackTrace');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text('Export failed: $error'),
          backgroundColor: RamadaColors.danger,
        ),
      );
    }
  }

  Future<void> _showExportFormats() async {
    final format = await showModalBottomSheet<bool>(
      context: context,
      showDragHandle: true,
      builder: (context) => SafeArea(
        child: Padding(
          padding: const EdgeInsets.fromLTRB(20, 8, 20, 24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text(
                'Export filtered key log',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                key: const ValueKey('export-format-pdf'),
                onPressed: () => Navigator.pop(context, true),
                icon: const Icon(Icons.picture_as_pdf_outlined),
                label: const Text('Download PDF'),
              ),
              OutlinedButton.icon(
                key: const ValueKey('export-format-xlsx'),
                onPressed: () => Navigator.pop(context, false),
                icon: const Icon(Icons.table_view_outlined),
                label: const Text('Download Excel workbook'),
              ),
            ],
          ),
        ),
      ),
    );
    if (format != null && mounted) {
      await _exportDocument(asPdf: format);
    }
  }

  Widget _buildFloatingControlBar(bool isDark) {
    final textColor = isDark ? Colors.white : RamadaColors.charcoalDark;
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 820),
            child: ClipRRect(
              borderRadius: BorderRadius.circular(28),
              child: BackdropFilter(
                filter: ImageFilter.blur(sigmaX: 16, sigmaY: 16),
                child: Container(
                  width: double.infinity,
                  padding:
                      const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                  decoration: BoxDecoration(
                    color:
                        (isDark ? RamadaColors.charcoalSurface : Colors.white)
                            .withValues(alpha: isDark ? 0.88 : 0.9),
                    borderRadius: BorderRadius.circular(28),
                    border: Border.all(
                      color: (isDark
                              ? RamadaColors.goldLight
                              : RamadaColors.burgundy)
                          .withValues(alpha: 0.42),
                    ),
                    boxShadow: [
                      BoxShadow(
                        color: RamadaColors.gold.withValues(alpha: 0.14),
                        blurRadius: 18,
                        spreadRadius: 1,
                      ),
                      BoxShadow(
                        color: Colors.black.withValues(alpha: 0.12),
                        blurRadius: 16,
                        offset: const Offset(0, 5),
                      ),
                    ],
                  ),
                  child: LayoutBuilder(
                    builder: (context, constraints) {
                      final compact = constraints.maxWidth < 560;
                      return Wrap(
                        alignment: WrapAlignment.center,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        spacing: compact ? 4 : 12,
                        runSpacing: 4,
                        children: [
                          KeyStatusBadge(
                            status: KeyStatus.available,
                            isDark: isDark,
                            count: remainingInFd,
                          ),
                          _dockAction(
                            tooltip: 'Issue a key',
                            label: compact ? 'Issue' : '+ Issue Key',
                            icon: Icons.add_rounded,
                            onPressed: _openQuickIssue,
                            color: textColor,
                          ),
                          _dockAction(
                            tooltip: 'Search room',
                            label: compact ? 'Search' : 'Search Room',
                            icon: Icons.search_rounded,
                            onPressed: _focusRoomSearch,
                            color: textColor,
                          ),
                          _dockAction(
                            tooltip: 'Export PDF or Excel',
                            label: compact ? 'Export' : 'Export PDF/Excel',
                            icon: Icons.file_download_outlined,
                            onPressed: _showExportFormats,
                            color: textColor,
                          ),
                        ],
                      );
                    },
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _dockAction({
    required String tooltip,
    required String label,
    required IconData icon,
    required VoidCallback onPressed,
    required Color color,
  }) =>
      Tooltip(
        message: tooltip,
        child: TextButton.icon(
          onPressed: onPressed,
          icon: Icon(icon, size: 18),
          label: Text(label),
          style: TextButton.styleFrom(
            foregroundColor: color,
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(22)),
          ),
        ),
      );

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const RamadaLoadingView(message: 'Loading key log...');
    }
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Scaffold(
      appBar: PreferredSize(
        preferredSize: const Size.fromHeight(68),
        child: Container(
          decoration: BoxDecoration(
            color:
                isDark ? RamadaColors.charcoalSurface : RamadaColors.burgundy,
            border: Border(
              bottom: BorderSide(
                color: isDark
                    ? RamadaColors.charcoalBorder
                    : RamadaColors.burgundyLight,
              ),
            ),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withValues(alpha: isDark ? 0.18 : 0.08),
                blurRadius: 12,
                offset: const Offset(0, 3),
              ),
            ],
          ),
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
              child: LayoutBuilder(
                builder: (context, constraints) {
                  final compact = constraints.maxWidth < 1000;
                  return Row(
                    children: [
                      Expanded(
                        child: Row(
                          children: [
                            Container(
                              padding: const EdgeInsets.all(9),
                              decoration: BoxDecoration(
                                color:
                                    RamadaColors.gold.withValues(alpha: 0.14),
                                borderRadius: BorderRadius.circular(11),
                                border: Border.all(
                                  color:
                                      RamadaColors.gold.withValues(alpha: 0.2),
                                ),
                              ),
                              child: const Icon(
                                Icons.vpn_key_rounded,
                                color: RamadaColors.goldLight,
                                size: 24,
                              ),
                            ),
                            const SizedBox(width: 12),
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                mainAxisAlignment: MainAxisAlignment.center,
                                children: [
                                  const Text(
                                    'RAMADA BY WYNDHAM',
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: Colors.white,
                                      fontWeight: FontWeight.w900,
                                      letterSpacing: 1.6,
                                      fontSize: 14,
                                    ),
                                  ),
                                  Text(
                                    compact
                                        ? '${widget.session.user.displayName} • ${widget.session.user.roleLabel}'
                                        : 'DOHA OLD TOWN • KEY CARD & ACCESS LOG',
                                    overflow: TextOverflow.ellipsis,
                                    style: const TextStyle(
                                      color: RamadaColors.goldLight,
                                      fontSize: 11,
                                      fontWeight: FontWeight.w600,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ],
                        ),
                      ),
                      if (!compact)
                        Padding(
                          padding: const EdgeInsets.symmetric(horizontal: 8),
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            crossAxisAlignment: CrossAxisAlignment.end,
                            children: [
                              Text(
                                widget.session.user.displayName,
                                style: const TextStyle(
                                  color: Colors.white,
                                  fontWeight: FontWeight.w700,
                                  fontSize: 12,
                                ),
                              ),
                              Text(
                                widget.session.user.roleLabel,
                                style: const TextStyle(
                                  color: RamadaColors.goldLight,
                                  fontSize: 10,
                                ),
                              ),
                            ],
                          ),
                        ),
                      IconButton(
                        tooltip: 'Logout',
                        onPressed: () => widget.onLogout(),
                        icon: const Icon(Icons.logout, color: Colors.white),
                      ),
                      IconButton(
                        tooltip: widget.session.user.isAdmin
                            ? 'Manage staff roster'
                            : 'View staff roster',
                        onPressed: _openManageStaffRoster,
                        icon: const Icon(
                          Icons.groups_outlined,
                          color: RamadaColors.goldLight,
                        ),
                      ),
                      if (widget.session.user.isAdmin)
                        IconButton(
                          tooltip: 'Change password',
                          onPressed: _openChangePasswordDialog,
                          icon: const Icon(
                            Icons.key_rounded,
                            color: RamadaColors.goldLight,
                          ),
                        ),
                      if (widget.session.user.isAdmin)
                        IconButton(
                          tooltip: 'Password reset requests',
                          onPressed: _openPasswordResetRequests,
                          icon: const Icon(
                            Icons.password_outlined,
                            color: RamadaColors.goldLight,
                          ),
                        ),
                      const SizedBox(width: 4),
                      if (compact)
                        IconButton(
                          tooltip: 'Export / Share',
                          onPressed: _openExportDialog,
                          icon:
                              const Icon(Icons.ios_share, color: Colors.white),
                        )
                      else
                        ElevatedButton.icon(
                          style: ElevatedButton.styleFrom(
                            backgroundColor: RamadaColors.gold,
                            foregroundColor: Colors.black,
                          ),
                          onPressed: _openExportDialog,
                          icon: const Icon(Icons.ios_share, size: 16),
                          label: const Text(
                            'Export / Share',
                            style: TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      IconButton(
                        tooltip: widget.isDark ? 'Light theme' : 'Dark theme',
                        onPressed: () => widget.onToggleTheme(
                          Theme.of(context).brightness,
                        ),
                        icon: Icon(
                          widget.isDark ? Icons.light_mode : Icons.dark_mode,
                          color: Colors.white,
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ),
        ),
      ),
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          if (MediaQuery.sizeOf(context).width >= 1080)
            _buildOperationsRail(
              extended: MediaQuery.sizeOf(context).width >= 1320,
            ),
          Expanded(
            child: SingleChildScrollView(
              controller: _dashboardScrollController,
              padding: EdgeInsets.fromLTRB(
                MediaQuery.sizeOf(context).width < 700 ? 12 : 26,
                _selectedDashboardSection == 1
                    ? 0
                    : MediaQuery.sizeOf(context).width < 700
                        ? 12
                        : 26,
                MediaQuery.sizeOf(context).width < 700 ? 12 : 26,
                32,
              ),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Padding(
                    padding: EdgeInsets.only(
                      bottom: _selectedDashboardSection == 1 ? 0 : 20,
                    ),
                    child: Row(
                      children: [
                        Expanded(
                          child: Column(
                            crossAxisAlignment: CrossAxisAlignment.start,
                            children: [
                              Text(
                                switch (_selectedDashboardSection) {
                                  1 => 'Key Operations',
                                  2 => 'Reports & Analytics',
                                  3 => 'Admin Console',
                                  _ => 'Operations overview',
                                },
                                style: TextStyle(
                                  color: isDark
                                      ? Colors.white
                                      : RamadaColors.charcoalDark,
                                  fontSize: 24,
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: -0.5,
                                ),
                              ),
                              SizedBox(
                                height: _selectedDashboardSection == 1 ? 2 : 5,
                              ),
                              Text(
                                switch (_selectedDashboardSection) {
                                  1 =>
                                    'Search, issue and return guest key cards',
                                  2 =>
                                    'Historical activity and shift automation',
                                  3 =>
                                    'Manage access, staff, settings and audits',
                                  _ => 'Hotel key inventory and shift activity',
                                },
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  color: isDark
                                      ? RamadaColors.charcoalMuted
                                      : const Color(0xFF526174),
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ),
                        const SizedBox(width: 12),
                        if (_selectedDashboardSection == 1)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Container(
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 10,
                                  vertical: 6,
                                ),
                                decoration: BoxDecoration(
                                  color: isDark
                                      ? RamadaColors.charcoalRaised
                                      : Colors.white,
                                  borderRadius: BorderRadius.circular(20),
                                  border: Border.all(
                                    color: isDark
                                        ? RamadaColors.charcoalBorder
                                        : const Color(0xFFCBD5E1),
                                  ),
                                ),
                                child: Text(
                                  '${filteredList.length} entries',
                                  style: TextStyle(
                                    color: isDark
                                        ? RamadaColors.charcoalMuted
                                        : const Color(0xFF334155),
                                    fontSize: 10,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 2),
                              IconButton(
                                key: const ValueKey('key-log-view-toggle'),
                                tooltip: _showTimeline
                                    ? 'Switch to key log table'
                                    : 'Switch to key timeline',
                                visualDensity: VisualDensity.compact,
                                onPressed: () {
                                  setState(
                                      () => _showTimeline = !_showTimeline);
                                },
                                icon: Icon(
                                  _showTimeline
                                      ? Icons.table_rows_rounded
                                      : Icons.timeline_rounded,
                                  color: isDark
                                      ? RamadaColors.goldLight
                                      : RamadaColors.burgundy,
                                ),
                              ),
                            ],
                          )
                        else
                          Container(
                            padding: const EdgeInsets.symmetric(
                              horizontal: 11,
                              vertical: 9,
                            ),
                            decoration: BoxDecoration(
                              color: isDark
                                  ? RamadaColors.charcoalSurface
                                  : Colors.white,
                              borderRadius: BorderRadius.circular(10),
                              border: Border.all(
                                color: isDark
                                    ? RamadaColors.charcoalBorder
                                    : const Color(0xFFB8C2D0),
                              ),
                            ),
                            child: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Icon(
                                  Icons.calendar_today_rounded,
                                  size: 14,
                                  color: isDark
                                      ? RamadaColors.goldLight
                                      : RamadaColors.burgundy,
                                ),
                                const SizedBox(width: 8),
                                Text(
                                  DateFormat('EEE, d MMM')
                                      .format(DateTime.now()),
                                  style: TextStyle(
                                    color: isDark
                                        ? Colors.white
                                        : RamadaColors.charcoalDark,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                ),
                              ],
                            ),
                          ),
                      ],
                    ),
                  ),
                  if (_storageError != null ||
                      _inventorySyncError != null ||
                      _staffRosterSyncError != null)
                    MaterialBanner(
                      content: Text(
                        _storageError ??
                            _inventorySyncError ??
                            _staffRosterSyncError!,
                      ),
                      leading: const Icon(Icons.warning_amber),
                      actions: [
                        TextButton(
                          onPressed: () async {
                            try {
                              await _refreshLogs();
                              final refreshedRoster =
                                  await widget.apiService.getStaffRoster(
                                token: widget.session.accessToken,
                              );
                              if (mounted) {
                                setState(() {
                                  staffRoster = refreshedRoster;
                                  _staffRosterSyncError = null;
                                });
                              }
                              await _refreshSharedInventory();
                            } catch (error, stackTrace) {
                              _reportApiError(error, stackTrace);
                            }
                          },
                          child: const Text('Retry Connection'),
                        ),
                      ],
                    ),
                  if (_selectedDashboardSection == 0) ...[
                    _buildDashboardShiftControl(),
                    const SizedBox(height: 16),
                    _buildInventoryMetricsBox(),
                    const SizedBox(height: 16),
                    StaffPerformanceChart(metrics: _staffPerformanceMetrics),
                  ],
                  if (_selectedDashboardSection == 1)
                    KeyedSubtree(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          // Filters & Search
                          LayoutBuilder(
                            builder: (context, constraints) {
                              final searchField = TextField(
                                key: const ValueKey('key-log-search-field'),
                                controller: _searchController,
                                focusNode: _searchFocusNode,
                                decoration: InputDecoration(
                                  filled: true,
                                  fillColor: isDark
                                      ? RamadaColors.charcoalRaised
                                      : Colors.white,
                                  prefixIcon: Icon(
                                    Icons.search,
                                    color: isDark
                                        ? RamadaColors.charcoalMuted
                                        : const Color(0xFF526174),
                                  ),
                                  hintText: 'Search room, guest or staff',
                                  hintStyle: TextStyle(
                                    color: isDark
                                        ? RamadaColors.charcoalMuted
                                        : const Color(0xFF64748B),
                                    fontSize: 12,
                                  ),
                                  border: OutlineInputBorder(
                                    borderRadius: BorderRadius.circular(11),
                                    borderSide: BorderSide(
                                      color: isDark
                                          ? RamadaColors.charcoalBorder
                                          : const Color(0xFFB8C2D0),
                                    ),
                                  ),
                                  contentPadding: const EdgeInsets.symmetric(
                                    horizontal: 14,
                                    vertical: 12,
                                  ),
                                ),
                                onChanged: (v) =>
                                    setState(() => searchQuery = v),
                              );
                              final shiftSelector = SizedBox(
                                width: constraints.maxWidth < 680
                                    ? double.infinity
                                    : 270,
                                child: Tooltip(
                                  message: 'Select your duty shift',
                                  child: InputDecorator(
                                    decoration: InputDecoration(
                                      labelText: 'Duty Shift',
                                      labelStyle: TextStyle(
                                        color: isDark
                                            ? RamadaColors.charcoalMuted
                                            : const Color(0xFF526174),
                                        fontSize: 11,
                                      ),
                                      filled: true,
                                      fillColor: isDark
                                          ? RamadaColors.charcoalRaised
                                          : Colors.white,
                                      enabledBorder: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(11),
                                        borderSide: BorderSide(
                                          color: isDark
                                              ? RamadaColors.charcoalBorder
                                              : const Color(0xFFD8DEE8),
                                        ),
                                      ),
                                      contentPadding:
                                          const EdgeInsets.symmetric(
                                        horizontal: 12,
                                        vertical: 4,
                                      ),
                                      border: OutlineInputBorder(
                                        borderRadius: BorderRadius.circular(11),
                                        borderSide: BorderSide(
                                          color: isDark
                                              ? RamadaColors.charcoalBorder
                                              : const Color(0xFFB8C2D0),
                                        ),
                                      ),
                                    ),
                                    child: DropdownButtonHideUnderline(
                                      child: DropdownButton<String>(
                                        key: const ValueKey(
                                            'dashboard:duty-shift'),
                                        value: selectedShift,
                                        isExpanded: true,
                                        items: shifts
                                            .where((shift) =>
                                                widget.session.user.isAdmin ||
                                                shift != 'All Shifts')
                                            .map((s) => DropdownMenuItem(
                                                value: s, child: Text(s)))
                                            .toList(),
                                        onChanged: (value) {
                                          if (value != null) {
                                            unawaited(_selectShift(value));
                                          }
                                        },
                                      ),
                                    ),
                                  ),
                                ),
                              );
                              if (constraints.maxWidth < 680) {
                                return Column(
                                  crossAxisAlignment:
                                      CrossAxisAlignment.stretch,
                                  children: [
                                    searchField,
                                    const SizedBox(height: 12),
                                    shiftSelector,
                                  ],
                                );
                              }
                              return Row(
                                children: [
                                  Expanded(child: searchField),
                                  const SizedBox(width: 12),
                                  shiftSelector,
                                ],
                              );
                            },
                          ),
                          const SizedBox(height: 12),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            children: [
                              for (final (filter, label) in [
                                ('ALL', 'All'),
                                ('PENDING', 'Pending'),
                                ('RETURNED', 'Returned'),
                                ('MISSING', 'Missing'),
                                ('CARRIED', 'Carried forward'),
                              ])
                                ChoiceChip(
                                  key: ValueKey('key-log-filter-$filter'),
                                  label: Text(
                                    '$label  ${_quickFilterCount(filter)}',
                                  ),
                                  selected: activeFilter == filter,
                                  showCheckmark: false,
                                  labelStyle: TextStyle(
                                    color: activeFilter == filter
                                        ? Colors.white
                                        : (isDark
                                            ? RamadaColors.charcoalMuted
                                            : const Color(0xFF334155)),
                                    fontSize: 11,
                                    fontWeight: FontWeight.w700,
                                  ),
                                  selectedColor: RamadaColors.burgundy,
                                  backgroundColor: isDark
                                      ? RamadaColors.charcoalSurface
                                      : Colors.white,
                                  side: BorderSide(
                                    color: isDark
                                        ? RamadaColors.charcoalBorder
                                        : const Color(0xFFD1D9E3),
                                  ),
                                  onSelected: (_) {
                                    setState(() => activeFilter = filter);
                                  },
                                ),
                            ],
                          ),
                          const SizedBox(height: 8),
                          AnimatedSwitcher(
                            duration: const Duration(milliseconds: 240),
                            reverseDuration: const Duration(milliseconds: 180),
                            switchInCurve: Curves.easeOutCubic,
                            switchOutCurve: Curves.easeInCubic,
                            child: KeyedSubtree(
                              key: ValueKey(
                                '${_showTimeline ? 'timeline' : 'table'}-'
                                '$activeFilter-$selectedDate-$selectedShift-'
                                '${filteredList.map((item) => item.toMap()).toList()}',
                              ),
                              child: _showTimeline
                                  ? _buildKeyTimeline(isDark)
                                  : _buildIssuanceTable(),
                            ),
                          ),
                        ],
                      ),
                    ),
                  if (_selectedDashboardSection == 2) ...[
                    _buildShiftAutomationBanner(isDark),
                    const SizedBox(height: 16),
                    _buildReportsAnalytics(isDark),
                  ],
                  if (_selectedDashboardSection == 3 &&
                      widget.session.user.isAdmin)
                    _buildAdminConsole(isDark),
                ],
              ),
            ),
          ),
        ],
      ),
      bottomNavigationBar: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _buildFloatingControlBar(isDark),
          if (MediaQuery.sizeOf(context).width < 1080)
            NavigationBar(
              height: 64,
              backgroundColor: RamadaColors.charcoalSurface,
              indicatorColor: RamadaColors.burgundy.withValues(alpha: 0.35),
              selectedIndex: _selectedDashboardSection,
              onDestinationSelected: _navigateToDashboardSection,
              destinations: [
                const NavigationDestination(
                  icon: Icon(Icons.space_dashboard_outlined),
                  selectedIcon: Icon(Icons.space_dashboard_rounded),
                  label: 'Overview',
                ),
                const NavigationDestination(
                  icon: Icon(Icons.vpn_key_outlined),
                  selectedIcon: Icon(Icons.vpn_key_rounded),
                  label: 'Key log',
                ),
                if (widget.session.user.isAdmin) ...[
                  const NavigationDestination(
                    icon: Icon(Icons.analytics_outlined),
                    selectedIcon: Icon(Icons.analytics_rounded),
                    label: 'Reports',
                  ),
                  const NavigationDestination(
                    icon: Icon(Icons.admin_panel_settings_outlined),
                    selectedIcon: Icon(Icons.admin_panel_settings),
                    label: 'Admin tools',
                  ),
                ],
              ],
            ),
        ],
      ),
    );
  }

  Widget _buildDashboardShiftControl() => Card(
        margin: EdgeInsets.zero,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: const BorderSide(color: RamadaColors.charcoalBorder),
        ),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const Row(
                children: [
                  Icon(
                    Icons.schedule_rounded,
                    color: RamadaColors.goldLight,
                    size: 20,
                  ),
                  SizedBox(width: 10),
                  Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'ACTIVE SHIFT',
                        style: TextStyle(
                          color: RamadaColors.charcoalMuted,
                          fontSize: 9,
                          fontWeight: FontWeight.w800,
                          letterSpacing: 1,
                        ),
                      ),
                      SizedBox(height: 3),
                      Text(
                        'Inventory snapshot',
                        style: TextStyle(
                          fontSize: 12,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
              DropdownButton<String>(
                key: const ValueKey('dashboard:duty-shift'),
                isExpanded: true,
                value: selectedShift,
                items: shifts
                    .where((shift) =>
                        widget.session.user.isAdmin || shift != 'All Shifts')
                    .map((shift) => DropdownMenuItem(
                          value: shift,
                          child: Text(shift),
                        ))
                    .toList(),
                onChanged: (value) {
                  if (value != null) unawaited(_selectShift(value));
                },
              ),
            ],
          ),
        ),
      );

  Widget _buildReportsAnalytics(bool isDark) {
    final historicalEntries = List<KeyIssuanceItem>.of(issuances)
      ..sort((first, second) {
        final dateOrder = second.shiftDate.compareTo(first.shiftDate);
        return dateOrder != 0 ? dateOrder : second.sNo.compareTo(first.sNo);
      });
    final recordedDates =
        issuances.map((entry) => entry.shiftDate).toSet().length;
    final carriedEntries =
        issuances.where((entry) => entry.isCarriedForward).length;
    final surfaceColor = isDark ? RamadaColors.charcoalSurface : Colors.white;
    final borderColor =
        isDark ? RamadaColors.charcoalBorder : const Color(0xFFD1D9E3);
    final primaryTextColor = isDark ? Colors.white : RamadaColors.charcoalDark;
    final secondaryTextColor =
        isDark ? RamadaColors.charcoalMuted : const Color(0xFF475569);
    final accentColor = isDark ? RamadaColors.goldLight : RamadaColors.burgundy;

    Widget summaryCard(
      double width,
      String label,
      String value,
      IconData icon,
    ) =>
        SizedBox(
          width: width,
          child: Card(
            color: surfaceColor,
            margin: EdgeInsets.zero,
            shape: RoundedRectangleBorder(
              borderRadius: BorderRadius.circular(14),
              side: BorderSide(color: borderColor),
            ),
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Icon(icon, color: accentColor, size: 20),
                  const SizedBox(height: 14),
                  Text(
                    value,
                    style: TextStyle(
                      color: primaryTextColor,
                      fontSize: 23,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const SizedBox(height: 3),
                  Text(
                    label,
                    style: TextStyle(
                      color: secondaryTextColor,
                      fontSize: 11,
                    ),
                  ),
                ],
              ),
            ),
          ),
        );

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        LayoutBuilder(
          builder: (context, constraints) {
            const gap = 12.0;
            final cardWidth = constraints.maxWidth < 520
                ? constraints.maxWidth
                : (constraints.maxWidth - gap * 2) / 3;
            return Wrap(
              spacing: gap,
              runSpacing: gap,
              children: [
                summaryCard(cardWidth, 'Historical log entries',
                    '${issuances.length}', Icons.receipt_long_outlined),
                summaryCard(cardWidth, 'Dates represented', '$recordedDates',
                    Icons.event_note),
                summaryCard(cardWidth, 'Carry-forward records',
                    '$carriedEntries', Icons.sync_alt_rounded),
              ],
            );
          },
        ),
        const SizedBox(height: 18),
        Card(
          color: surfaceColor,
          margin: EdgeInsets.zero,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: borderColor),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Historical key activity',
                  style: TextStyle(
                    color: primaryTextColor,
                    fontSize: 16,
                    fontWeight: FontWeight.w800,
                  ),
                ),
                const SizedBox(height: 4),
                Text(
                  'Latest entries across all recorded dates and shifts',
                  style: TextStyle(
                    color: secondaryTextColor,
                    fontSize: 11,
                  ),
                ),
                const SizedBox(height: 10),
                if (historicalEntries.isEmpty)
                  const Padding(
                    padding: EdgeInsets.symmetric(vertical: 24),
                    child:
                        Center(child: Text('No historical key activity yet.')),
                  )
                else
                  ...historicalEntries.take(12).map((entry) {
                    final date = DateTime.tryParse(entry.shiftDate);
                    final dateLabel = date == null
                        ? entry.shiftDate
                        : DateFormat('d MMM yyyy').format(date);
                    final status = entry.isMissing
                        ? 'Missing'
                        : entry.isFullyReturned
                            ? 'Returned'
                            : 'Outstanding';
                    final statusColor = entry.isMissing
                        ? (isDark
                            ? const Color(0xFFFF9A9A)
                            : RamadaColors.dangerText)
                        : entry.isFullyReturned
                            ? (isDark
                                ? const Color(0xFF7BE0A6)
                                : RamadaColors.successText)
                            : (isDark
                                ? const Color(0xFFFFD180)
                                : RamadaColors.warningText);
                    return ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: CircleAvatar(
                        backgroundColor: accentColor.withValues(
                          alpha: isDark ? 0.18 : 0.1,
                        ),
                        child: Icon(
                          entry.isCarriedForward
                              ? Icons.sync_alt_rounded
                              : Icons.vpn_key_rounded,
                          color: accentColor,
                          size: 18,
                        ),
                      ),
                      title: Text(
                        '${entry.roomOrAccess}  ·  ${entry.issuingStaff}',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(
                          color: primaryTextColor,
                          fontSize: 12,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                      subtitle: Text(
                        '$dateLabel  ·  ${entry.shiftPeriod}  ·  ${entry.qtyIssued} issued',
                        maxLines: 1,
                        overflow: TextOverflow.ellipsis,
                        style: TextStyle(color: secondaryTextColor),
                      ),
                      trailing: Text(
                        status,
                        style: TextStyle(
                          color: statusColor,
                          fontSize: 10,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: surfaceColor,
            borderRadius: BorderRadius.circular(13),
            border: Border.all(color: borderColor),
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Row(
                children: [
                  Icon(Icons.auto_mode_rounded, color: accentColor),
                  const SizedBox(width: 12),
                  Expanded(
                    child: Text(
                      'Daily CSV reports are generated automatically. Download them only when requested.',
                      style: TextStyle(
                        color: secondaryTextColor,
                        fontSize: 11,
                        height: 1.4,
                      ),
                    ),
                  ),
                ],
              ),
              if (_dailyReportError != null) ...[
                const SizedBox(height: 8),
                Text(
                  _dailyReportError!,
                  style: const TextStyle(color: RamadaColors.dangerText),
                ),
              ],
              const SizedBox(height: 12),
              Align(
                alignment: Alignment.centerRight,
                child: FilledButton.icon(
                  key: const ValueKey('reports:download-latest'),
                  onPressed: _isDownloadingDailyReport
                      ? null
                      : _downloadLatestDailyReport,
                  icon: _isDownloadingDailyReport
                      ? const SizedBox(
                          width: 16,
                          height: 16,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.download_rounded),
                  label: Text(
                    _isDownloadingDailyReport
                        ? 'Loading report...'
                        : 'Download latest report',
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }

  Widget _buildAdminConsole(bool isDark) {
    final borderColor =
        isDark ? RamadaColors.charcoalBorder : const Color(0xFFD1D9E3);
    final secondaryTextColor =
        isDark ? RamadaColors.charcoalMuted : const Color(0xFF475569);
    final shifts = this.shifts.where((shift) => shift != 'All Shifts');

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        if (_isLoadingAdminConsole) const LinearProgressIndicator(),
        if (_adminConsoleError != null)
          MaterialBanner(
            content: Text(_adminConsoleError!),
            leading: const Icon(Icons.warning_amber),
            actions: [
              TextButton(
                onPressed: _isLoadingAdminConsole
                    ? null
                    : () => unawaited(_loadAdminConsole()),
                child: const Text('Retry'),
              ),
            ],
          ),
        const SizedBox(height: 8),
        Text(
          'User and role management',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
        ),
        const SizedBox(height: 4),
        Text(
          'New signups start with Reception access. Role or account-status changes revoke active sessions.',
          style: TextStyle(color: secondaryTextColor, fontSize: 12),
        ),
        const SizedBox(height: 10),
        if (_adminUsers.isEmpty && !_isLoadingAdminConsole)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No user accounts found.'),
            ),
          )
        else
          ..._adminUsers.map(
            (account) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: Padding(
                padding: const EdgeInsets.fromLTRB(14, 8, 14, 12),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(account.displayName),
                      subtitle: Text('@${account.username}'),
                      trailing: Text(
                        account.isActive ? 'Active' : 'Inactive',
                        style: TextStyle(
                          color: account.isActive
                              ? RamadaColors.successText
                              : RamadaColors.dangerText,
                          fontWeight: FontWeight.w700,
                        ),
                      ),
                    ),
                    Wrap(
                      spacing: 16,
                      runSpacing: 8,
                      crossAxisAlignment: WrapCrossAlignment.center,
                      children: [
                        DropdownButton<String>(
                          value: account.role,
                          items: const [
                            DropdownMenuItem(
                              value: 'reception',
                              child: Text('Reception / Front Desk'),
                            ),
                            DropdownMenuItem(
                              value: 'admin',
                              child: Text('Admin'),
                            ),
                          ],
                          onChanged: _isLoadingAdminConsole
                              ? null
                              : (role) {
                                  if (role != null && role != account.role) {
                                    unawaited(
                                      _updateAdminUser(account, role: role),
                                    );
                                  }
                                },
                        ),
                        Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Switch.adaptive(
                              value: account.isActive,
                              onChanged: _isLoadingAdminConsole
                                  ? null
                                  : (isActive) => unawaited(
                                        _updateAdminUser(
                                          account,
                                          isActive: isActive,
                                        ),
                                      ),
                            ),
                            const Text('Account active'),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            ),
          ),
        const SizedBox(height: 18),
        Row(
          children: [
            Expanded(
              child: Text(
                'Staff shift assignments',
                style: Theme.of(context).textTheme.titleMedium?.copyWith(
                      fontWeight: FontWeight.w800,
                    ),
              ),
            ),
            TextButton.icon(
              onPressed: _selectAdminShiftDate,
              icon: const Icon(Icons.calendar_today_outlined, size: 16),
              label: Text(
                DateFormat('d MMM yyyy')
                    .format(DateTime.parse(_adminShiftDate)),
              ),
            ),
          ],
        ),
        Text(
          'Assign active Reception accounts to a shift for the selected date.',
          style: TextStyle(color: secondaryTextColor, fontSize: 12),
        ),
        const SizedBox(height: 10),
        if (_adminShiftAssignments.isEmpty && !_isLoadingAdminConsole)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No active Reception accounts to assign.'),
            ),
          )
        else
          ..._adminShiftAssignments.map(
            (assignment) => Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                title: Text(assignment.displayName),
                subtitle: Text('@${assignment.username}'),
                trailing: DropdownButton<String>(
                  value: assignment.shiftPeriod,
                  hint: const Text('Not assigned'),
                  items: [
                    for (final shift in shifts)
                      DropdownMenuItem(value: shift, child: Text(shift)),
                  ],
                  onChanged: (shift) {
                    if (shift != null && shift != assignment.shiftPeriod) {
                      unawaited(_assignStaffShift(assignment, shift));
                    }
                  },
                ),
              ),
            ),
          ),
        const SizedBox(height: 18),
        Text(
          'System settings',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
        ),
        const SizedBox(height: 10),
        Card(
          child: Padding(
            padding: const EdgeInsets.all(14),
            child: Wrap(
              spacing: 10,
              runSpacing: 8,
              children: [
                OutlinedButton.icon(
                  onPressed: _openInventoryLimitDialog,
                  icon: const Icon(Icons.key_rounded),
                  label: const Text('Key inventory'),
                ),
                OutlinedButton.icon(
                  onPressed: _openManageStaffRoster,
                  icon: const Icon(Icons.groups_outlined),
                  label: const Text('Staff roster'),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 18),
        Text(
          'Recent audit activity',
          style: Theme.of(context).textTheme.titleMedium?.copyWith(
                fontWeight: FontWeight.w800,
              ),
        ),
        const SizedBox(height: 10),
        if (_adminAuditEntries.isEmpty && !_isLoadingAdminConsole)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No key log audit records found.'),
            ),
          )
        else
          ..._adminAuditEntries.take(30).map(
                (entry) => Card(
                  margin: const EdgeInsets.only(bottom: 8),
                  child: ExpansionTile(
                    title: Text('${entry.action} · Key log #${entry.logId}'),
                    subtitle: Text(
                      '${entry.actorUsername} (${entry.actorRole}) · ${entry.createdAt}',
                    ),
                    childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    children: [
                      Align(
                        alignment: Alignment.centerLeft,
                        child: SelectableText('Before: ${entry.beforeJson}'),
                      ),
                      if (entry.afterJson != null) ...[
                        const SizedBox(height: 8),
                        Align(
                          alignment: Alignment.centerLeft,
                          child: SelectableText('After: ${entry.afterJson}'),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
        const SizedBox(height: 18),
        Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            border: Border.all(color: borderColor),
            borderRadius: BorderRadius.circular(12),
          ),
          child: Text(
            'Archived records and daily reports are available in Reports & Analytics. Reception accounts only see their current shift.',
            style: TextStyle(color: secondaryTextColor, fontSize: 12),
          ),
        ),
      ],
    );
  }

  Widget _buildInventoryMetricsBox() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    final healthyColor =
        isDark ? const Color(0xFF7BE0A6) : RamadaColors.successText;
    final criticalColor =
        isDark ? const Color(0xFFFF9A9A) : RamadaColors.dangerText;
    return Card(
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(16),
        side: BorderSide(
          color: isDark ? RamadaColors.charcoalBorder : const Color(0xFFCBD5E1),
        ),
      ),
      child: Padding(
        padding: const EdgeInsets.all(20),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    'KEY INVENTORY',
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(
                      color: isDark
                          ? RamadaColors.charcoalMuted
                          : const Color(0xFF475569),
                      fontWeight: FontWeight.w800,
                      fontSize: 10,
                      letterSpacing: 1.15,
                    ),
                  ),
                ),
                if (widget.session.user.isAdmin)
                  IconButton(
                    tooltip: 'Manage key stock',
                    onPressed: _openInventoryLimitDialog,
                    icon: const Icon(
                      Icons.add_box_outlined,
                      color: RamadaColors.gold,
                    ),
                  ),
                const SizedBox(width: 4),
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: remainingInFd >= 20
                        ? (isDark
                            ? const Color(0xFF173E2C)
                            : RamadaColors.successBg)
                        : (isDark
                            ? const Color(0xFF4A2528)
                            : RamadaColors.dangerBg),
                    borderRadius: BorderRadius.circular(6),
                    border: Border.all(
                      color: remainingInFd >= 20
                          ? healthyColor.withValues(alpha: 0.28)
                          : criticalColor.withValues(alpha: 0.28),
                    ),
                  ),
                  child: Text(
                    remainingInFd >= 20 ? 'Stock Healthy' : 'Stock Critical',
                    style: TextStyle(
                      color: remainingInFd >= 20 ? healthyColor : criticalColor,
                      fontWeight: FontWeight.w700,
                      fontSize: 10,
                    ),
                  ),
                ),
              ],
            ),
            const SizedBox(height: 14),
            InventoryDistributionChart(
              metrics: [
                InventoryMetric(
                  label: 'Total Keys',
                  count: totalInventory,
                  color: const Color(0xFFC43F59),
                ),
                InventoryMetric(
                  label: 'Handover Issued',
                  count: handoverToGuest,
                  color: const Color(0xFF1769AA),
                ),
                InventoryMetric(
                  label: 'Return from Guest',
                  count: returnFromGuest,
                  color: const Color(0xFF14805C),
                ),
                InventoryMetric(
                  label: 'Missing',
                  count: missingKeys,
                  color: const Color(0xFFB45309),
                ),
                InventoryMetric(
                  label: 'Available at Desk',
                  count: remainingInFd,
                  color: const Color(0xFF7441A6),
                ),
              ],
              onMetricTap: (label) {
                final summaryName = switch (label) {
                  'Missing' => 'Missing Keys',
                  'Available at Desk' => 'Remaining in FD',
                  _ => label,
                };
                _openMetricSummary(summaryName);
              },
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildShiftAutomationBanner(bool isDark) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
      decoration: BoxDecoration(
        color:
            isDark ? RamadaColors.charcoalSurface : RamadaColors.goldContainer,
        borderRadius: BorderRadius.circular(13),
        border: Border.all(
          color: isDark
              ? RamadaColors.charcoalBorder
              : RamadaColors.gold.withValues(alpha: 0.3),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.sync,
            color: isDark ? RamadaColors.goldLight : RamadaColors.burgundy,
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Shift automation',
                  style: TextStyle(
                    color: isDark ? Colors.white : RamadaColors.burgundyDark,
                    fontWeight: FontWeight.w700,
                    fontSize: 12,
                  ),
                ),
                const SizedBox(height: 2),
                Text(
                  'Unreturned keys carry forward at shift handover.',
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                  style: TextStyle(
                    color:
                        isDark ? RamadaColors.charcoalMuted : Colors.blueGrey,
                    fontSize: 10,
                  ),
                ),
              ],
            ),
          ),
          FilledButton.tonal(
            style: FilledButton.styleFrom(
              backgroundColor: RamadaColors.burgundy.withValues(
                alpha: isDark ? 0.25 : 0.1,
              ),
              foregroundColor:
                  isDark ? RamadaColors.goldLight : RamadaColors.burgundy,
              visualDensity: VisualDensity.compact,
            ),
            onPressed: _triggerAutoCarryForward,
            child: const Text('Sync'),
          ),
        ],
      ),
    );
  }

  List<KeyIssuanceItem> get _metricScopeEntries => issuances.where((item) {
        final matchesDate =
            selectedDate == 'ALL' || item.shiftDate == selectedDate;
        final matchesShift =
            selectedShift == 'All Shifts' || item.shiftPeriod == selectedShift;
        return matchesDate && matchesShift;
      }).toList();

  void _openMetricSummary(String title) {
    final scopedEntries = _metricScopeEntries;
    final matchingEntries = switch (title) {
      'Handover Issued' => scopedEntries.where((item) {
          return item.remainingUnreturnedQty - item.missingQuantity > 0;
        }).toList(),
      'Return from Guest' =>
        scopedEntries.where((item) => item.qtyReturned > 0).toList(),
      'Missing Keys' =>
        scopedEntries.where((item) => item.missingQuantity > 0).toList(),
      _ => scopedEntries,
    };
    final metricCount = switch (title) {
      'Total Keys' => totalInventory,
      'Handover Issued' => handoverToGuest,
      'Return from Guest' => returnFromGuest,
      'Missing Keys' => missingKeys,
      'Remaining in FD' => remainingInFd,
      _ => 0,
    };
    final unit = switch (title) {
      'Total Keys' || 'Missing Keys' => 'pcs',
      'Handover Issued' => 'keys currently with guests',
      'Return from Guest' => 'keys returned',
      'Remaining in FD' => 'keys available at the front desk',
      _ => 'items',
    };
    showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: SizedBox(
          width: 440,
          child: SingleChildScrollView(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Text('$metricCount $unit'),
                const SizedBox(height: 6),
                Text(
                  'Scope: ${selectedDate == 'ALL' ? 'All dates' : selectedDate} • $selectedShift',
                  style: Theme.of(dialogContext).textTheme.bodySmall,
                ),
                const Divider(height: 24),
                if (matchingEntries.isEmpty)
                  const Text('No key log records in this summary.')
                else
                  for (final item in matchingEntries)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      title: Text(item.roomOrAccess),
                      subtitle: Text(
                        '${item.guestOrHolderName.isEmpty ? item.issuingStaff : item.guestOrHolderName} • Issued ${item.qtyIssued}, returned ${item.qtyReturned}${item.missingQuantity > 0 ? ' • Missing ${item.missingQuantity}' : ''}',
                      ),
                    ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Widget _buildKeyTimeline(bool isDark) {
    final entries = filteredList;
    if (entries.isEmpty) {
      return const Card(
        key: ValueKey('key-log-empty-timeline'),
        child: Padding(
          padding: EdgeInsets.all(28),
          child: Center(child: Text('No key activity matches these filters.')),
        ),
      );
    }

    final primaryColor = isDark ? Colors.white : RamadaColors.charcoalDark;
    final secondaryColor =
        isDark ? RamadaColors.charcoalMuted : const Color(0xFF475569);
    final connectorColor =
        isDark ? RamadaColors.charcoalBorder : const Color(0xFFD1D9E3);
    final accentColor = isDark ? RamadaColors.goldLight : RamadaColors.burgundy;

    DateTime? parseDateTime(String? value) {
      if (value == null || value.isEmpty) return null;
      return DateTime.tryParse(value) ??
          DateFormat('dd-MMM-yyyy hh:mm a').tryParse(value);
    }

    return Column(
      key: const ValueKey('key-log-timeline'),
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        for (final item in entries)
          Builder(
            builder: (context) {
              final checkoutDate = item.checkOutDate == null
                  ? null
                  : DateTime.tryParse(item.checkOutDate!);
              final isLongStay = item.isPending &&
                  checkoutDate != null &&
                  DateUtils.dateOnly(checkoutDate)
                      .isBefore(DateUtils.dateOnly(DateTime.now()));
              final status = item.isMissing
                  ? KeyStatus.missing
                  : item.isFullyReturned
                      ? KeyStatus.returned
                      : isLongStay
                          ? KeyStatus.longStay
                          : KeyStatus.issued;
              final events = <(DateTime?, String, String, IconData, Color)>[
                (
                  parseDateTime(item.issuedDateTime),
                  'Key issued',
                  '${item.qtyIssued} key cards · ${item.issuingStaff} on duty',
                  Icons.vpn_key_rounded,
                  const Color(0xFF3B9AE1),
                ),
                if (item.qtyReturned > 0)
                  (
                    parseDateTime(item.returnedDateTime),
                    'Key returned',
                    '${item.qtyReturned} returned'
                        '${item.keyReceivedBy == null ? '' : ' · Received by ${item.keyReceivedBy}'}',
                    Icons.keyboard_return_rounded,
                    const Color(0xFF21A675),
                  ),
                if (item.isMissing)
                  (
                    null,
                    'Key marked missing',
                    '${item.missingQuantity} key cards marked missing',
                    Icons.warning_amber_rounded,
                    const Color(0xFFE44855),
                  ),
              ]..sort((a, b) {
                  if (a.$1 == null) return 1;
                  if (b.$1 == null) return -1;
                  return a.$1!.compareTo(b.$1!);
                });
              return Card(
                key: ValueKey('timeline-entry-${item.id}'),
                color: isDark ? RamadaColors.charcoalSurface : Colors.white,
                margin: const EdgeInsets.only(bottom: 12),
                shape: RoundedRectangleBorder(
                  borderRadius: BorderRadius.circular(14),
                  side: BorderSide(
                    color: isDark
                        ? RamadaColors.charcoalBorder
                        : const Color(0xFFD1D9E3),
                  ),
                ),
                child: Tooltip(
                  message: 'Open key log entry',
                  child: InkWell(
                    onTap: () => _openEditDialog(item),
                    borderRadius: BorderRadius.circular(14),
                    child: Padding(
                      padding: const EdgeInsets.all(16),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  item.roomOrAccess,
                                  style: TextStyle(
                                    color: primaryColor,
                                    fontWeight: FontWeight.w800,
                                    fontSize: 14,
                                  ),
                                ),
                              ),
                              KeyStatusBadge(status: status, isDark: isDark),
                            ],
                          ),
                          const SizedBox(height: 3),
                          Text(
                            '${item.guestOrHolderName.isEmpty ? 'Guest not specified' : item.guestOrHolderName}'
                            ' · ${item.shiftDate} · ${item.shiftPeriod}',
                            style: TextStyle(
                              color: secondaryColor,
                              fontSize: 11,
                            ),
                          ),
                          const SizedBox(height: 14),
                          for (var index = 0; index < events.length; index++)
                            Row(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                SizedBox(
                                  width: 28,
                                  child: Column(
                                    children: [
                                      Container(
                                        width: 24,
                                        height: 24,
                                        decoration: BoxDecoration(
                                          color: events[index]
                                              .$5
                                              .withValues(alpha: 0.14),
                                          shape: BoxShape.circle,
                                          boxShadow: [
                                            BoxShadow(
                                              color: events[index]
                                                  .$5
                                                  .withValues(alpha: 0.15),
                                              blurRadius: 8,
                                            ),
                                          ],
                                        ),
                                        child: Icon(
                                          events[index].$4,
                                          size: 14,
                                          color: events[index].$5,
                                        ),
                                      ),
                                      if (index < events.length - 1)
                                        Container(
                                          width: 2,
                                          height: 22,
                                          margin: const EdgeInsets.symmetric(
                                            vertical: 3,
                                          ),
                                          color: connectorColor,
                                        ),
                                    ],
                                  ),
                                ),
                                const SizedBox(width: 10),
                                Expanded(
                                  child: Padding(
                                    padding: const EdgeInsets.only(bottom: 14),
                                    child: Column(
                                      crossAxisAlignment:
                                          CrossAxisAlignment.start,
                                      children: [
                                        Text(
                                          events[index].$2,
                                          style: TextStyle(
                                            color: primaryColor,
                                            fontSize: 12,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          events[index].$1 == null
                                              ? 'Time not recorded'
                                              : DateFormat(
                                                  'd MMM yyyy · HH:mm',
                                                ).format(events[index].$1!),
                                          style: TextStyle(
                                            color: accentColor,
                                            fontSize: 10,
                                            fontWeight: FontWeight.w700,
                                          ),
                                        ),
                                        const SizedBox(height: 2),
                                        Text(
                                          events[index].$3,
                                          style: TextStyle(
                                            color: secondaryColor,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ],
                            ),
                        ],
                      ),
                    ),
                  ),
                ),
              );
            },
          ),
      ],
    );
  }

  Widget _buildIssuanceTable() {
    final isDark = Theme.of(context).brightness == Brightness.dark;
    return Card(
      clipBehavior: Clip.antiAlias,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(14),
        side: BorderSide(
          color: isDark
              ? RamadaColors.charcoalBorder
              : RamadaColors.burgundy.withValues(alpha: 0.12),
        ),
      ),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final compact = constraints.maxWidth < 1080;
          final horizontalMargin = compact ? 6.0 : 8.0;
          final columnSpacing = compact ? 4.0 : 7.0;
          final availableColumnWidth = (constraints.maxWidth -
                  horizontalMargin * 2 -
                  columnSpacing * 10 -
                  24)
              .clamp(0.0, double.infinity);
          const columnWeights = [
            0.040,
            0.098,
            0.078,
            0.088,
            0.053,
            0.053,
            0.103,
            0.098,
            0.088,
            0.107,
            0.194,
          ];
          final columnWidths = columnWeights
              .map((weight) => availableColumnWidth * weight)
              .toList(growable: false);

          Widget heading(int column, String label) => SizedBox(
                width: columnWidths[column],
                child: Text(
                  label,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  softWrap: true,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              );

          Widget cellText(
            int column,
            String value, {
            TextStyle? style,
            int maxLines = 2,
          }) =>
              SizedBox(
                width: columnWidths[column],
                child: Text(
                  value,
                  maxLines: maxLines,
                  overflow: TextOverflow.ellipsis,
                  softWrap: true,
                  style: style,
                ),
              );

          return SingleChildScrollView(
            scrollDirection: Axis.horizontal,
            child: DataTable(
              headingRowHeight: compact ? 52 : 48,
              dataRowMinHeight: compact ? 56 : 52,
              dataRowMaxHeight: compact ? 76 : 64,
              horizontalMargin: horizontalMargin,
              columnSpacing: columnSpacing,
              dividerThickness: 0.6,
              dataRowColor: WidgetStateProperty.resolveWith((states) =>
                  states.contains(WidgetState.hovered)
                      ? (isDark
                          ? RamadaColors.charcoalRaised.withValues(alpha: 0.72)
                          : RamadaColors.goldContainer)
                      : null),
              headingRowColor: WidgetStateProperty.all(
                isDark
                    ? RamadaColors.charcoalRaised
                    : RamadaColors.burgundy.withValues(alpha: 0.08),
              ),
              columns: [
                DataColumn(label: heading(0, 'S.No')),
                DataColumn(label: heading(1, 'Issued Time')),
                DataColumn(label: heading(2, 'Staff')),
                DataColumn(label: heading(3, 'Room / Access')),
                DataColumn(label: heading(4, 'Qty Issue')),
                DataColumn(label: heading(5, 'Qty Ret')),
                DataColumn(label: heading(6, 'Status')),
                DataColumn(label: heading(7, 'Returned Time')),
                DataColumn(label: heading(8, 'Key Received By')),
                DataColumn(label: heading(9, 'Remarks')),
                DataColumn(label: heading(10, 'Actions')),
              ],
              rows: filteredList.asMap().entries.map((entry) {
                final item = entry.value;
                final rowNumber = entry.key + 1;
                final hasScheduledCheckout =
                    item.isPending && item.checkOutDate != null;
                final parsedCheckoutDate = item.checkOutDate == null
                    ? null
                    : DateTime.tryParse(item.checkOutDate!) ??
                        DateFormat('dd-MMM-yyyy').tryParse(item.checkOutDate!);
                final checkoutLabel = parsedCheckoutDate == null
                    ? item.checkOutDate
                    : DateFormat('d MMM yyyy').format(parsedCheckoutDate);
                final isLongStay = item.isPending &&
                    parsedCheckoutDate != null &&
                    DateUtils.dateOnly(parsedCheckoutDate)
                        .isBefore(DateUtils.dateOnly(DateTime.now()));
                final keyStatus = item.isMissing
                    ? KeyStatus.missing
                    : item.isFullyReturned
                        ? KeyStatus.returned
                        : isLongStay
                            ? KeyStatus.longStay
                            : KeyStatus.issued;

                return DataRow(
                  cells: [
                    DataCell(Text('$rowNumber')),
                    DataCell(cellText(1, item.issuedDateTime)),
                    DataCell(cellText(2, item.issuingStaff)),
                    DataCell(
                      cellText(
                        3,
                        item.roomOrAccess,
                        style: TextStyle(
                          fontWeight: FontWeight.bold,
                          color: isDark
                              ? RamadaColors.goldLight
                              : RamadaColors.burgundy,
                        ),
                      ),
                    ),
                    DataCell(cellText(4, '${item.qtyIssued} pcs', maxLines: 1)),
                    DataCell(
                        cellText(5, '${item.qtyReturned} pcs', maxLines: 1)),
                    DataCell(
                      SizedBox(
                        width: columnWidths[6],
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            KeyStatusBadge(
                              status: keyStatus,
                              isDark: isDark,
                            ),
                            if (hasScheduledCheckout)
                              Text(
                                'Check-out $checkoutLabel',
                                maxLines: 2,
                                overflow: TextOverflow.ellipsis,
                                style: TextStyle(
                                  fontSize: 9,
                                  color: isDark
                                      ? RamadaColors.charcoalMuted
                                      : const Color(0xFF526174),
                                ),
                              ),
                          ],
                        ),
                      ),
                    ),
                    DataCell(cellText(7, item.returnedDateTime ?? '—')),
                    DataCell(cellText(8, item.keyReceivedBy ?? '—')),
                    DataCell(
                        cellText(9, item.remarks.isEmpty ? '—' : item.remarks)),
                    DataCell(
                      SizedBox(
                        width: columnWidths[10],
                        child: Wrap(
                          spacing: compact ? 0 : 2,
                          alignment: WrapAlignment.start,
                          crossAxisAlignment: WrapCrossAlignment.center,
                          children: [
                            IconButton(
                              tooltip: widget.session.user.isAdmin
                                  ? 'Edit log'
                                  : 'Correct log (audited)',
                              icon: const Icon(Icons.edit_outlined, size: 18),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                  width: 34, height: 34),
                              padding: EdgeInsets.zero,
                              onPressed: () => _openEditDialog(item),
                            ),
                            if (item.isPending)
                              compact
                                  ? IconButton(
                                      tooltip: 'Return key',
                                      icon: const Icon(
                                        Icons.keyboard_return_rounded,
                                        size: 18,
                                      ),
                                      visualDensity: VisualDensity.compact,
                                      constraints:
                                          const BoxConstraints.tightFor(
                                              width: 34, height: 34),
                                      padding: EdgeInsets.zero,
                                      onPressed: () => _openReturnDialog(item),
                                    )
                                  : ElevatedButton(
                                      style: ElevatedButton.styleFrom(
                                        backgroundColor: isDark
                                            ? RamadaColors.success
                                            : RamadaColors.successText,
                                        foregroundColor: Colors.white,
                                        padding: const EdgeInsets.symmetric(
                                            horizontal: 8),
                                      ),
                                      onPressed: () => _openReturnDialog(item),
                                      child: const Text(
                                        'Return',
                                        style: TextStyle(fontSize: 11),
                                      ),
                                    ),
                            IconButton(
                              tooltip: widget.session.user.isAdmin
                                  ? 'Delete log'
                                  : 'Delete log (audited)',
                              icon: const Icon(Icons.delete_outline, size: 18),
                              visualDensity: VisualDensity.compact,
                              constraints: const BoxConstraints.tightFor(
                                  width: 34, height: 34),
                              padding: EdgeInsets.zero,
                              onPressed: () => _confirmDeleteLog(item),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ],
                );
              }).toList(),
            ),
          );
        },
      ),
    );
  }
}

class AddIssuanceDialog extends StatefulWidget {
  final Future<void> Function(
    String room,
    String guest,
    int qty,
    String cat,
    String remarks,
    String staff,
    String? checkOutDate,
  ) onAdd;
  final String initialStaffName;
  final int availableQuantity;
  final List<StaffRosterMember> staffRoster;

  const AddIssuanceDialog({
    super.key,
    required this.onAdd,
    required this.initialStaffName,
    required this.availableQuantity,
    required this.staffRoster,
  });

  @override
  State<AddIssuanceDialog> createState() => _AddIssuanceDialogState();
}

class AdminChangePasswordDialog extends StatefulWidget {
  final ApiService apiService;
  final String accessToken;

  const AdminChangePasswordDialog({
    super.key,
    required this.apiService,
    required this.accessToken,
  });

  @override
  State<AdminChangePasswordDialog> createState() =>
      _AdminChangePasswordDialogState();
}

class AdminInventoryLimitDialog extends StatefulWidget {
  final int currentInventory;
  final int minimumInventory;

  const AdminInventoryLimitDialog({
    super.key,
    required this.currentInventory,
    required this.minimumInventory,
  });

  @override
  State<AdminInventoryLimitDialog> createState() =>
      _AdminInventoryLimitDialogState();
}

class AdminStaffRosterDialog extends StatefulWidget {
  final ApiService apiService;
  final String accessToken;
  final bool readOnly;

  const AdminStaffRosterDialog({
    super.key,
    required this.apiService,
    required this.accessToken,
    this.readOnly = false,
  });

  @override
  State<AdminStaffRosterDialog> createState() => _AdminStaffRosterDialogState();
}

class _AdminStaffRosterDialogState extends State<AdminStaffRosterDialog> {
  final _nameController = TextEditingController();
  final _hoursController = TextEditingController();
  List<StaffRosterMember> _members = [];
  bool _isLoading = true;
  bool _isSaving = false;
  String? _errorMessage;

  @override
  void initState() {
    super.initState();
    _loadRoster();
  }

  @override
  void dispose() {
    _nameController.dispose();
    _hoursController.dispose();
    super.dispose();
  }

  Future<void> _loadRoster() async {
    setState(() {
      _isLoading = true;
      _errorMessage = null;
    });
    try {
      final members = await widget.apiService.getStaffRoster(
        token: widget.accessToken,
        includeInactive: !widget.readOnly,
      );
      if (mounted) setState(() => _members = members);
    } catch (error, stackTrace) {
      debugPrint('Failed to load staff roster: $error\n$stackTrace');
      if (mounted) {
        setState(() => _errorMessage = _staffErrorMessage(error));
      }
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  String _staffErrorMessage(Object error) => error is ApiException
      ? error.message
      : 'Staff roster could not be saved. Check the server and try again.';

  Future<void> _addMember() async {
    final name = _nameController.text.trim();
    final hours = _hoursController.text.trim();
    if (name.isEmpty || hours.isEmpty) {
      setState(() => _errorMessage = 'Enter a staff name and shift hours.');
      return;
    }
    setState(() {
      _isSaving = true;
      _errorMessage = null;
    });
    try {
      final member = await widget.apiService.addStaffRosterMember(
        name: name,
        hours: hours,
        token: widget.accessToken,
      );
      if (!mounted) return;
      setState(() {
        _members = [
          ..._members,
          member
        ]..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));
        _nameController.clear();
        _hoursController.clear();
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to add staff member: $error\n$stackTrace');
      if (mounted) setState(() => _errorMessage = _staffErrorMessage(error));
    } finally {
      if (mounted) setState(() => _isSaving = false);
    }
  }

  Future<void> _editMember(StaffRosterMember member) async {
    final nameController = TextEditingController(text: member.name);
    final hoursController = TextEditingController(text: member.hours);
    try {
      final values = await showDialog<(String, String)>(
        context: context,
        builder: (context) => AlertDialog(
          title: Text('Edit ${member.name}'),
          content: SizedBox(
            width: 360,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: nameController,
                  decoration: const InputDecoration(labelText: 'Staff name'),
                ),
                TextField(
                  controller: hoursController,
                  decoration: const InputDecoration(
                    labelText: 'Shift hours',
                    hintText: '08:00 - 17:00',
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(
                context,
                (nameController.text.trim(), hoursController.text.trim()),
              ),
              child: const Text('Save'),
            ),
          ],
        ),
      );
      if (values == null || values.$1.isEmpty || values.$2.isEmpty) return;
      final updated = await widget.apiService.updateStaffRosterMember(
        member: member,
        name: values.$1,
        hours: values.$2,
        isActive: member.isActive,
        token: widget.accessToken,
      );
      if (mounted) {
        setState(() {
          _members = _members
              .map((current) => current.id == updated.id ? updated : current)
              .toList()
            ..sort(
              (a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()),
            );
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to edit staff member: $error\n$stackTrace');
      if (mounted) setState(() => _errorMessage = _staffErrorMessage(error));
    } finally {
      nameController.dispose();
      hoursController.dispose();
    }
  }

  Future<void> _setMemberActive(
    StaffRosterMember member,
    bool isActive,
  ) async {
    try {
      final updated = await widget.apiService.updateStaffRosterMember(
        member: member,
        name: member.name,
        hours: member.hours,
        isActive: isActive,
        token: widget.accessToken,
      );
      if (mounted) {
        setState(() {
          _members = _members
              .map((current) => current.id == updated.id ? updated : current)
              .toList();
        });
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to update staff status: $error\n$stackTrace');
      if (mounted) setState(() => _errorMessage = _staffErrorMessage(error));
    }
  }

  Future<void> _removeMember(StaffRosterMember member) async {
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('Remove staff member?'),
        content: Text(
          'Remove ${member.name} from the active staff roster? Historical key logs will remain unchanged.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (confirmed != true) return;
    try {
      await widget.apiService.deleteStaffRosterMember(
        staffId: member.id,
        token: widget.accessToken,
      );
      if (mounted) {
        setState(() => _members.removeWhere((item) => item.id == member.id));
      }
    } catch (error, stackTrace) {
      debugPrint('Failed to remove staff member: $error\n$stackTrace');
      if (mounted) setState(() => _errorMessage = _staffErrorMessage(error));
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: Text(widget.readOnly ? 'Staff Roster' : 'Manage Staff Roster'),
        content: SizedBox(
          width: 520,
          child: _isLoading
              ? const Center(
                  child: Padding(
                    padding: EdgeInsets.all(24),
                    child: CircularProgressIndicator(),
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    if (!widget.readOnly) ...[
                      TextField(
                        key: const ValueKey('roster:add-name'),
                        controller: _nameController,
                        decoration: const InputDecoration(
                          labelText: 'New staff name',
                        ),
                      ),
                      const SizedBox(height: 8),
                      Row(
                        children: [
                          Expanded(
                            child: TextField(
                              key: const ValueKey('roster:add-hours'),
                              controller: _hoursController,
                              decoration: const InputDecoration(
                                labelText: 'Shift hours',
                                hintText: '08:00 - 17:00',
                              ),
                            ),
                          ),
                          const SizedBox(width: 8),
                          FilledButton.icon(
                            onPressed: _isSaving ? null : _addMember,
                            icon: const Icon(Icons.person_add_alt_1),
                            label: const Text('Add'),
                          ),
                        ],
                      ),
                    ],
                    if (_errorMessage != null)
                      Padding(
                        padding: const EdgeInsets.only(top: 8),
                        child: Text(
                          _errorMessage!,
                          style: const TextStyle(color: RamadaColors.danger),
                        ),
                      ),
                    const SizedBox(height: 12),
                    Flexible(
                      child: _members.isEmpty
                          ? const Center(child: Text('No roster members yet.'))
                          : ListView.separated(
                              shrinkWrap: true,
                              itemCount: _members.length,
                              separatorBuilder: (_, __) =>
                                  const Divider(height: 1),
                              itemBuilder: (context, index) {
                                final member = _members[index];
                                return ListTile(
                                  contentPadding: EdgeInsets.zero,
                                  title: Text(member.name),
                                  subtitle: Text(
                                    '${member.hours} · ${member.isActive ? 'Active' : 'Inactive'}',
                                  ),
                                  leading: widget.readOnly
                                      ? Icon(
                                          member.isActive
                                              ? Icons.check_circle_outline
                                              : Icons.pause_circle_outline,
                                          color: member.isActive
                                              ? RamadaColors.success
                                              : Colors.blueGrey,
                                        )
                                      : Switch(
                                          value: member.isActive,
                                          onChanged: (value) =>
                                              _setMemberActive(member, value),
                                        ),
                                  trailing: widget.readOnly
                                      ? null
                                      : Wrap(
                                          children: [
                                            IconButton(
                                              tooltip: 'Edit staff member',
                                              onPressed: () =>
                                                  _editMember(member),
                                              icon: const Icon(
                                                  Icons.edit_outlined),
                                            ),
                                            IconButton(
                                              tooltip: 'Remove staff member',
                                              onPressed: () =>
                                                  _removeMember(member),
                                              icon: const Icon(
                                                Icons.delete_outline,
                                                color: RamadaColors.danger,
                                              ),
                                            ),
                                          ],
                                        ),
                                );
                              },
                            ),
                    ),
                  ],
                ),
        ),
        actions: [
          TextButton(
            onPressed: _isLoading ? null : _loadRoster,
            child: const Text('Refresh'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Close'),
          ),
        ],
      );
}

class _AdminInventoryLimitDialogState extends State<AdminInventoryLimitDialog> {
  final _formKey = GlobalKey<FormState>();
  late final TextEditingController _inventoryController;

  @override
  void initState() {
    super.initState();
    _inventoryController = TextEditingController(
      text: widget.currentInventory.toString(),
    );
  }

  @override
  void dispose() {
    _inventoryController.dispose();
    super.dispose();
  }

  void _save() {
    if (!_formKey.currentState!.validate()) return;
    Navigator.pop(context, int.parse(_inventoryController.text));
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Manage key stock'),
        content: SizedBox(
          width: 360,
          child: Form(
            key: _formKey,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  'Only Admin can update the hotel key inventory. At least ${widget.minimumInventory} keys are currently checked out.',
                ),
                const SizedBox(height: 12),
                TextFormField(
                  key: const ValueKey('inventory-limit-field'),
                  controller: _inventoryController,
                  autofocus: true,
                  keyboardType: TextInputType.number,
                  inputFormatters: [
                    FilteringTextInputFormatter.digitsOnly,
                    LengthLimitingTextInputFormatter(7),
                  ],
                  decoration: const InputDecoration(
                    labelText: 'Total key stock',
                    suffixText: 'keys',
                    border: OutlineInputBorder(),
                  ),
                  validator: (value) {
                    final inventory = int.tryParse(value ?? '');
                    if (inventory == null) {
                      return 'Enter a valid whole number.';
                    }
                    if (inventory < widget.minimumInventory) {
                      return 'At least ${widget.minimumInventory} keys are checked out.';
                    }
                    return null;
                  },
                  onFieldSubmitted: (_) => _save(),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _save,
            child: const Text('Save stock limit'),
          ),
        ],
      );
}

class _AdminChangePasswordDialogState extends State<AdminChangePasswordDialog> {
  final _formKey = GlobalKey<FormState>();
  final _currentPasswordController = TextEditingController();
  final _newPasswordController = TextEditingController();
  final _confirmPasswordController = TextEditingController();
  bool _isSubmitting = false;
  String? _errorMessage;

  @override
  void dispose() {
    _currentPasswordController.dispose();
    _newPasswordController.dispose();
    _confirmPasswordController.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    if (!_formKey.currentState!.validate()) return;
    setState(() {
      _isSubmitting = true;
      _errorMessage = null;
    });
    try {
      await widget.apiService.changeOwnPassword(
        currentPassword: _currentPasswordController.text,
        newPassword: _newPasswordController.text,
        token: widget.accessToken,
      );
      if (mounted) Navigator.pop(context, true);
    } catch (error, stackTrace) {
      debugPrint('Failed to change admin password: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _isSubmitting = false;
        _errorMessage = error is ApiException
            ? error.message
            : 'Could not update your password. Please try again.';
      });
    }
  }

  @override
  Widget build(BuildContext context) => AlertDialog(
        title: const Text('Change your password'),
        content: SizedBox(
          width: 400,
          child: Form(
            key: _formKey,
            child: SingleChildScrollView(
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  TextFormField(
                    key: const ValueKey('change-password:current'),
                    controller: _currentPasswordController,
                    obscureText: true,
                    enabled: !_isSubmitting,
                    decoration: const InputDecoration(
                      labelText: 'Current password',
                    ),
                    validator: (value) => (value ?? '').isEmpty
                        ? 'Enter your current password.'
                        : null,
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    key: const ValueKey('change-password:new'),
                    controller: _newPasswordController,
                    obscureText: true,
                    enabled: !_isSubmitting,
                    decoration: const InputDecoration(
                      labelText: 'New password',
                      helperText: 'Use 8 to 128 characters.',
                    ),
                    validator: (value) {
                      final password = value ?? '';
                      if (password.length < 8) {
                        return 'Use at least 8 characters.';
                      }
                      if (password.length > 128) {
                        return 'Password must be 128 characters or fewer.';
                      }
                      if (password == _currentPasswordController.text) {
                        return 'Choose a password different from the current one.';
                      }
                      return null;
                    },
                  ),
                  const SizedBox(height: 8),
                  TextFormField(
                    key: const ValueKey('change-password:confirm'),
                    controller: _confirmPasswordController,
                    obscureText: true,
                    enabled: !_isSubmitting,
                    decoration: const InputDecoration(
                      labelText: 'Confirm new password',
                    ),
                    validator: (value) => value != _newPasswordController.text
                        ? 'Passwords do not match.'
                        : null,
                  ),
                  if (_errorMessage != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 12),
                      child: Text(
                        _errorMessage!,
                        style: const TextStyle(color: RamadaColors.danger),
                      ),
                    ),
                ],
              ),
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed:
                _isSubmitting ? null : () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: _isSubmitting ? null : _submit,
            child: _isSubmitting
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Text('Change password'),
          ),
        ],
      );
}

class AdminPasswordResetRequestsDialog extends StatefulWidget {
  final ApiService apiService;
  final String accessToken;

  const AdminPasswordResetRequestsDialog({
    super.key,
    required this.apiService,
    required this.accessToken,
  });

  @override
  State<AdminPasswordResetRequestsDialog> createState() =>
      _AdminPasswordResetRequestsDialogState();
}

class _AdminPasswordResetRequestsDialogState
    extends State<AdminPasswordResetRequestsDialog> {
  List<PasswordResetRequestItem> _requests = [];
  bool _isLoading = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _loadRequests();
  }

  Future<void> _loadRequests() async {
    try {
      final requests = await widget.apiService.getPasswordResetRequests(
        token: widget.accessToken,
      );
      if (!mounted) return;
      setState(() {
        _requests = requests;
        _error = null;
        _isLoading = false;
      });
    } catch (error, stackTrace) {
      debugPrint('Failed to load password reset requests: $error\n$stackTrace');
      if (!mounted) return;
      setState(() {
        _error = 'Password reset requests could not be loaded.';
        _isLoading = false;
      });
    }
  }

  Future<String?> _askForNewPassword() async {
    var passwordValue = '';
    var confirmValue = '';
    String? error;
    final password = await showDialog<String>(
      context: context,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Set new password'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  obscureText: true,
                  onChanged: (value) => passwordValue = value,
                  decoration: const InputDecoration(
                    labelText: 'New password',
                    helperText: 'Use at least 8 characters.',
                  ),
                ),
                const SizedBox(height: 8),
                TextField(
                  obscureText: true,
                  onChanged: (value) => confirmValue = value,
                  decoration: const InputDecoration(
                    labelText: 'Confirm password',
                  ),
                ),
                if (error != null)
                  Padding(
                    padding: const EdgeInsets.only(top: 8),
                    child: Text(
                      error!,
                      style: const TextStyle(color: RamadaColors.danger),
                    ),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                if (passwordValue.length < 8) {
                  setDialogState(() => error = 'Use at least 8 characters.');
                } else if (passwordValue != confirmValue) {
                  setDialogState(() => error = 'Passwords do not match.');
                } else {
                  Navigator.pop(dialogContext, passwordValue);
                }
              },
              child: const Text('Update'),
            ),
          ],
        ),
      ),
    );
    return password;
  }

  Future<void> _resetPassword(PasswordResetRequestItem request) async {
    final userId = request.userId;
    if (userId == null) return;
    final password = await _askForNewPassword();
    if (password == null) return;
    try {
      await widget.apiService.resetReceptionPassword(
        userId: userId,
        password: password,
        token: widget.accessToken,
      );
      await _loadRequests();
    } catch (error, stackTrace) {
      debugPrint('Failed to reset reception password: $error\n$stackTrace');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Password reset could not be saved.')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Password reset requests'),
      content: SizedBox(
        width: 440,
        child: _isLoading
            ? const Center(
                child: Padding(
                  padding: EdgeInsets.all(24),
                  child: CircularProgressIndicator(),
                ),
              )
            : _error != null
                ? Text(_error!)
                : _requests.isEmpty
                    ? const Text('No pending password reset requests.')
                    : ListView.separated(
                        shrinkWrap: true,
                        itemCount: _requests.length,
                        separatorBuilder: (context, index) =>
                            const Divider(height: 1),
                        itemBuilder: (context, index) {
                          final request = _requests[index];
                          return ListTile(
                            contentPadding: EdgeInsets.zero,
                            title: Text(request.username),
                            subtitle: Text(
                              'Requested ${DateFormat('dd MMM, HH:mm').format(request.createdAt.toLocal())}',
                            ),
                            trailing: IconButton(
                              tooltip: 'Reset password',
                              onPressed: request.userId == null
                                  ? null
                                  : () => _resetPassword(request),
                              icon: const Icon(Icons.lock_reset),
                            ),
                          );
                        },
                      ),
      ),
      actions: [
        TextButton(
          onPressed: _isLoading ? null : _loadRequests,
          child: const Text('Refresh'),
        ),
        FilledButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Close'),
        ),
      ],
    );
  }
}

class _AddIssuanceDialogState extends State<AddIssuanceDialog> {
  final _formKey = GlobalKey<FormState>();
  String room = "";
  String guest = "";
  int qty = 1;
  String category = "Guest Key Card";
  String remarks = "";
  String? staffName;
  DateTime? checkOutDate;
  bool _isSubmitting = false;

  @override
  void initState() {
    super.initState();
    staffName = widget.staffRoster.any(
      (staff) => staff.name == widget.initialStaffName,
    )
        ? widget.initialStaffName
        : null;
  }

  Future<void> _selectCheckOutDate() async {
    final today = DateUtils.dateOnly(DateTime.now());
    final lastDate = DateTime(today.year + 10, today.month, today.day);
    final initialDate = checkOutDate ?? today.add(const Duration(days: 1));
    final selectedDate = await showDatePicker(
      context: context,
      initialDate: initialDate.isBefore(today) ? today : initialDate,
      firstDate: today,
      lastDate: lastDate,
    );
    if (selectedDate != null && mounted) {
      setState(() => checkOutDate = DateUtils.dateOnly(selectedDate));
    }
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Issue New Key / Card',
          style: TextStyle(
              color: RamadaColors.burgundy, fontWeight: FontWeight.bold)),
      content: SingleChildScrollView(
        child: Form(
          key: _formKey,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextFormField(
                decoration: const InputDecoration(
                  labelText: 'Room No / Access *',
                  hintText: 'e.g. Room 405',
                ),
                onChanged: (value) => setState(() => room = value),
                validator: (value) => (value ?? '').trim().isEmpty
                    ? 'Enter a room or access point.'
                    : null,
              ),
              TextFormField(
                decoration:
                    const InputDecoration(labelText: 'Guest / Holder Name'),
                onChanged: (value) => guest = value,
              ),
              const SizedBox(height: 8),
              InputDecorator(
                decoration: const InputDecoration(
                  labelText: 'Expected check-out date (optional)',
                  suffixIcon: Icon(Icons.calendar_today_outlined),
                ),
                child: Row(
                  children: [
                    Expanded(
                      child: Text(
                        checkOutDate == null
                            ? 'No check-out date'
                            : DateFormat('d MMM yyyy').format(checkOutDate!),
                      ),
                    ),
                    TextButton(
                      key: const ValueKey('issue:check-out-date'),
                      onPressed: _selectCheckOutDate,
                      child: Text(checkOutDate == null ? 'Set date' : 'Change'),
                    ),
                    if (checkOutDate != null)
                      IconButton(
                        tooltip: 'Clear check-out date',
                        onPressed: () => setState(() => checkOutDate = null),
                        icon: const Icon(Icons.clear),
                      ),
                  ],
                ),
              ),
              Padding(
                padding: const EdgeInsets.only(top: 6),
                child: Text(
                  'Keys stay active through the check-out date. Without one, unreturned keys are marked missing after 24 hours.',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
              DropdownButtonFormField<String>(
                key: const ValueKey('issue:staff-name'),
                decoration: const InputDecoration(
                  labelText: 'Staff Name *',
                ),
                initialValue: staffName,
                items: widget.staffRoster
                    .map(
                      (staff) => DropdownMenuItem(
                        value: staff.name,
                        child: Text('${staff.name} (${staff.hours})'),
                      ),
                    )
                    .toList(),
                onChanged: (value) => setState(() => staffName = value),
                validator: (value) =>
                    value == null ? 'Select a staff member.' : null,
              ),
              const SizedBox(height: 12),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text('Qty Issued:'),
                  Row(
                    children: [
                      IconButton(
                          onPressed:
                              qty > 1 ? () => setState(() => qty--) : null,
                          icon: const Icon(Icons.remove)),
                      Text('$qty',
                          style: const TextStyle(
                              fontWeight: FontWeight.bold, fontSize: 16)),
                      IconButton(
                          onPressed: qty < widget.availableQuantity
                              ? () => setState(() => qty++)
                              : null,
                          icon: const Icon(Icons.add)),
                    ],
                  ),
                ],
              ),
              TextFormField(
                decoration: const InputDecoration(labelText: 'Remarks'),
                onChanged: (value) => remarks = value,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel')),
        ElevatedButton(
          style: ElevatedButton.styleFrom(
              backgroundColor: RamadaColors.burgundy,
              foregroundColor: Colors.white),
          onPressed: _isSubmitting || qty > widget.availableQuantity
              ? null
              : () async {
                  if (!_formKey.currentState!.validate()) return;
                  final selectedStaff = staffName;
                  if (selectedStaff == null) return;
                  final dialogContext = context;
                  setState(() => _isSubmitting = true);
                  try {
                    await widget.onAdd(
                      room.trim(),
                      guest.trim(),
                      qty,
                      category,
                      remarks,
                      selectedStaff,
                      checkOutDate == null
                          ? null
                          : DateFormat('yyyy-MM-dd').format(checkOutDate!),
                    );
                    if (dialogContext.mounted) {
                      Navigator.pop(dialogContext);
                    }
                  } catch (_) {
                    // The dashboard reports API errors; keep the dialog open.
                  } finally {
                    if (mounted) setState(() => _isSubmitting = false);
                  }
                },
          child: _isSubmitting
              ? const SizedBox(
                  width: 18,
                  height: 18,
                  child: CircularProgressIndicator(strokeWidth: 2),
                )
              : const Text('Issue'),
        ),
      ],
    );
  }
}

class StaffCorrectionDialog extends StatefulWidget {
  final KeyIssuanceItem item;

  const StaffCorrectionDialog({
    super.key,
    required this.item,
  });

  @override
  State<StaffCorrectionDialog> createState() => _StaffCorrectionDialogState();
}

class _StaffCorrectionDialogState extends State<StaffCorrectionDialog> {
  late final TextEditingController _roomController;
  late final TextEditingController _guestController;
  late final TextEditingController _staffController;
  late final TextEditingController _issuedQtyController;
  late final TextEditingController _remarksController;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _roomController = TextEditingController(text: item.roomOrAccess);
    _guestController = TextEditingController(text: item.guestOrHolderName);
    _staffController = TextEditingController(text: item.issuingStaff);
    _issuedQtyController =
        TextEditingController(text: item.qtyIssued.toString());
    _remarksController = TextEditingController(text: item.remarks);
  }

  @override
  void dispose() {
    _roomController.dispose();
    _guestController.dispose();
    _staffController.dispose();
    _issuedQtyController.dispose();
    _remarksController.dispose();
    super.dispose();
  }

  void _save() {
    final item = widget.item;
    final qtyIssued = int.tryParse(_issuedQtyController.text);
    if (_roomController.text.trim().isEmpty ||
        _staffController.text.trim().isEmpty ||
        qtyIssued == null ||
        qtyIssued < item.qtyReturned) {
      setState(() {
        _validationError =
            'Enter a room and staff name; issued quantity cannot be below keys already returned.';
      });
      return;
    }

    final correctedItem = KeyIssuanceItem.fromMap(item.toMap())
      ..roomOrAccess = _roomController.text.trim()
      ..guestOrHolderName = _guestController.text.trim()
      ..issuingStaff = _staffController.text.trim()
      ..qtyIssued = qtyIssued
      ..remarks = _remarksController.text.trim();
    Navigator.pop(context, correctedItem);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Correct Key Log'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                'Your correction will be recorded in the audit log.',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              TextField(
                controller: _roomController,
                decoration: const InputDecoration(labelText: 'Room / Access'),
              ),
              TextField(
                controller: _guestController,
                decoration:
                    const InputDecoration(labelText: 'Guest / Holder Name'),
              ),
              TextField(
                controller: _staffController,
                decoration: const InputDecoration(labelText: 'Staff Name'),
              ),
              TextField(
                controller: _issuedQtyController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Qty Issued'),
              ),
              TextField(
                controller: _remarksController,
                decoration: const InputDecoration(labelText: 'Remarks'),
              ),
              if (_validationError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _validationError!,
                    style: const TextStyle(color: RamadaColors.danger),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save Correction'),
        ),
      ],
    );
  }
}

class AdminEditDialog extends StatefulWidget {
  final KeyIssuanceItem item;

  const AdminEditDialog({
    super.key,
    required this.item,
  });

  @override
  State<AdminEditDialog> createState() => _AdminEditDialogState();
}

class _AdminEditDialogState extends State<AdminEditDialog> {
  late final TextEditingController _roomController;
  late final TextEditingController _guestController;
  late final TextEditingController _issuedQtyController;
  late final TextEditingController _returnedQtyController;
  late final TextEditingController _missingQtyController;
  late final TextEditingController _remarksController;
  late final TextEditingController _staffNameController;
  late final TextEditingController _receivedByController;
  late String _status;
  String? _validationError;

  @override
  void initState() {
    super.initState();
    final item = widget.item;
    _roomController = TextEditingController(text: item.roomOrAccess);
    _guestController = TextEditingController(text: item.guestOrHolderName);
    _issuedQtyController =
        TextEditingController(text: item.qtyIssued.toString());
    _returnedQtyController =
        TextEditingController(text: item.qtyReturned.toString());
    _missingQtyController =
        TextEditingController(text: item.missingQty.toString());
    _remarksController = TextEditingController(text: item.remarks);
    _staffNameController = TextEditingController(text: item.issuingStaff);
    _receivedByController =
        TextEditingController(text: item.keyReceivedBy ?? '');
    _status = item.isMissing
        ? 'MISSING'
        : item.isFullyReturned
            ? 'RETURNED'
            : 'PENDING';
  }

  @override
  void dispose() {
    _roomController.dispose();
    _guestController.dispose();
    _issuedQtyController.dispose();
    _returnedQtyController.dispose();
    _missingQtyController.dispose();
    _remarksController.dispose();
    _staffNameController.dispose();
    _receivedByController.dispose();
    super.dispose();
  }

  void _save() {
    final item = widget.item;
    final qtyIssued = int.tryParse(_issuedQtyController.text);
    final qtyReturned = int.tryParse(_returnedQtyController.text);
    final missingQty = int.tryParse(_missingQtyController.text);
    if (_roomController.text.trim().isEmpty ||
        _staffNameController.text.trim().isEmpty ||
        qtyIssued == null ||
        qtyIssued < 1 ||
        qtyReturned == null ||
        qtyReturned < 0 ||
        missingQty == null ||
        missingQty < 0 ||
        qtyReturned > qtyIssued ||
        (_status == 'PENDING' && qtyReturned == qtyIssued) ||
        (_status == 'MISSING' && missingQty > qtyIssued - qtyReturned)) {
      setState(() {
        _validationError =
            'Enter both staff names and check room and quantity values.';
      });
      return;
    }

    final isMissing = _status == 'MISSING';
    final finalReturnedQty = _status == 'RETURNED' ? qtyIssued : qtyReturned;
    final updatedItem = KeyIssuanceItem.fromMap(item.toMap())
      ..roomOrAccess = _roomController.text.trim()
      ..guestOrHolderName = _guestController.text.trim()
      ..qtyIssued = qtyIssued
      ..qtyReturned = finalReturnedQty
      ..isMissing = isMissing
      ..missingQty = isMissing ? missingQty : 0
      ..issuingStaff = _staffNameController.text.trim()
      ..keyReceivedBy = _receivedByController.text.trim().isEmpty
          ? null
          : _receivedByController.text.trim()
      ..remarks = _remarksController.text.trim();
    if (isMissing && updatedItem.missingQty == 0) {
      updatedItem.missingQty = qtyIssued - finalReturnedQty;
    }
    if (_status == 'RETURNED' && updatedItem.returnedDateTime == null) {
      updatedItem.returnedDateTime =
          DateFormat('dd-MMM-yyyy hh:mm a').format(DateTime.now());
    }
    Navigator.pop(context, updatedItem);
  }

  @override
  Widget build(BuildContext context) {
    return AlertDialog(
      title: const Text('Edit Key Log'),
      content: SizedBox(
        width: 440,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: _roomController,
                decoration: const InputDecoration(labelText: 'Room / Access'),
              ),
              TextField(
                controller: _guestController,
                decoration:
                    const InputDecoration(labelText: 'Guest / Holder Name'),
              ),
              TextField(
                controller: _staffNameController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Staff Name *'),
              ),
              TextField(
                controller: _issuedQtyController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Qty Issued'),
              ),
              TextField(
                controller: _returnedQtyController,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(labelText: 'Qty Returned'),
              ),
              DropdownButtonFormField<String>(
                initialValue: _status,
                decoration: const InputDecoration(labelText: 'Status'),
                items: const [
                  DropdownMenuItem(value: 'PENDING', child: Text('PENDING')),
                  DropdownMenuItem(value: 'RETURNED', child: Text('RETURNED')),
                  DropdownMenuItem(
                    value: 'MISSING',
                    child: Text('MISSING / LOST'),
                  ),
                ],
                onChanged: (value) {
                  if (value != null) setState(() => _status = value);
                },
              ),
              if (_status == 'MISSING')
                TextField(
                  controller: _missingQtyController,
                  keyboardType: TextInputType.number,
                  decoration:
                      const InputDecoration(labelText: 'Missing Quantity'),
                ),
              TextField(
                controller: _receivedByController,
                textCapitalization: TextCapitalization.words,
                decoration: const InputDecoration(labelText: 'Key Received By'),
              ),
              TextField(
                controller: _remarksController,
                decoration: const InputDecoration(labelText: 'Remarks'),
                maxLines: 2,
              ),
              if (_validationError != null)
                Padding(
                  padding: const EdgeInsets.only(top: 8),
                  child: Text(
                    _validationError!,
                    style: const TextStyle(color: RamadaColors.danger),
                  ),
                ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('Cancel'),
        ),
        FilledButton(
          onPressed: _save,
          child: const Text('Save Changes'),
        ),
      ],
    );
  }
}
