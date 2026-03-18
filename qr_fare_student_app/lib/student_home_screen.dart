import 'package:flutter/material.dart';
import 'package:qr_fare_crypto_core/key_manager.dart';
import 'package:qr_fare_crypto_core/qr_payload.dart';
import 'package:qr_fare_crypto_core/transaction_signer.dart';
import 'package:qr_fare_crypto_core/api_service.dart';
import 'package:qr_fare_student_app/db/wallet_db.dart';
import 'package:qr_flutter/qr_flutter.dart';
import 'package:pointycastle/export.dart' as pc;
import 'package:shared_preferences/shared_preferences.dart';

class StudentHomeScreen extends StatefulWidget {
  const StudentHomeScreen({super.key});

  @override
  State<StudentHomeScreen> createState() => _StudentHomeScreenState();
}

class _StudentHomeScreenState extends State<StudentHomeScreen> {
  bool _isInitialized = false;
  bool _isRegistered = false;
  bool _isSyncing = false;
  bool _isLoading = false;
  pc.ECPrivateKey? _privateKey;
  String _userId = "";
  String _userName = "";

  int _balanceKobo = 0;
  int _lockedKobo = 0;
  double _serverBalanceNaira = 0;
  bool _isBlacklisted = false;

  QRPayload? _currentQrPayload;

  // Registration form controllers
  final _studentIdController = TextEditingController();
  final _nameController = TextEditingController();
  final _passwordController = TextEditingController();

  @override
  void initState() {
    super.initState();
    _initApp();
  }

  @override
  void dispose() {
    _studentIdController.dispose();
    _nameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _initApp() async {
    debugPrint('[StudentApp] _initApp started');
    // Check if already registered
    final prefs = await SharedPreferences.getInstance();
    _userId = prefs.getString('student_id') ?? '';
    _userName = prefs.getString('student_name') ?? '';
    _isRegistered = prefs.getBool('is_registered') ?? false;
    debugPrint('[StudentApp] isRegistered=$_isRegistered, userId=$_userId');

    // Load or Generate ECDSA Keys
    _privateKey = await KeyManager.loadPrivateKey();
    if (_privateKey == null) {
      debugPrint('[StudentApp] No key found — generating new ECDSA key pair...');
      final keyPair = KeyManager.generateKeyPair();
      _privateKey = keyPair.privateKey as pc.ECPrivateKey;
      await KeyManager.savePrivateKey(_privateKey!);
      debugPrint('[StudentApp] Key pair generated and saved');
    } else {
      debugPrint('[StudentApp] Loaded existing private key from secure storage');
    }

    // Load local wallet
    await _loadWalletState();

    debugPrint('[StudentApp] _initApp complete');
    setState(() => _isInitialized = true);
  }

  Future<void> _loadWalletState() async {
    final state = await WalletDB.instance.getWalletState();
    setState(() {
      _balanceKobo = state['balance'] as int;
      _lockedKobo = state['locked_amount'] as int;
    });
  }

  // ── Registration & Login ──────────────────────────────────────────────

  Future<void> _register() async {
    final studentId = _studentIdController.text.trim();
    final name = _nameController.text.trim();
    final password = _passwordController.text.trim();

    debugPrint('[StudentApp] Register button pressed: id=$studentId, name=$name');

    if (studentId.isEmpty || name.isEmpty || password.isEmpty) {
      _showError('Please fill in all fields');
      return;
    }

    setState(() => _isLoading = true);

    try {
      // Get the public key PEM to send to server
      debugPrint('[StudentApp] Deriving public key from private key...');
      final ecPoint = _privateKey!.parameters!.G * _privateKey!.d;
      final pubKey = pc.ECPublicKey(ecPoint, _privateKey!.parameters!);
      final pubKeyPem = KeyManager.exportPublicKeyPem(pubKey);
      debugPrint('[StudentApp] Public key derived. Sending register request to ${ApiService.baseUrl}...');

      await ApiService.registerStudent(
        studentId: studentId,
        name: name,
        password: password,
        publicKeyPem: pubKeyPem,
      );
      debugPrint('[StudentApp] Registration successful! Now logging in...');

      // Login immediately after registration
      await ApiService.login(userId: studentId, password: password, role: 'student');
      debugPrint('[StudentApp] Login successful. Saving state locally...');

      // Save registration state
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('student_id', studentId);
      await prefs.setString('student_name', name);
      await prefs.setString('student_password', password);
      await prefs.setBool('is_registered', true);

      setState(() {
        _userId = studentId;
        _userName = name;
        _isRegistered = true;
        _isLoading = false;
      });

      _showSuccess('Welcome, $name! Account registered successfully.');
      debugPrint('[StudentApp] Registration complete. Starting initial sync...');

      // Initial sync
      await _syncWithServer();
    } on ApiException catch (e) {
      debugPrint('[StudentApp] ApiException during registration: ${e.statusCode} – ${e.message}');
      _showError('Server error ${e.statusCode}: ${e.message}');
      setState(() => _isLoading = false);
    } catch (e, stack) {
      debugPrint('[StudentApp] Unexpected error during registration: $e');
      debugPrint('[StudentApp] Stack: $stack');
      _showError('Connection error: $e');
      setState(() => _isLoading = false);
    }
  }

  Future<void> _loginIfNeeded() async {
    if (await ApiService.isLoggedIn()) return;
    final prefs = await SharedPreferences.getInstance();
    final password = prefs.getString('student_password') ?? '';
    if (_userId.isNotEmpty && password.isNotEmpty) {
      try {
        await ApiService.login(userId: _userId, password: password, role: 'student');
      } catch (_) {}
    }
  }

  // ── Wallet Operations ─────────────────────────────────────────────────

  Future<void> _deposit() async {
    try {
      await _loginIfNeeded();
      final result = await ApiService.deposit(500);
      _serverBalanceNaira = (result['balance_naira'] as num).toDouble();

      // Update local wallet to match server
      await WalletDB.instance.updateBalance((_serverBalanceNaira * 100).round());
      await _loadWalletState();

      _showSuccess('Deposited ₦500! Server balance: ₦${_serverBalanceNaira.toStringAsFixed(0)}');
    } on ApiException catch (e) {
      _showError(e.message);
    } catch (e) {
      // Offline fallback — just add locally
      await WalletDB.instance.updateBalance(_balanceKobo + 50000);
      await _loadWalletState();
      _showSuccess('Offline deposit: ₦500 added locally');
    }
  }

  Future<void> _startTrip() async {
    const maxFare = 10000; // 100 NGN in kobo
    try {
      if (_balanceKobo < maxFare) {
        throw Exception('Insufficient balance. Top up first!');
      }

      await WalletDB.instance.deductAndLock(maxFare);
      final nonce = await WalletDB.instance.getNextNonce();

      final payload = TransactionSigner.createSignedTripStart(
        _userId, maxFare, nonce, _privateKey!,
      );

      setState(() => _currentQrPayload = payload);
      await _loadWalletState();
    } catch (e) {
      if (mounted) _showError(e.toString());
    }
  }

  Future<void> _endTrip() async {
    if (_currentQrPayload == null) return;

    const actualFare = 5000; // 50 NGN demo fare
    const refund = 10000 - actualFare;

    await WalletDB.instance.unlock(refund);
    await WalletDB.instance.addRefundClaim(
      _currentQrPayload!.nonce, actualFare, "S2", '{"lat": 7.37, "lng": 3.94}',
    );

    setState(() => _currentQrPayload = null);
    await _loadWalletState();
    if (mounted) _showSuccess('Trip ended! ₦50 refunded. Sync to confirm with server.');
  }

  // ── Sync ──────────────────────────────────────────────────────────────

  Future<void> _syncWithServer() async {
    setState(() => _isSyncing = true);
    try {
      await _loginIfNeeded();

      // 1. Upload pending refund claims
      final claims = await WalletDB.instance.getUnsyncedRefundClaims();
      if (claims.isNotEmpty) {
        final claimsPayload = claims.map((c) => {
          'nonce': c['nonce'],
          'actual_fare_naira': (c['actual_fare'] as int) ~/ 100,
          'stop_id': c['stop_id'],
          'gps_proof_json': c['gps_proof_json'],
        }).toList();

        await ApiService.studentSyncUpload(claimsPayload);
        final nonces = claims.map((c) => c['nonce'] as int).toList();
        await WalletDB.instance.clearSyncedRefundClaims(nonces);
      }

      // 2. Download server state
      final serverState = await ApiService.studentSyncDownload();
      _serverBalanceNaira = (serverState['balance_naira'] as num).toDouble();
      _isBlacklisted = serverState['is_blacklisted'] as bool;

      // Update local balance from server (only if no active trip)
      if (_lockedKobo == 0) {
        await WalletDB.instance.updateBalance((_serverBalanceNaira * 100).round());
        await _loadWalletState();
      }

      if (mounted) {
        _showSuccess('Synced! Server balance: ₦${_serverBalanceNaira.toStringAsFixed(0)}');
      }
    } on ApiException catch (e) {
      if (mounted) _showError('Sync failed: ${e.message}');
    } catch (e) {
      if (mounted) _showError('Offline — sync when connected.');
    } finally {
      setState(() => _isSyncing = false);
    }
  }

  // ── Helpers ───────────────────────────────────────────────────────────

  void _showError(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.red.shade700),
    );
  }

  void _showSuccess(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg), backgroundColor: Colors.teal),
    );
  }

  // ── UI ────────────────────────────────────────────────────────────────

  @override
  Widget build(BuildContext context) {
    if (!_isInitialized) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (!_isRegistered) {
      return _buildRegistrationScreen();
    }

    return _buildWalletScreen();
  }

  Widget _buildRegistrationScreen() {
    return Scaffold(
      appBar: AppBar(title: const Text('Student Registration')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.school, size: 80, color: Colors.teal),
            const SizedBox(height: 16),
            const Text('Create Your Account',
              textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold),
            ),
            const SizedBox(height: 8),
            const Text('Register to start using offline transit payments',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey),
            ),
            const SizedBox(height: 32),
            TextField(
              controller: _studentIdController,
              decoration: const InputDecoration(
                labelText: 'Student ID',
                prefixIcon: Icon(Icons.badge),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(
                labelText: 'Full Name',
                prefixIcon: Icon(Icons.person),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController,
              obscureText: true,
              decoration: const InputDecoration(
                labelText: 'Password',
                prefixIcon: Icon(Icons.lock),
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _isLoading ? null : _register,
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: Colors.teal,
                foregroundColor: Colors.white,
              ),
              child: _isLoading
                ? const SizedBox(height: 20, width: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
                : const Text('Register & Start', style: TextStyle(fontSize: 16)),
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildWalletScreen() {
    return Scaffold(
      appBar: AppBar(
        title: Text('Welcome, $_userName'),
        actions: [
          IconButton(
            icon: _isSyncing ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white)) : const Icon(Icons.sync),
            onPressed: _isSyncing ? null : _syncWithServer,
            tooltip: 'Sync with server',
          ),
        ],
      ),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            // WALLET CARD
            Card(
              elevation: 4,
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(
                  children: [
                    const Text('Available Balance', style: TextStyle(fontSize: 16, color: Colors.grey)),
                    const SizedBox(height: 8),
                    Text(
                      '₦ ${(_balanceKobo / 100).toStringAsFixed(2)}',
                      style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold, color: Colors.teal),
                    ),
                    if (_lockedKobo > 0) ...[
                      const Divider(),
                      Text(
                        'Locked for active trip: ₦ ${(_lockedKobo / 100).toStringAsFixed(2)}',
                        style: const TextStyle(color: Colors.deepOrange, fontWeight: FontWeight.bold),
                      ),
                    ],
                    if (_isBlacklisted) ...[
                      const Divider(),
                      const Text('⚠️ ACCOUNT FLAGGED', style: TextStyle(color: Colors.red, fontWeight: FontWeight.bold)),
                    ],
                  ],
                ),
              ),
            ),
            const SizedBox(height: 16),

            // DEPOSIT BUTTON
            ElevatedButton.icon(
              onPressed: _currentQrPayload != null ? null : _deposit,
              icon: const Icon(Icons.add),
              label: const Text('Top Up ₦ 500'),
              style: ElevatedButton.styleFrom(
                padding: const EdgeInsets.symmetric(vertical: 16),
                backgroundColor: Colors.teal.shade50,
              ),
            ),
            const SizedBox(height: 32),

            // TRIP ACTIONS
            if (_currentQrPayload == null) ...[
              const Center(child: Text('Ready for a ride?', style: TextStyle(fontSize: 18))),
              const SizedBox(height: 16),
              ElevatedButton.icon(
                onPressed: _startTrip,
                icon: const Icon(Icons.directions_bus),
                label: const Text('Start Trip (Max Fare: ₦ 100)'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  backgroundColor: Colors.teal,
                  foregroundColor: Colors.white,
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ] else ...[
              const Center(child: Text('Show QR code to Driver', style: TextStyle(fontWeight: FontWeight.bold, fontSize: 18))),
              const SizedBox(height: 16),
              Center(
                child: Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color: Colors.white,
                    borderRadius: BorderRadius.circular(16),
                    boxShadow: const [BoxShadow(color: Colors.black12, blurRadius: 10)],
                  ),
                  child: QrImageView(
                    data: _currentQrPayload!.toJsonString(),
                    version: QrVersions.auto,
                    size: 250.0,
                  ),
                ),
              ),
              const SizedBox(height: 32),
              ElevatedButton.icon(
                onPressed: _endTrip,
                icon: const Icon(Icons.stop_circle_outlined),
                label: const Text('End Trip & Get Refund'),
                style: ElevatedButton.styleFrom(
                  padding: const EdgeInsets.symmetric(vertical: 20),
                  backgroundColor: Colors.deepOrange,
                  foregroundColor: Colors.white,
                  textStyle: const TextStyle(fontSize: 16, fontWeight: FontWeight.bold),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}
