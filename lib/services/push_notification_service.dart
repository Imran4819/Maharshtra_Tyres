import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:maharashtra_tyres/services/auth_service.dart';
import 'package:maharashtra_tyres/services/push_token_service.dart';
import 'package:maharashtra_tyres/services/reminder_notification_service.dart';
import 'package:maharashtra_tyres/widgets/app_navigation.dart';
import 'package:shared_preferences/shared_preferences.dart';

class PushNotificationService {
  PushNotificationService._();

  static final PushNotificationService instance = PushNotificationService._();

  StreamSubscription<String>? _tokenRefreshSubscription;
  StreamSubscription<RemoteMessage>? _messageSubscription;
  StreamSubscription<RemoteMessage>? _messageOpenedSubscription;
  Future<bool>? _initializing;
  Map<String, dynamic>? _initialMessageData;
  bool _initialized = false;
  static const String _loginPermissionPromptedKey =
      'notification_login_permission_prompted';

  Future<bool> initialize() async {
    if (_initialized) return true;
    final activeInitialization = _initializing;
    if (activeInitialization != null) return activeInitialization;

    final initialization = _initialize();
    _initializing = initialization;
    final initialized = await initialization;
    _initializing = null;
    return initialized;
  }

  Future<bool> _initialize() async {
    try {
      if (Firebase.apps.isEmpty) await Firebase.initializeApp();
      final messaging = FirebaseMessaging.instance;
      _tokenRefreshSubscription = messaging.onTokenRefresh.listen(
        _registerRefreshedToken,
        onError: (Object error) {
          debugPrint('FCM token refresh failed: $error');
        },
      );
      _messageSubscription = FirebaseMessaging.onMessage.listen(
        _showForegroundMessage,
      );
      _messageOpenedSubscription = FirebaseMessaging.onMessageOpenedApp.listen(
        _openFromMessage,
      );
      final initialMessage = await messaging.getInitialMessage();
      _initialMessageData = initialMessage?.data;
      _initialized = true;
      await registerIfEnabled();
      return true;
    } catch (error) {
      debugPrint('Push notifications could not initialize: $error');
      return false;
    }
  }

  /// Requests permission after a user enables notifications, then registers
  /// this installation's FCM token with the signed-in user's server account.
  Future<bool> requestPermissionAndRegister() async {
    if (!await initialize()) return false;

    try {
      final settings = await FirebaseMessaging.instance.requestPermission(
        alert: true,
        badge: true,
        sound: true,
      );
      if (!_permissionGranted(settings.authorizationStatus)) return false;

      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.isEmpty) return false;
      await PushTokenService.registerToken(token);
      return true;
    } catch (error) {
      debugPrint('Push notification permission or registration failed: $error');
      return false;
    }
  }

  /// Re-registers an existing, permitted installation after login or app
  /// startup. It does not trigger a permission prompt.
  Future<bool> registerIfEnabled() async {
    if (!_initialized ||
        !await ReminderNotificationService.instance.isEnabled() ||
        (await AuthService.getToken()) == null) {
      return false;
    }

    try {
      final settings = await FirebaseMessaging.instance
          .getNotificationSettings();
      if (!_permissionGranted(settings.authorizationStatus)) return false;
      final token = await FirebaseMessaging.instance.getToken();
      if (token == null || token.isEmpty) return false;
      await PushTokenService.registerToken(token);
      return true;
    } catch (error) {
      debugPrint('Push token registration failed: $error');
      return false;
    }
  }

  /// Prompts once after a successful login if notifications have not been
  /// enabled yet. Declining does not prevent login; the user can enable them
  /// later from Settings.
  Future<void> requestPermissionAfterLogin({
    required BuildContext context,
  }) async {
    try {
      final preferences = await SharedPreferences.getInstance();
      if (await ReminderNotificationService.instance.isEnabled()) {
        unawaited(registerIfEnabled());
        return;
      }
      if (preferences.getBool(_loginPermissionPromptedKey) == true) return;

      // Record the attempt even when declined so a denied permission is not
      // repeatedly requested on every login.
      await preferences.setBool(_loginPermissionPromptedKey, true);
      final enabled = await _askForNotificationPermission(context);
      if (enabled) unawaited(requestPermissionAndRegister());
    } catch (error) {
      // A notification setup problem must not block a successful login.
      debugPrint('Notification permission prompt after login failed: $error');
    }
  }

  Future<bool> _askForNotificationPermission(BuildContext context) async {
    if (!context.mounted) return false;
    final result = await showModalBottomSheet<bool>(
      context: context,
      useSafeArea: true,
      showDragHandle: true,
      builder: (sheetContext) => Padding(
        padding: const EdgeInsets.fromLTRB(24, 8, 24, 24),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enable notifications?',
              style: Theme.of(sheetContext).textTheme.titleLarge,
            ),
            const SizedBox(height: 8),
            Text(
              'Allow notifications to receive reminders and important updates.',
              style: Theme.of(sheetContext).textTheme.bodyMedium,
            ),
            const SizedBox(height: 20),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                  onPressed: () => Navigator.of(sheetContext).pop(false),
                  child: const Text('Not now'),
                ),
                const SizedBox(width: 8),
                FilledButton(
                  onPressed: () async {
                    // Start the platform permission request from this click.
                    var enabled = false;
                    try {
                      enabled = await ReminderNotificationService.instance
                          .setEnabled(true);
                    } catch (error) {
                      debugPrint('Notification permission request failed: $error');
                    }
                    if (sheetContext.mounted) {
                      Navigator.of(sheetContext).pop(enabled);
                    }
                  },
                  child: const Text('Enable'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
    return result == true;
  }

  Future<void> _registerRefreshedToken(String token) async {
    if (!await ReminderNotificationService.instance.isEnabled() ||
        (await AuthService.getToken()) == null) {
      return;
    }

    try {
      await PushTokenService.registerToken(token);
    } catch (error) {
      debugPrint('Refreshed push token could not be registered: $error');
    }
  }

  Future<void> disablePushToken() async {
    if (!_initialized) return;
    try {
      await FirebaseMessaging.instance.deleteToken();
    } catch (error) {
      debugPrint('Push token could not be disabled on this device: $error');
    }
  }

  String? takeInitialMessageRoute() {
    final data = _initialMessageData;
    _initialMessageData = null;
    return data == null ? null : _routeFor(data);
  }

  void _showForegroundMessage(RemoteMessage message) {
    final context = appNavigatorKey.currentContext;
    if (context == null) return;

    final title =
        message.notification?.title ??
        message.data['title']?.toString() ??
        'Maharashtra Tyres';
    final body =
        message.notification?.body ??
        message.data['body']?.toString() ??
        'You have a new notification.';
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text('$title: $body'),
        action: SnackBarAction(
          label: 'Open',
          onPressed: () => _openFromMessage(message),
        ),
      ),
    );
  }

  void _openFromMessage(RemoteMessage message) {
    final route = _routeFor(message.data);
    appNavigatorKey.currentState?.pushNamed(route);
  }

  String _routeFor(Map<String, dynamic> data) {
    const routes = {
      '/dashboard',
      '/bills',
      '/customers',
      '/inventory',
      '/invoices',
      '/reminders',
      '/sales',
      '/settings',
    };
    final requestedRoute = data['route']?.toString();
    return routes.contains(requestedRoute) ? requestedRoute! : '/dashboard';
  }

  bool _permissionGranted(AuthorizationStatus status) =>
      status == AuthorizationStatus.authorized ||
      status == AuthorizationStatus.provisional;

  Future<void> dispose() async {
    await _tokenRefreshSubscription?.cancel();
    await _messageSubscription?.cancel();
    await _messageOpenedSubscription?.cancel();
    _tokenRefreshSubscription = null;
    _messageSubscription = null;
    _messageOpenedSubscription = null;
  }
}
