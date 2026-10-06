import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:maharashtra_tyres/services/auth_service.dart';

class NotificationService {
  NotificationService._();

  static const String _sendUrl =
      'https://business-management-ji66.onrender.com/notifications/send';

  static Future<void> sendTestNotification() async {
    final authToken = await AuthService.getToken();
    if (authToken == null || authToken.isEmpty) {
      throw Exception('Sign in before sending a notification.');
    }

    final clientId = await AuthService.getClientId();
    if (clientId == null || clientId.isEmpty) {
      throw Exception('Your account is missing a client ID.');
    }

    final response = await http
        .post(
          Uri.parse(_sendUrl),
          headers: {
            'Authorization': 'Bearer $authToken',
            'Content-Type': 'application/json',
            'Accept': 'application/json',
          },
          body: jsonEncode({
            'client_id': clientId,
            'title': 'Reminder test',
            'body': 'Testing notifications from the API',
          }),
        )
        .timeout(const Duration(seconds: 30));

    if (response.statusCode < 200 || response.statusCode >= 300) {
      var message = 'Notification request failed (${response.statusCode}).';
      try {
        final decoded = jsonDecode(response.body);
        if (decoded is Map && decoded['message'] != null) {
          message = decoded['message'].toString();
        }
      } catch (_) {}
      throw Exception(message);
    }
  }
}
