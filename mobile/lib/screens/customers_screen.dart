import 'package:flutter/material.dart';
import '../models/customer_model.dart';
import '../services/offline_sync_service.dart';

class CustomersScreen extends StatefulWidget {
  const CustomersScreen({super.key});

  @override
  State<CustomersScreen> createState() => _CustomersScreenState();
}

class _CustomersScreenState extends State<CustomersScreen> {
  final _sync = OfflineSyncService.instance;
  String _search = '';
  String _statusFilter = 'all';
  bool _loading = false;

  @override
  void initState() {
    super.initState();
    _sync.addListener(_onSyncChanged);
    _refresh();
  }

  @override
  void dispose() {
    _sync.removeListener(_onSyncChanged);
    super.dispose();
  }

  void _onSyncChanged() {
    if (mounted) setState(() {});
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    await _sync.syncAll();
    if (mounted) setState(() => _loading = false);
  }

  Future<void> _showAddCustomerDialog() async {
    final nameCtrl = TextEditingController();
    final phoneCtrl = TextEditingController();
    final typeCtrl = TextEditingController();
    final areaCtrl = TextEditingController();
    final addressCtrl = TextEditingController();

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('إضافة عميل جديد'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              TextField(
                controller: nameCtrl,
                decoration: const InputDecoration(labelText: 'اسم العميل / المحل *'),
              ),
              TextField(
                controller: phoneCtrl,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(labelText: 'رقم الهاتف'),
              ),
              TextField(
                controller: typeCtrl,
                decoration: const InputDecoration(labelText: 'نوع النشاط (مثال: بقالة، مقهى)'),
              ),
              TextField(
                controller: areaCtrl,
                decoration: const InputDecoration(labelText: 'المنطقة'),
              ),
              TextField(
                controller: addressCtrl,
                decoration: const InputDecoration(labelText: 'العنوان التفصيلي'),
              ),
            ],
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('إلغاء'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('حفظ وإرسال'),
          ),
        ],
      ),
    );

    if (confirmed != true) return;
    if (nameCtrl.text.trim().isEmpty) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('يرجى إدخال اسم العميل')),
        );
      }
      return;
    }

    try {
      final syncedOnline = await _sync.addCustomer(
        name: nameCtrl.text,
        phone: phoneCtrl.text,
        businessType: typeCtrl.text,
        area: areaCtrl.text,
        address: addressCtrl.text,
      );

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(
            syncedOnline
                ? 'تم إرسال العميل للمدير للاعتماد'
                : 'لا يوجد اتصال — تم حفظ العميل محلياً وسيتم إرساله تلقائياً عند عودة الإنترنت',
          ),
          backgroundColor: syncedOnline ? const Color(0xff147d60) : Colors.orange.shade800,
        ),
      );
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('تعذر حفظ العميل: $e')),
      );
    }
  }

  List<CustomerModel> _filteredCustomers() {
    final q = _search.trim().toLowerCase();
    return _sync.customers.where((c) {
      final matchesFilter = switch (_statusFilter) {
        'approved' => c.isApproved,
        'pending' => !c.isPendingSync && c.status == 'pending',
        'queued' => c.isPendingSync,
        _ => true,
      };
      if (!matchesFilter) return false;
      if (q.isEmpty) return true;
      return c.name.toLowerCase().contains(q) ||
          (c.area ?? '').toLowerCase().contains(q) ||
          (c.phone ?? '').toLowerCase().contains(q);
    }).toList();
  }

  @override
  Widget build(BuildContext context) {
    final list = _filteredCustomers();

    return RefreshIndicator(
      onRefresh: _refresh,
      child: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              children: [
                Row(
                  children: [
                    const Expanded(
                      child: Text(
                        'قاعدة العملاء',
                        style: TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                      ),
                    ),
                    FilledButton.icon(
                      onPressed: _showAddCustomerDialog,
                      icon: const Icon(Icons.person_add_alt_1),
                      label: const Text('عميل جديد'),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                TextField(
                  decoration: InputDecoration(
                    hintText: 'ابحث بالاسم أو الهاتف أو المنطقة...',
                    prefixIcon: const Icon(Icons.search),
                    isDense: true,
                    border: OutlineInputBorder(borderRadius: BorderRadius.circular(12)),
                  ),
                  onChanged: (v) => setState(() => _search = v),
                ),
                const SizedBox(height: 8),
                SingleChildScrollView(
                  scrollDirection: Axis.horizontal,
                  child: Row(
                    children: [
                      _filterChip('all', 'الكل (${_sync.customers.length})'),
                      const SizedBox(width: 6),
                      _filterChip('approved', 'معتمد (${_sync.approvedCustomers.length})'),
                      const SizedBox(width: 6),
                      _filterChip('pending', 'بانتظار الاعتماد'),
                      const SizedBox(width: 6),
                      _filterChip('queued', 'محلي (${_sync.pendingQueueCount})'),
                    ],
                  ),
                ),
              ],
            ),
          ),
          if (_loading) const LinearProgressIndicator(minHeight: 2),
          Expanded(
            child: list.isEmpty
                ? ListView(
                    children: const [
                      SizedBox(height: 64),
                      Center(child: Text('لا توجد بيانات عملاء مطابقة.')),
                    ],
                  )
                : ListView.builder(
                    padding: const EdgeInsets.fromLTRB(16, 4, 16, 24),
                    itemCount: list.length,
                    itemBuilder: (context, index) {
                      final c = list[index];
                      final Color badgeColor = c.isPendingSync
                          ? Colors.deepOrange
                          : c.status == 'approved'
                              ? Colors.green.shade700
                              : c.status == 'rejected'
                                  ? Colors.red.shade700
                                  : Colors.orange.shade800;

                      return Card(
                        margin: const EdgeInsets.only(bottom: 8),
                        child: ListTile(
                          leading: CircleAvatar(
                            backgroundColor: badgeColor.withAlpha(36),
                            child: Icon(
                              c.isPendingSync ? Icons.cloud_upload_outlined : Icons.storefront,
                              color: badgeColor,
                            ),
                          ),
                          title: Text(c.name, style: const TextStyle(fontWeight: FontWeight.bold)),
                          subtitle: Text(
                            [c.phone, c.businessType, c.area]
                                .where((x) => x != null && x.trim().isNotEmpty)
                                .join(' • '),
                          ),
                          trailing: Container(
                            padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                            decoration: BoxDecoration(
                              color: badgeColor.withAlpha(30),
                              borderRadius: BorderRadius.circular(20),
                            ),
                            child: Text(
                              c.statusLabelAr,
                              style: TextStyle(
                                fontSize: 11.5,
                                fontWeight: FontWeight.w700,
                                color: badgeColor,
                              ),
                            ),
                          ),
                        ),
                      );
                    },
                  ),
          ),
        ],
      ),
    );
  }

  Widget _filterChip(String value, String label) {
    return ChoiceChip(
      label: Text(label, style: const TextStyle(fontSize: 12.5)),
      selected: _statusFilter == value,
      onSelected: (_) => setState(() => _statusFilter = value),
    );
  }
}
