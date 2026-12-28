import 'dart:async';

import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_messaging/firebase_messaging.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:maharashtra_tyres/services/auth_service.dart';
import 'package:maharashtra_tyres/services/push_token_service.dart';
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
  static const String _notificationsEnabledKey =
      'reminder_notifications_enabled';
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

  Future<bool> isEnabled() async {
    final preferences = await SharedPreferences.getInstance();
    if (preferences.getBool(_notificationsEnabledKey) != true) return false;

    try {
      final settings = await FirebaseMessaging.instance.getNotificationSettings();
      final enabled = _permissionGranted(settings.authorizationStatus);
      if (!enabled) await preferences.setBool(_notificationsEnabledKey, false);
      return enabled;
    } catch (error) {
      debugPrint('Notification permission status could not be read: $error');
      return false;
    }
  }

  Future<bool> setEnabled(bool enabled) async {
    if (!enabled) {
      final preferences = await SharedPreferences.getInstance();
      await preferences.setBool(_notificationsEnabledKey, false);
      return false;
    }

    var permissionGranted = false;
    try {
      final messaging = FirebaseMessaging.instance;
      NotificationSettings settings;
      if (kIsWeb) {
        // Keep the browser request directly inside the user's button action.
        settings = await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
      } else {
        settings = await messaging.getNotificationSettings();
        if (!_permissionGranted(settings.authorizationStatus)) {
          await messaging.requestPermission(
            alert: true,
            badge: true,
            sound: true,
          );
        }
        settings = await messaging.getNotificationSettings();
      }
      permissionGranted = _permissionGranted(settings.authorizationStatus);
    } catch (error) {
      debugPrint('Firebase notification permission request failed: $error');
    }

    final preferences = await SharedPreferences.getInstance();
    await preferences.setBool(_notificationsEnabledKey, permissionGranted);
    return permissionGranted;
  }

  /// Requests permission after a user enables notifications, then registers
  /// this installation's FCM token with the signed-in user's server account.
  Future<bool> requestPermissionAndRegister() async {
    if (!await initialize()) return false;

    try {
      final messaging = FirebaseMessaging.instance;
      var settings = await messaging.getNotificationSettings();
      if (!_permissionGranted(settings.authorizationStatus)) {
        await messaging.requestPermission(
          alert: true,
          badge: true,
          sound: true,
        );
        settings = await messaging.getNotificationSettings();
      }
      if (!_permissionGranted(settings.authorizationStatus)) return false;

      final token = await messaging.getToken();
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
        !await isEnabled() ||
        (await AuthService.getToken()) == null) {
      return false;
    }

    try {
      final messaging = FirebaseMessaging.instance;
      final token = await messaging.getToken();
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
      if (await isEnabled()) {
        unawaited(registerIfEnabled());
        return;
      }
      if (preferences.getBool(_loginPermissionPromptedKey) == true) return;

      // Record the attempt even when declined so a denied permission is not
      // repeatedly requested on every login.
      await preferences.setBool(_loginPermissionPromptedKey, true);
      if (!context.mounted) return;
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
              'Allow notifications to receive Firebase messages from Maharashtra Tyres.',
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
                      enabled = await setEnabled(true);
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
    if (!await isEnabled() || (await AuthService.getToken()) == null) {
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
