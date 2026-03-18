import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:qr_fare_crypto_core/qr_fare_crypto_core.dart';
import 'db/driver_db.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DriverApp());
}

class DriverApp extends StatelessWidget {
  const DriverApp({Key? key}) : super(key: key);

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'QR Fare - Driver',
      theme: ThemeData(primarySwatch: Colors.green, useMaterial3: true),
      home: const DriverEntryScreen(),
    );
  }
}

// ── Entry Point: Registration or Home ─────────────────────────────────────

class DriverEntryScreen extends StatefulWidget {
  const DriverEntryScreen({Key? key}) : super(key: key);

  @override
  State<DriverEntryScreen> createState() => _DriverEntryScreenState();
}

class _DriverEntryScreenState extends State<DriverEntryScreen> {
  bool _isLoading = true;
  bool _isRegistered = false;

  @override
  void initState() {
    super.initState();
    _checkRegistration();
  }

  Future<void> _checkRegistration() async {
    final prefs = await SharedPreferences.getInstance();
    _isRegistered = prefs.getBool('driver_registered') ?? false;
    setState(() => _isLoading = false);
  }

  void _onRegistered() {
    setState(() => _isRegistered = true);
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) return const Scaffold(body: Center(child: CircularProgressIndicator()));
    if (!_isRegistered) return DriverRegistrationScreen(onRegistered: _onRegistered);
    return const DriverHomeScreen();
  }
}

// ── Registration Screen ───────────────────────────────────────────────────

class DriverRegistrationScreen extends StatefulWidget {
  final VoidCallback onRegistered;
  const DriverRegistrationScreen({Key? key, required this.onRegistered}) : super(key: key);

  @override
  State<DriverRegistrationScreen> createState() => _DriverRegistrationScreenState();
}

class _DriverRegistrationScreenState extends State<DriverRegistrationScreen> {
  final _driverIdController = TextEditingController();
  final _nameController = TextEditingController();
  final _passwordController = TextEditingController();

  @override
  void dispose() {
    _driverIdController.dispose();
    _nameController.dispose();
    _passwordController.dispose();
    super.dispose();
  }

  Future<void> _register() async {
    final driverId = _driverIdController.text.trim();
    final name = _nameController.text.trim();
    final password = _passwordController.text.trim();

    if (driverId.isEmpty || name.isEmpty || password.isEmpty) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Fill in all fields'), backgroundColor: Colors.red),
      );
      return;
    }

    try {
      await ApiService.registerDriver(driverId: driverId, name: name, password: password);
      await ApiService.login(userId: driverId, password: password, role: 'driver');

      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('driver_id', driverId);
      await prefs.setString('driver_name', name);
      await prefs.setString('driver_password', password);
      await prefs.setBool('driver_registered', true);

      widget.onRegistered();
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(e.message), backgroundColor: Colors.red),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Connection error: $e'), backgroundColor: Colors.red),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Driver Registration')),
      body: SingleChildScrollView(
        padding: const EdgeInsets.all(24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            const Icon(Icons.directions_bus, size: 80, color: Colors.green),
            const SizedBox(height: 16),
            const Text('Driver Setup', textAlign: TextAlign.center,
              style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold)),
            const SizedBox(height: 32),
            TextField(
              controller: _driverIdController,
              decoration: const InputDecoration(labelText: 'Driver ID', prefixIcon: Icon(Icons.badge), border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _nameController,
              decoration: const InputDecoration(labelText: 'Full Name', prefixIcon: Icon(Icons.person), border: OutlineInputBorder()),
            ),
            const SizedBox(height: 16),
            TextField(
              controller: _passwordController, obscureText: true,
              decoration: const InputDecoration(labelText: 'Password', prefixIcon: Icon(Icons.lock), border: OutlineInputBorder()),
            ),
            const SizedBox(height: 24),
            ElevatedButton(
              onPressed: _register,
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.symmetric(vertical: 16), backgroundColor: Colors.green, foregroundColor: Colors.white),
              child: const Text('Register & Start', style: TextStyle(fontSize: 16)),
            ),
          ],
        ),
      ),
    );
  }
}

// ── Main Driver Screen ────────────────────────────────────────────────────

class DriverHomeScreen extends StatefulWidget {
  const DriverHomeScreen({Key? key}) : super(key: key);

  @override
  State<DriverHomeScreen> createState() => _DriverHomeScreenState();
}

class _DriverHomeScreenState extends State<DriverHomeScreen> {
  int _currentIndex = 0;

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: _currentIndex == 0 ? const ScanScreen() : const BalanceScreen(),
      bottomNavigationBar: BottomNavigationBar(
        currentIndex: _currentIndex,
        onTap: (index) => setState(() => _currentIndex = index),
        items: const [
          BottomNavigationBarItem(icon: Icon(Icons.qr_code_scanner), label: 'Scan Fare'),
          BottomNavigationBarItem(icon: Icon(Icons.account_balance_wallet), label: 'Balance'),
        ],
      ),
    );
  }
}

// ── Scan Screen ───────────────────────────────────────────────────────────

class ScanScreen extends StatefulWidget {
  const ScanScreen({Key? key}) : super(key: key);

  @override
  State<ScanScreen> createState() => _ScanScreenState();
}

class _ScanScreenState extends State<ScanScreen> {
  bool _isProcessing = false;

  Future<void> _processQR(String? rawData) async {
    if (rawData == null || _isProcessing) return;
    setState(() => _isProcessing = true);

    try {
      final payload = QRPayload.fromJsonString(rawData);

      // 1. Blacklist check
      if (await DriverDB.instance.isUserBlacklisted(payload.userId)) {
        throw Exception('USER IS BLACKLISTED');
      }

      // 2. Nonce replay check
      if (await DriverDB.instance.hasNonceBeenUsed(payload.userId, payload.nonce)) {
        throw Exception('NONCE ALREADY USED (Replay Attack)');
      }

      // 3. Signature verification (if public key cached from server sync)
      String? pubKeyPem = await DriverDB.instance.getPublicKeyPem(payload.userId);
      if (pubKeyPem != null) {
        final key = KeyManager.importPublicKeyPem(pubKeyPem);
        final isValid = TransactionSigner.verifySignature(payload.rawPayload, payload.signature, key);
        if (!isValid) throw Exception('INVALID SIGNATURE');
      }

      // 4. Time validity (60 seconds)
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      if (now - payload.timestamp > 60) {
        throw Exception('EXPIRED QR CODE');
      }

      // Save promise note
      await DriverDB.instance.savePromiseNote(
        payload.userId, payload.amount, payload.nonce, payload.signature, payload.rawPayload,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('✅ Fare Accepted: ₦ ${payload.amount / 100}'), backgroundColor: Colors.green),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('❌ REJECTED: $e'), backgroundColor: Colors.red),
      );
    } finally {
      await Future.delayed(const Duration(seconds: 2));
      setState(() => _isProcessing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Offline Reader'), backgroundColor: Colors.green, foregroundColor: Colors.white),
      body: Column(
        children: [
          Expanded(
            flex: 2,
            child: MobileScanner(
              onDetect: (capture) {
                final barcodes = capture.barcodes;
                if (barcodes.isNotEmpty) _processQR(barcodes.first.rawValue);
              },
            ),
          ),
          Expanded(
            flex: 1,
            child: Center(
              child: _isProcessing
                ? const CircularProgressIndicator()
                : const Text('Scan Student QR Code', style: TextStyle(fontSize: 20)),
            ),
          ),
        ],
      ),
    );
  }
}

// ── Balance Screen with Real Sync ─────────────────────────────────────────

class BalanceScreen extends StatefulWidget {
  const BalanceScreen({Key? key}) : super(key: key);

  @override
  State<BalanceScreen> createState() => _BalanceScreenState();
}

class _BalanceScreenState extends State<BalanceScreen> {
  int _unsyncedNotesCount = 0;
  int _unsyncedAmountKobo = 0;
  double _serverLedgerNaira = 0;
  double _serverAvailableNaira = 0;
  bool _isSyncing = false;

  @override
  void initState() {
    super.initState();
    _loadBalance();
  }

  Future<void> _loadBalance() async {
    final notes = await DriverDB.instance.getUnsyncedNotes();
    int amount = 0;
    for (var n in notes) {
      amount += (n['amount_charged'] as int);
    }
    setState(() {
      _unsyncedNotesCount = notes.length;
      _unsyncedAmountKobo = amount;
    });
  }

  Future<void> _loginIfNeeded() async {
    if (await ApiService.isLoggedIn()) return;
    final prefs = await SharedPreferences.getInstance();
    final driverId = prefs.getString('driver_id') ?? '';
    final password = prefs.getString('driver_password') ?? '';
    if (driverId.isNotEmpty && password.isNotEmpty) {
      try {
        await ApiService.login(userId: driverId, password: password, role: 'driver');
      } catch (_) {}
    }
  }

  Future<void> _syncNow() async {
    setState(() => _isSyncing = true);
    try {
      await _loginIfNeeded();

      // 1. Upload unsynced promise notes
      final notes = await DriverDB.instance.getUnsyncedNotes();
      if (notes.isNotEmpty) {
        final notesPayload = notes.map((n) => {
          'student_id': n['user_id'],
          'amount_charged_naira': (n['amount_charged'] as int) ~/ 100,
          'nonce': n['nonce'],
          'signature': n['signature'],
          'raw_payload': n['raw_payload'],
          'timestamp': n['scanned_at'],
        }).toList();

        await ApiService.driverSyncUpload(notesPayload);
        final ids = notes.map((n) => n['id'] as int).toList();
        await DriverDB.instance.markNotesSynced(ids);
      }

      // 2. Download blacklist, public keys, and balances
      final data = await ApiService.driverSyncDownload();

      // Update local blacklist
      final blacklist = List<String>.from(data['blacklisted_student_ids']);
      await DriverDB.instance.updateBlacklist(blacklist);

      // Cache public keys
      final pubKeys = List<Map<String, dynamic>>.from(data['public_keys']);
      for (var pk in pubKeys) {
        await DriverDB.instance.savePublicKey(pk['student_id'], pk['public_key_pem']);
      }

      setState(() {
        _serverLedgerNaira = (data['ledger_balance_naira'] as num).toDouble();
        _serverAvailableNaira = (data['available_balance_naira'] as num).toDouble();
      });

      await _loadBalance();
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('✅ Synced! ${blacklist.length} blacklisted, ${pubKeys.length} keys cached'), backgroundColor: Colors.green),
        );
      }
    } on ApiException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Sync failed: ${e.message}'), backgroundColor: Colors.red),
        );
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Offline — sync when connected.'), backgroundColor: Colors.orange),
        );
      }
    } finally {
      setState(() => _isSyncing = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: const Text('Driver Ledger'),
        backgroundColor: Colors.green,
        foregroundColor: Colors.white,
        actions: [
          IconButton(
            icon: _isSyncing
              ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2, color: Colors.white))
              : const Icon(Icons.sync),
            onPressed: _isSyncing ? null : _syncNow,
          ),
        ],
      ),
      body: RefreshIndicator(
        onRefresh: _loadBalance,
        child: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            // Server balances
            if (_serverLedgerNaira > 0 || _serverAvailableNaira > 0) ...[
              Card(
                elevation: 4,
                child: Padding(
                  padding: const EdgeInsets.all(24),
                  child: Column(children: [
                    const Text('Server Balance', style: TextStyle(fontSize: 16, color: Colors.grey)),
                    const SizedBox(height: 8),
                    Text('₦ ${_serverAvailableNaira.toStringAsFixed(2)}',
                      style: const TextStyle(fontSize: 36, fontWeight: FontWeight.bold, color: Colors.green)),
                    const SizedBox(height: 4),
                    Text('Ledger: ₦ ${_serverLedgerNaira.toStringAsFixed(2)}',
                      style: const TextStyle(color: Colors.grey)),
                  ]),
                ),
              ),
              const SizedBox(height: 16),
            ],

            // Unsynced notes
            Card(
              elevation: 4,
              child: Padding(
                padding: const EdgeInsets.all(24.0),
                child: Column(children: [
                  const Text('Unsynced Offline Earnings', style: TextStyle(fontSize: 16)),
                  const SizedBox(height: 8),
                  Text('₦ ${(_unsyncedAmountKobo / 100).toStringAsFixed(2)}',
                    style: const TextStyle(fontSize: 40, fontWeight: FontWeight.bold, color: Colors.orange)),
                  const Divider(),
                  Text('$_unsyncedNotesCount Promise Notes waiting to sync'),
                ]),
              ),
            ),
            const SizedBox(height: 32),

            ElevatedButton.icon(
              onPressed: _isSyncing ? null : _syncNow,
              icon: const Icon(Icons.sync),
              label: Text(_isSyncing ? 'Syncing...' : 'Sync Offline Data Now'),
              style: ElevatedButton.styleFrom(padding: const EdgeInsets.all(16), backgroundColor: Colors.green, foregroundColor: Colors.white),
            ),
          ],
        ),
      ),
    );
  }
}
