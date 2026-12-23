import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../services/bluetooth_printer_service.dart';
import '../services/offline_sync_service.dart';
import 'customers_screen.dart';
import 'login_screen.dart';
import 'sales_screen.dart';

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final _sync = OfflineSyncService.instance;
  final _printer = BluetoothPrinterService.instance;
  int _tab = 0;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onStateUpdate);
    _printer.addListener(_onStateUpdate);
  }

  @override
  void dispose() {
    _sync.removeListener(_onStateUpdate);
    _printer.removeListener(_onStateUpdate);
    super.dispose();
  }

  void _onStateUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _logout() async {
    await Supabase.instance.client.auth.signOut();
    await _sync.clearCacheOnLogout();
    if (!mounted) return;
    Navigator.of(context).pushReplacement(
      MaterialPageRoute(builder: (_) => const LoginScreen()),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      const SalesScreen(),
      const CustomersScreen(),
      _DriverProfileTab(onLogout: _logout),
    ];

    return Scaffold(
      appBar: AppBar(
        title: Row(children: [Image.asset('assets/images/logo.png', height: 32), const SizedBox(width: 8), const Text('TOUCAN')]),
        actions: [
          IconButton(
            tooltip: 'إعدادات الطابعة الحرارية (80mm)',
            icon: Icon(
              _printer.isConnected ? Icons.print : Icons.print_outlined,
              color: _printer.isConnected ? const Color(0xff147d60) : null,
            ),
            onPressed: () => _printer.showPrinterPickerDialog(context),
          ),
          if (_sync.pendingQueueCount > 0)
            Padding(
              padding: const EdgeInsets.symmetric(horizontal: 4),
              child: Badge(
                label: Text('${_sync.pendingQueueCount}'),
                child: IconButton(
                  tooltip: 'مزامنة البيانات المعلقة',
                  icon: _sync.isSyncing
                      ? const SizedBox(
                          width: 20,
                          height: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Icon(Icons.sync),
                  onPressed: _sync.isOnline ? () => _sync.syncAll() : null,
                ),
              ),
            ),
          IconButton(
            tooltip: 'تسجيل الخروج',
            icon: const Icon(Icons.logout),
            onPressed: _logout,
          ),
        ],
      ),
      body: Column(
        children: [
          if (!_sync.isOnline || _sync.pendingQueueCount > 0)
            _SyncStatusBanner(sync: _sync),
          Expanded(child: pages[_tab]),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _tab,
        onDestinationSelected: (v) => setState(() => _tab = v),
        destinations: [
          const NavigationDestination(
            icon: Icon(Icons.point_of_sale),
            label: 'نقطة البيع',
          ),
          NavigationDestination(
            icon: Badge(
              isLabelVisible: _sync.pendingQueueCount > 0,
              label: Text('${_sync.pendingQueueCount}'),
              child: const Icon(Icons.people),
            ),
            label: 'العملاء',
          ),
          const NavigationDestination(
            icon: Icon(Icons.person),
            label: 'حسابي',
          ),
        ],
      ),
    );
  }
}

class _SyncStatusBanner extends StatelessWidget {
  final OfflineSyncService sync;

  const _SyncStatusBanner({required this.sync});

  @override
  Widget build(BuildContext context) {
    final offline = !sync.isOnline;
    final bg = offline ? Colors.red.shade700 : Colors.orange.shade800;
    final text = offline
        ? 'وضع عدم الاتصال — يتم حفظ العملاء الجدد محلياً (${sync.pendingQueueCount} بانتظار المزامنة)'
        : sync.isSyncing
            ? 'جارٍ مزامنة ${sync.pendingQueueCount} عميل مع الخادم...'
            : 'يوجد ${sync.pendingQueueCount} عميل بانتظار المزامنة';

    return Material(
      color: bg,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            Icon(
              offline ? Icons.wifi_off : Icons.cloud_sync,
              color: Colors.white,
              size: 18,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: const TextStyle(color: Colors.white, fontSize: 12.5, fontWeight: FontWeight.w600),
              ),
            ),
            if (!offline && !sync.isSyncing)
              TextButton(
                onPressed: () => sync.syncAll(),
                style: TextButton.styleFrom(
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                ),
                child: const Text('مزامنة الآن'),
              ),
          ],
        ),
      ),
    );
  }
}

class _DriverProfileTab extends StatelessWidget {
  final VoidCallback onLogout;

  const _DriverProfileTab({required this.onLogout});

  @override
  Widget build(BuildContext context) {
    final user = Supabase.instance.client.auth.currentUser;
    final sync = OfflineSyncService.instance;
    final printer = BluetoothPrinterService.instance;

    return FutureBuilder(
      future: Supabase.instance.client
          .from('profiles')
          .select('full_name, role, active')
          .eq('id', user!.id)
          .single(),
      builder: (context, snapshot) {
        final data = snapshot.data;
        final fullName = (data?['full_name']?.toString() ?? '').trim();

        return ListView(
          padding: const EdgeInsets.all(20),
          children: [
            const SizedBox(height: 12),
            const CircleAvatar(
              radius: 40,
              backgroundColor: Color(0xffe6f4ef),
              child: Icon(Icons.account_circle, size: 54, color: Color(0xff147d60)),
            ),
            const SizedBox(height: 12),
            Text(
              fullName.isNotEmpty ? fullName : (user.email ?? 'السائق'),
              textAlign: TextAlign.center,
              style: const TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
            ),
            Text(
              user.email ?? '',
              textAlign: TextAlign.center,
              style: TextStyle(color: Colors.grey.shade700),
            ),
            const SizedBox(height: 24),
            Card(
              child: Column(
                children: [
                  ListTile(
                    leading: Icon(
                      sync.isOnline ? Icons.wifi : Icons.wifi_off,
                      color: sync.isOnline ? Colors.green : Colors.red,
                    ),
                    title: const Text('حالة الاتصال'),
                    trailing: Text(sync.isOnline ? 'متصل' : 'غير متصل'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.cloud_done_outlined),
                    title: const Text('العملاء المخزنون محلياً'),
                    trailing: Text('${sync.customers.length}'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: const Icon(Icons.pending_actions),
                    title: const Text('بانتظار المزامنة'),
                    trailing: Text('${sync.pendingQueueCount}'),
                  ),
                  const Divider(height: 1),
                  ListTile(
                    leading: Icon(
                      Icons.print,
                      color: printer.isConnected ? Colors.green : Colors.grey,
                    ),
                    title: const Text('الطابعة الحرارية (80mm)'),
                    subtitle: Text(
                      printer.hasSavedPrinter
                          ? '${printer.savedName ?? printer.savedMac}'
                          : 'غير محددة',
                    ),
                    trailing: TextButton(
                      onPressed: () => printer.showPrinterPickerDialog(context),
                      child: const Text('تغيير'),
                    ),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 20),
            OutlinedButton.icon(
              onPressed: onLogout,
              icon: const Icon(Icons.logout, color: Colors.red),
              label: const Text('تسجيل الخروج', style: TextStyle(color: Colors.red)),
            ),
          ],
        );
      },
    );
  }
}



