import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/customer_model.dart';

class OfflineSyncService extends ChangeNotifier {
  OfflineSyncService._();
  static final OfflineSyncService instance = OfflineSyncService._();

  static const _cachedCustomersKey = 'toucan_cached_customers_v2';
  static const _pendingQueueKey = 'toucan_pending_customer_queue_v2';
  static const _lastSyncKey = 'toucan_last_sync_at_v2';

  final Connectivity _connectivity = Connectivity();
  StreamSubscription<List<ConnectivityResult>>? _connectivitySub;

  bool _initialized = false;
  bool _isOnline = true;
  bool _isSyncing = false;
  DateTime? _lastSyncAt;
  String? _lastError;

  List<CustomerModel> _serverCustomers = [];
  List<CustomerModel> _pendingQueue = [];

  bool get isOnline => _isOnline;
  bool get isSyncing => _isSyncing;
  DateTime? get lastSyncAt => _lastSyncAt;
  String? get lastError => _lastError;
  int get pendingQueueCount => _pendingQueue.length;

  /// Combined list: queued local customers first, followed by cached server customers.
  List<CustomerModel> get customers => [..._pendingQueue, ..._serverCustomers];

  List<CustomerModel> get approvedCustomers =>
      _serverCustomers.where((c) => c.isApproved).toList();

  Future<void> initialize() async {
    if (_initialized) return;
    _initialized = true;

    await _loadFromStorage();

    final initial = await _connectivity.checkConnectivity();
    _isOnline = _hasNetwork(initial);
    notifyListeners();

    _connectivitySub = _connectivity.onConnectivityChanged.listen((results) async {
      final onlineNow = _hasNetwork(results);
      final wasOffline = !_isOnline;
      _isOnline = onlineNow;
      notifyListeners();

      if (onlineNow && (wasOffline || _pendingQueue.isNotEmpty)) {
        await syncAll();
      }
    });

    if (_isOnline && Supabase.instance.client.auth.currentUser != null) {
      unawaited(syncAll());
    }
  }

  bool _hasNetwork(List<ConnectivityResult> results) {
    return results.any((r) => r != ConnectivityResult.none);
  }

  Future<void> _loadFromStorage() async {
    final prefs = await SharedPreferences.getInstance();

    final cachedRaw = prefs.getString(_cachedCustomersKey);
    if (cachedRaw != null && cachedRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(cachedRaw) as List<dynamic>;
        _serverCustomers = decoded
            .map((e) => CustomerModel.fromJson(Map<String, dynamic>.from(e)))
            .toList();
      } catch (_) {
        _serverCustomers = [];
      }
    }

    final queueRaw = prefs.getString(_pendingQueueKey);
    if (queueRaw != null && queueRaw.isNotEmpty) {
      try {
        final decoded = jsonDecode(queueRaw) as List<dynamic>;
        _pendingQueue = decoded
            .map((e) => CustomerModel.fromJson({
                  ...Map<String, dynamic>.from(e),
                  'is_pending_sync': true,
                }))
            .toList();
      } catch (_) {
        _pendingQueue = [];
      }
    }

    final lastSyncStr = prefs.getString(_lastSyncKey);
    if (lastSyncStr != null) {
      _lastSyncAt = DateTime.tryParse(lastSyncStr);
    }
  }

  Future<void> _persistServerCustomers() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _cachedCustomersKey,
      jsonEncode(_serverCustomers.map((c) => c.toCacheJson()).toList()),
    );
    if (_lastSyncAt != null) {
      await prefs.setString(_lastSyncKey, _lastSyncAt!.toIso8601String());
    }
  }

  Future<void> _persistPendingQueue() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(
      _pendingQueueKey,
      jsonEncode(_pendingQueue.map((c) => c.toCacheJson()).toList()),
    );
  }

  /// Syncs queued local customers first, then refreshes server customer cache.
  Future<void> syncAll() async {
    if (Supabase.instance.client.auth.currentUser == null) return;
    await syncPendingCustomers();
    await fetchCustomers();
  }

  Future<int> syncPendingCustomers() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (_isSyncing || !_isOnline || user == null || _pendingQueue.isEmpty) {
      return 0;
    }

    _isSyncing = true;
    _lastError = null;
    notifyListeners();

    int syncedCount = 0;
    final remaining = <CustomerModel>[];

    for (final item in _pendingQueue) {
      try {
        await Supabase.instance.client
            .from('customers')
            .insert(item.toInsertPayload(user.id));
        syncedCount++;
      } catch (e) {
        _lastError = e.toString();
        remaining.add(item);
      }
    }

    _pendingQueue = remaining;
    await _persistPendingQueue();

    _isSyncing = false;
    notifyListeners();
    return syncedCount;
  }

  Future<List<CustomerModel>> fetchCustomers() async {
    final user = Supabase.instance.client.auth.currentUser;
    if (!_isOnline || user == null) {
      return customers;
    }

    try {
      final rows = await Supabase.instance.client
          .from('customers')
          .select('id,name,phone,business_type,address,area,notes,status,created_by,created_at')
          .order('name');

      _serverCustomers = List<Map<String, dynamic>>.from(rows)
          .map(CustomerModel.fromJson)
          .toList();
      _lastSyncAt = DateTime.now();
      _lastError = null;
      await _persistServerCustomers();
      notifyListeners();
    } catch (e) {
      _lastError = e.toString();
      notifyListeners();
    }
    return customers;
  }

  /// Saves a customer online if possible, or queues locally when offline.
  /// Returns true if uploaded directly to Supabase, false if queued locally.
  Future<bool> addCustomer({
    required String name,
    String? phone,
    String? businessType,
    String? area,
    String? address,
    String? notes,
  }) async {
    final user = Supabase.instance.client.auth.currentUser;
    if (user == null) {
      throw Exception('المستخدم غير مسجل الدخول');
    }

    final draft = CustomerModel(
      localId: 'local_${DateTime.now().microsecondsSinceEpoch}',
      name: name.trim(),
      phone: phone?.trim(),
      businessType: businessType?.trim(),
      area: area?.trim(),
      address: address?.trim(),
      notes: notes?.trim(),
      status: 'pending',
      createdBy: user.id,
      createdAt: DateTime.now(),
      isPendingSync: true,
    );

    if (_isOnline) {
      try {
        await Supabase.instance.client
            .from('customers')
            .insert(draft.toInsertPayload(user.id));
        await fetchCustomers();
        return true;
      } catch (_) {
        // Network dropped mid-request: fall back to offline queue.
      }
    }

    _pendingQueue = [draft, ..._pendingQueue];
    await _persistPendingQueue();
    notifyListeners();
    return false;
  }

  Future<void> clearCacheOnLogout() async {
    _serverCustomers = [];
    _pendingQueue = [];
    _lastError = null;
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_cachedCustomersKey);
    await prefs.remove(_pendingQueueKey);
    await prefs.remove(_lastSyncKey);
    notifyListeners();
  }

  @override
  void dispose() {
    _connectivitySub?.cancel();
    super.dispose();
  }
}
