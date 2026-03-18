import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';

/// Centralized API client for the QR Fare backend.
/// Used by both Student and Driver apps.
class ApiService {
  // For real device use your PC's local IP on the network
  static const String _baseUrl = 'http://192.168.104.191:8000';
  static String get baseUrl => _baseUrl;

  static String? _token;
  static String? _role;

  // ── Token Management ────────────────────────────────────────────────────

  static Future<void> _saveToken(String token, String role) async {
    _token = token;
    _role = role;
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString('jwt_token', token);
    await prefs.setString('jwt_role', role);
  }

  static Future<String?> getToken() async {
    if (_token != null) return _token;
    final prefs = await SharedPreferences.getInstance();
    _token = prefs.getString('jwt_token');
    _role = prefs.getString('jwt_role');
    return _token;
  }

  static Future<bool> isLoggedIn() async {
    return (await getToken()) != null;
  }

  static Future<void> logout() async {
    _token = null;
    _role = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove('jwt_token');
    await prefs.remove('jwt_role');
  }

  static Map<String, String> _authHeaders() {
    return {
      'Content-Type': 'application/json',
      if (_token != null) 'Authorization': 'Bearer $_token',
    };
  }

  // ── Auth ─────────────────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> registerStudent({
    required String studentId,
    required String name,
    required String password,
    required String publicKeyPem,
  }) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/auth/register/student'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'student_id': studentId,
        'name': name,
        'password': password,
        'public_key_pem': publicKeyPem,
      }),
    );
    return _handleResponse(res);
  }

  static Future<Map<String, dynamic>> registerDriver({
    required String driverId,
    required String name,
    required String password,
  }) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/auth/register/driver'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'driver_id': driverId,
        'name': name,
        'password': password,
      }),
    );
    return _handleResponse(res);
  }

  static Future<Map<String, dynamic>> login({
    required String userId,
    required String password,
    required String role,
  }) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/auth/login'),
      headers: {'Content-Type': 'application/json'},
      body: jsonEncode({
        'user_id': userId,
        'password': password,
        'role': role,
      }),
    );
    final data = _handleResponse(res);
    await _saveToken(data['access_token'], data['role']);
    return data;
  }

  // ── Wallet (Student) ────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> deposit(int amountNaira) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/wallet/deposit'),
      headers: _authHeaders(),
      body: jsonEncode({'amount_naira': amountNaira}),
    );
    return _handleResponse(res);
  }

  static Future<Map<String, dynamic>> getBalance() async {
    final res = await http.get(
      Uri.parse('$_baseUrl/wallet/balance'),
      headers: _authHeaders(),
    );
    return _handleResponse(res);
  }

  // ── Sync (Student) ──────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> studentSyncUpload(
    List<Map<String, dynamic>> refundClaims,
  ) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/sync/student/upload'),
      headers: _authHeaders(),
      body: jsonEncode({'refund_claims': refundClaims}),
    );
    return _handleResponse(res);
  }

  static Future<Map<String, dynamic>> studentSyncDownload() async {
    final res = await http.get(
      Uri.parse('$_baseUrl/sync/student/download'),
      headers: _authHeaders(),
    );
    return _handleResponse(res);
  }

  // ── Sync (Driver) ───────────────────────────────────────────────────────

  static Future<Map<String, dynamic>> driverSyncUpload(
    List<Map<String, dynamic>> promiseNotes,
  ) async {
    final res = await http.post(
      Uri.parse('$_baseUrl/sync/driver/upload'),
      headers: _authHeaders(),
      body: jsonEncode({'promise_notes': promiseNotes}),
    );
    return _handleResponse(res);
  }

  static Future<Map<String, dynamic>> driverSyncDownload() async {
    final res = await http.get(
      Uri.parse('$_baseUrl/sync/driver/download'),
      headers: _authHeaders(),
    );
    return _handleResponse(res);
  }

  // ── Response Handler ────────────────────────────────────────────────────

  static Map<String, dynamic> _handleResponse(http.Response res) {
    final body = jsonDecode(res.body);
    if (res.statusCode >= 200 && res.statusCode < 300) {
      return body is Map<String, dynamic> ? body : {'data': body};
    } else {
      final detail = body is Map ? body['detail'] ?? 'Unknown error' : body.toString();
      throw ApiException(res.statusCode, detail.toString());
    }
  }
}

class ApiException implements Exception {
  final int statusCode;
  final String message;
  ApiException(this.statusCode, this.message);

  @override
  String toString() => 'API Error $statusCode: $message';
}
