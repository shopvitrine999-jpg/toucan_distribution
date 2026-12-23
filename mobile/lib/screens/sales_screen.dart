import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import '../models/customer_model.dart';
import '../services/bluetooth_printer_service.dart';
import '../services/offline_sync_service.dart';

class SalesScreen extends StatefulWidget {
  const SalesScreen({super.key});

  @override
  State<SalesScreen> createState() => _SalesScreenState();
}

class _SalesScreenState extends State<SalesScreen> {
  final _supabase = Supabase.instance.client;
  final _sync = OfflineSyncService.instance;
  final _printer = BluetoothPrinterService.instance;
  final _notesCtrl = TextEditingController();

  bool _loading = true;
  bool _submitting = false;
  String? _error;

  String _docType = 'BL'; // 'BL' (default) or 'FACTURE'
  String _driverName = 'Chauffeur';

  Map<String, dynamic>? _activeTrip;
  List<CustomerModel> _approvedCustomers = [];
  List<Map<String, dynamic>> _products = [];
  String? _selectedCustomerId;
  final Map<String, double> _cartQuantities = {};

  @override
  void initState() {
    super.initState();
    _loadPosData();
  }

  @override
  void dispose() {
    _notesCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadPosData() async {
    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final user = _supabase.auth.currentUser;
      final userId = user?.id;
      if (userId == null) throw Exception('المستخدم غير مسجل الدخول');

      await _sync.fetchCustomers();
      _approvedCustomers = _sync.approvedCustomers;

      if (_sync.isOnline) {
        try {
          final profile = await _supabase
              .from('profiles')
              .select('full_name')
              .eq('id', userId)
              .single();
          final name = (profile['full_name']?.toString() ?? '').trim();
          _driverName = name.isNotEmpty ? name : (user?.email ?? 'Chauffeur');
        } catch (_) {
          _driverName = user?.email ?? 'Chauffeur';
        }

        final tripRows = await _supabase
            .from('trips')
            .select('id, truck_id, started_at, notes, trucks(code, plate_number)')
            .eq('driver_id', userId)
            .eq('status', 'open')
            .order('started_at', ascending: false)
            .limit(1);

        _activeTrip = tripRows.isNotEmpty
            ? Map<String, dynamic>.from(tripRows.first)
            : null;

        final prodRows = await _supabase
            .from('products')
            .select('id, sku, name, unit, unit_price')
            .eq('active', true)
            .order('name');
        _products = List<Map<String, dynamic>>.from(prodRows);
      }
    } catch (e) {
      _error = 'تعذر تحميل بيانات نقطة البيع: $e';
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  double get _cartTotal {
    double sum = 0;
    for (final p in _products) {
      final id = p['id'].toString();
      final qty = _cartQuantities[id] ?? 0;
      if (qty > 0) {
        final price = (p['unit_price'] as num?)?.toDouble() ?? 0.0;
        sum += qty * price;
      }
    }
    return sum;
  }

  int get _cartItemCount =>
      _cartQuantities.values.where((q) => q > 0).length;

  void _adjustQty(String productId, double delta) {
    final current = _cartQuantities[productId] ?? 0;
    final next = current + delta;
    setState(() {
      if (next <= 0) {
        _cartQuantities.remove(productId);
      } else {
        _cartQuantities[productId] = next;
      }
    });
  }

  Future<void> _submitAndConfirmSale() async {
    if (!_sync.isOnline) {
      _showSnack('تأكيد المستند يتطلب اتصالاً بالإنترنت');
      return;
    }
    if (_activeTrip == null) {
      _showSnack('لا توجد رحلة مفتوحة لحسابك حالياً');
      return;
    }
    if (_selectedCustomerId == null) {
      _showSnack('اختر عميلاً معتمداً أولاً');
      return;
    }
    if (_cartItemCount == 0) {
      _showSnack('أضف منتجاً واحداً على الأقل إلى السلة');
      return;
    }

    setState(() => _submitting = true);
    String? createdSaleId;

    try {
      final userId = _supabase.auth.currentUser!.id;
      final productsById = {
        for (final p in _products) p['id'].toString(): p,
      };
      final customer = _approvedCustomers.firstWhere(
        (c) => c.id == _selectedCustomerId,
        orElse: () => const CustomerModel(name: 'Client'),
      );

      final userNotes = _notesCtrl.text.trim();
      final docPrefix = _docType == 'BL' ? '[BL]' : '[FACTURE]';
      final fullNotes = userNotes.isEmpty ? docPrefix : '$docPrefix $userNotes';

      // Build receipt snapshot before clearing cart
      final receiptItems = <SaleReceiptItem>[];
      final itemsPayload = <Map<String, dynamic>>[];

      // 1) Create draft sale linked to active open trip
      final saleRow = await _supabase
          .from('sales')
          .insert({
            'trip_id': _activeTrip!['id'],
            'customer_id': _selectedCustomerId,
            'driver_id': userId,
            'status': 'draft',
            'notes': fullNotes,
          })
          .select('id')
          .single();

      createdSaleId = saleRow['id'].toString();

      // 2) Insert sale items (triggers recalculate_sale_total)
      for (final entry in _cartQuantities.entries) {
        if (entry.value <= 0) continue;
        final p = productsById[entry.key]!;
        final unitPrice = (p['unit_price'] as num?)?.toDouble() ?? 0.0;
        final lineTotal = entry.value * unitPrice;

        itemsPayload.add({
          'sale_id': createdSaleId,
          'product_id': p['id'],
          'quantity': entry.value,
          'unit_price': unitPrice,
        });

        receiptItems.add(
          SaleReceiptItem(
            name: p['name'].toString(),
            quantity: entry.value,
            unitPrice: unitPrice,
            lineTotal: lineTotal,
          ),
        );
      }

      await _supabase.from('sale_items').insert(itemsPayload);

      // 3) Confirm sale (triggers handle_sale_confirmation -> stock_movements)
      final confirmedRow = await _supabase
          .from('sales')
          .update({'status': 'confirmed'})
          .eq('id', createdSaleId)
          .select('id, total')
          .single();

      final confirmedTotal =
          (confirmedRow['total'] as num?)?.toDouble() ?? _cartTotal;

      final receipt = SaleReceiptData(
        docType: _docType,
        docNumber: createdSaleId.substring(0, 8).toUpperCase(),
        soldAt: DateTime.now(),
        customerName: customer.name,
        customerArea: customer.area,
        driverName: _driverName,
        items: receiptItems,
        total: confirmedTotal,
      );

      if (!mounted) return;
      setState(() {
        _cartQuantities.clear();
        _selectedCustomerId = null;
        _notesCtrl.clear();
      });

      await _showConfirmationAndPrintDialog(receipt);
    } catch (e) {
      if (createdSaleId != null) {
        try {
          await _supabase.from('sales').delete().eq('id', createdSaleId);
        } catch (_) {}
      }
      if (mounted) _showSnack('فشل تأكيد المستند: $e');
    } finally {
      if (mounted) setState(() => _submitting = false);
    }
  }

  Future<void> _showConfirmationAndPrintDialog(SaleReceiptData receipt) async {
    final isBL = receipt.docType == 'BL';
    bool printing = false;
    String printMsg = '';

    await showDialog<void>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDlgState) => AlertDialog(
          title: Row(
            children: [
              const Icon(Icons.check_circle, color: Color(0xff147d60)),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  isBL ? 'تم تأكيد سند التسليم (BL)' : 'تم تأكيد الفاتورة بنجاح',
                ),
              ),
            ],
          ),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('النوع: ${isBL ? 'Bon de Livraison (BL)' : 'Facture'}'),
              Text('رقم المستند: #${receipt.docNumber}'),
              Text('العميل: ${receipt.customerName}'),
              const SizedBox(height: 6),
              Text(
                'الإجمالي: ${receipt.total.toStringAsFixed(3)} د.ت',
                style: const TextStyle(
                  fontSize: 17,
                  fontWeight: FontWeight.bold,
                  color: Color(0xff147d60),
                ),
              ),
              if (printMsg.isNotEmpty) ...[
                const SizedBox(height: 10),
                Text(
                  printMsg,
                  style: TextStyle(
                    fontSize: 12.5,
                    color: printMsg.contains('تمت')
                        ? Colors.green.shade700
                        : Colors.red.shade700,
                    fontWeight: FontWeight.w600,
                  ),
                ),
              ],
            ],
          ),
          actions: [
            TextButton(
              onPressed: printing ? null : () => Navigator.pop(ctx),
              child: const Text('إغلاق'),
            ),
            FilledButton.icon(
              onPressed: printing
                  ? null
                  : () async {
                      if (!_printer.hasSavedPrinter) {
                        await _printer.showPrinterPickerDialog(ctx);
                        if (!_printer.hasSavedPrinter) return;
                      }
                      setDlgState(() {
                        printing = true;
                        printMsg = '';
                      });
                      try {
                        final ok = await _printer.printSaleReceipt(receipt);
                        setDlgState(() {
                          printMsg = ok
                              ? 'تمت الطباعة بنجاح (80mm)'
                              : 'تعذر إرسال البيانات للطابعة';
                        });
                      } catch (e) {
                        setDlgState(() => printMsg = '$e');
                      } finally {
                        setDlgState(() => printing = false);
                      }
                    },
              icon: printing
                  ? const SizedBox(
                      width: 16,
                      height: 16,
                      child: CircularProgressIndicator(
                        strokeWidth: 2,
                        color: Colors.white,
                      ),
                    )
                  : const Icon(Icons.print),
              label: Text(printing ? 'جارٍ الطباعة...' : 'طباعة (80mm)'),
            ),
          ],
        ),
      ),
    );
  }

  void _showSnack(String message) {
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(message)));
  }

  @override
  Widget build(BuildContext context) {
    if (_loading) {
      return const Center(child: CircularProgressIndicator());
    }

    final truckInfo = _activeTrip?['trucks'] as Map<String, dynamic>?;
    final canSell = _sync.isOnline && _activeTrip != null;
    final isBL = _docType == 'BL';

    return RefreshIndicator(
      onRefresh: _loadPosData,
      child: Column(
        children: [
          Expanded(
            child: ListView(
              padding: const EdgeInsets.all(16),
              children: [
                if (_error != null)
                  Card(
                    color: Colors.red.shade50,
                    child: Padding(
                      padding: const EdgeInsets.all(12),
                      child: Text(
                        _error!,
                        style: TextStyle(color: Colors.red.shade800),
                      ),
                    ),
                  ),

                // Document Type Selector: BL (default) vs Facture
                Card(
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        const Text(
                          'نوع المستند',
                          style: TextStyle(
                            fontSize: 13.5,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 8),
                        SegmentedButton<String>(
                          segments: const [
                            ButtonSegment<String>(
                              value: 'BL',
                              icon: Icon(Icons.local_shipping_outlined),
                              label: Text('سند تسليم (BL)'),
                            ),
                            ButtonSegment<String>(
                              value: 'FACTURE',
                              icon: Icon(Icons.receipt_long_outlined),
                              label: Text('فاتورة (Facture)'),
                            ),
                          ],
                          selected: {_docType},
                          onSelectionChanged: (selection) {
                            setState(() => _docType = selection.first);
                          },
                        ),
                      ],
                    ),
                  ),
                ),

                const SizedBox(height: 8),

                // Active Trip Card
                Card(
                  color: _activeTrip != null
                      ? const Color(0xffe9f5f0)
                      : Colors.amber.shade50,
                  child: ListTile(
                    leading: Icon(
                      _activeTrip != null
                          ? Icons.local_shipping
                          : Icons.warning_amber_rounded,
                      color: _activeTrip != null
                          ? const Color(0xff147d60)
                          : Colors.orange.shade800,
                    ),
                    title: Text(
                      _activeTrip != null
                          ? 'الرحلة النشطة: ${truckInfo?['code'] ?? 'شاحنة'}'
                          : 'لا توجد رحلة مفتوحة حالياً',
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                    subtitle: Text(
                      _activeTrip != null
                          ? 'اللوحة: ${truckInfo?['plate_number'] ?? '—'}'
                          : 'اطلب من المدير فتح رحلة لحسابك ثم اسحب للتحديث.',
                    ),
                    trailing: IconButton(
                      icon: const Icon(Icons.refresh),
                      onPressed: _loadPosData,
                    ),
                  ),
                ),

                const SizedBox(height: 12),

                // Approved Customer Selector
                DropdownButtonFormField<String>(
                  value: _approvedCustomers
                          .any((c) => c.id == _selectedCustomerId)
                      ? _selectedCustomerId
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: 'اختر العميل المعتمد *',
                    prefixIcon: const Icon(Icons.storefront),
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                  items: _approvedCustomers
                      .map(
                        (c) => DropdownMenuItem(
                          value: c.id,
                          child: Text(
                            '${c.name}${c.area != null && c.area!.isNotEmpty ? ' - ${c.area}' : ''}',
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: canSell
                      ? (v) => setState(() => _selectedCustomerId = v)
                      : null,
                ),

                const SizedBox(height: 10),

                TextField(
                  controller: _notesCtrl,
                  decoration: InputDecoration(
                    labelText: isBL
                        ? 'ملاحظات سند التسليم (اختياري)'
                        : 'ملاحظات الفاتورة (اختياري)',
                    isDense: true,
                    border: OutlineInputBorder(
                      borderRadius: BorderRadius.circular(12),
                    ),
                  ),
                ),

                const SizedBox(height: 16),
                const Text(
                  'المنتجات المتاحة',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),

                if (_products.isEmpty)
                  const Card(
                    child: Padding(
                      padding: EdgeInsets.all(20),
                      child: Text('لا توجد منتجات نشطة متاحة حالياً.'),
                    ),
                  )
                else
                  ..._products.map((p) {
                    final id = p['id'].toString();
                    final price = (p['unit_price'] as num?)?.toDouble() ?? 0.0;
                    final qty = _cartQuantities[id] ?? 0;
                    final lineTotal = qty * price;

                    return Card(
                      margin: const EdgeInsets.only(bottom: 8),
                      child: Padding(
                        padding: const EdgeInsets.symmetric(
                          horizontal: 12,
                          vertical: 10,
                        ),
                        child: Row(
                          children: [
                            Expanded(
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Text(
                                    p['name'].toString(),
                                    style: const TextStyle(
                                      fontWeight: FontWeight.bold,
                                      fontSize: 15,
                                    ),
                                  ),
                                  const SizedBox(height: 2),
                                  Text(
                                    '${price.toStringAsFixed(3)} د.ت / ${p['unit'] ?? 'وحدة'}',
                                    style: TextStyle(
                                      color: Colors.grey.shade700,
                                      fontSize: 13,
                                    ),
                                  ),
                                  if (qty > 0)
                                    Text(
                                      'المجموع: ${lineTotal.toStringAsFixed(3)} د.ت',
                                      style: const TextStyle(
                                        color: Color(0xff147d60),
                                        fontWeight: FontWeight.w700,
                                        fontSize: 12.5,
                                      ),
                                    ),
                                ],
                              ),
                            ),
                            Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton.outlined(
                                  onPressed: qty > 0 && canSell
                                      ? () => _adjustQty(id, -1)
                                      : null,
                                  icon: const Icon(Icons.remove),
                                ),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 10,
                                  ),
                                  child: Text(
                                    qty == qty.roundToDouble()
                                        ? qty.toInt().toString()
                                        : qty.toStringAsFixed(2),
                                    style: const TextStyle(
                                      fontSize: 16,
                                      fontWeight: FontWeight.bold,
                                    ),
                                  ),
                                ),
                                IconButton.filled(
                                  onPressed:
                                      canSell ? () => _adjustQty(id, 1) : null,
                                  icon: const Icon(Icons.add),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                    );
                  }),
              ],
            ),
          ),

          // Live POS Checkout Bar
          Container(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 14),
            decoration: BoxDecoration(
              color: Theme.of(context).colorScheme.surface,
              boxShadow: [
                BoxShadow(
                  color: Colors.black.withAlpha(20),
                  blurRadius: 12,
                  offset: const Offset(0, -3),
                ),
              ],
            ),
            child: Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Text(
                        'الإجمالي ($_cartItemCount صنف • ${isBL ? 'BL' : 'Facture'})',
                        style: TextStyle(
                          fontSize: 12.5,
                          color: Colors.grey.shade700,
                        ),
                      ),
                      Text(
                        '${_cartTotal.toStringAsFixed(3)} د.ت',
                        style: const TextStyle(
                          fontSize: 21,
                          fontWeight: FontWeight.w800,
                          color: Color(0xff147d60),
                        ),
                      ),
                    ],
                  ),
                ),
                FilledButton.icon(
                  onPressed: (_submitting || !canSell || _cartItemCount == 0)
                      ? null
                      : _submitAndConfirmSale,
                  icon: _submitting
                      ? const SizedBox(
                          width: 18,
                          height: 18,
                          child: CircularProgressIndicator(
                            strokeWidth: 2,
                            color: Colors.white,
                          ),
                        )
                      : const Icon(Icons.check_circle_outline),
                  label: Text(
                    _submitting
                        ? 'جارٍ التأكيد...'
                        : isBL
                            ? 'تأكيد BL'
                            : 'تأكيد الفاتورة',
                  ),
                  style: FilledButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      horizontal: 20,
                      vertical: 14,
                    ),
                  ),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
