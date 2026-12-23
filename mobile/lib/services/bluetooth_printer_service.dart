import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:flutter/services.dart';
import 'package:image/image.dart' as img;
import 'package:esc_pos_utils_plus/esc_pos_utils_plus.dart';
import 'package:flutter/material.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:print_bluetooth_thermal/print_bluetooth_thermal.dart';
import 'package:shared_preferences/shared_preferences.dart';

class SaleReceiptItem {
  final String name;
  final double quantity;
  final double unitPrice;
  final double lineTotal;

  const SaleReceiptItem({
    required this.name,
    required this.quantity,
    required this.unitPrice,
    required this.lineTotal,
  });
}

class SaleReceiptData {
  final String docType; // 'BL' or 'FACTURE'
  final String docNumber;
  final DateTime soldAt;
  final String customerName;
  final String? customerArea;
  final String driverName;
  final List<SaleReceiptItem> items;
  final double total;

  const SaleReceiptData({
    required this.docType,
    required this.docNumber,
    required this.soldAt,
    required this.customerName,
    this.customerArea,
    required this.driverName,
    required this.items,
    required this.total,
  });
}

class BluetoothPrinterService extends ChangeNotifier {
  BluetoothPrinterService._();
  static final BluetoothPrinterService instance = BluetoothPrinterService._();

  static const _savedMacKey = 'toucan_bt_printer_mac_v1';
  static const _savedNameKey = 'toucan_bt_printer_name_v1';

  String? _savedMac;
  String? _savedName;
  bool _isConnected = false;
  bool _isBusy = false;
  List<BluetoothInfo> _pairedDevices = [];

  String? get savedMac => _savedMac;
  String? get savedName => _savedName;
  bool get hasSavedPrinter => _savedMac != null && _savedMac!.isNotEmpty;
  bool get isConnected => _isConnected;
  bool get isBusy => _isBusy;
  List<BluetoothInfo> get pairedDevices => _pairedDevices;

  Future<void> initialize() async {
    final prefs = await SharedPreferences.getInstance();
    _savedMac = prefs.getString(_savedMacKey);
    _savedName = prefs.getString(_savedNameKey);
    try {
      _isConnected = await PrintBluetoothThermal.connectionStatus;
    } catch (_) {
      _isConnected = false;
    }
    notifyListeners();
  }

  Future<bool> requestBluetoothPermissions() async {
    try {
      final statuses = await [
        Permission.bluetoothConnect,
        Permission.bluetoothScan,
        Permission.locationWhenInUse,
      ].request();

      final connectGranted =
          statuses[Permission.bluetoothConnect]?.isGranted ?? true;
      final scanGranted = statuses[Permission.bluetoothScan]?.isGranted ?? true;
      return connectGranted || scanGranted;
    } catch (_) {
      return true;
    }
  }

  Future<List<BluetoothInfo>> scanPairedDevices() async {
    _isBusy = true;
    notifyListeners();
    try {
      await requestBluetoothPermissions();
      final devices = await PrintBluetoothThermal.pairedBluetooths;
      _pairedDevices = devices;
      _isConnected = await PrintBluetoothThermal.connectionStatus;
      return devices;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  Future<bool> selectAndConnect(BluetoothInfo device) async {
    _isBusy = true;
    notifyListeners();
    try {
      await requestBluetoothPermissions();
      final mac = device.macAdress;
      final connected =
          await PrintBluetoothThermal.connect(macPrinterAddress: mac);
      if (connected) {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(_savedMacKey, mac);
        await prefs.setString(_savedNameKey, device.name);
        _savedMac = mac;
        _savedName = device.name;
        _isConnected = true;
      } else {
        _isConnected = false;
      }
      return connected;
    } finally {
      _isBusy = false;
      notifyListeners();
    }
  }

  Future<void> disconnect() async {
    try {
      await PrintBluetoothThermal.disconnect;
    } catch (_) {}
    _isConnected = false;
    notifyListeners();
  }

  Future<bool> ensureConnected() async {
    await requestBluetoothPermissions();
    final active = await PrintBluetoothThermal.connectionStatus;
    if (active) {
      _isConnected = true;
      notifyListeners();
      return true;
    }
    if (_savedMac == null || _savedMac!.isEmpty) {
      _isConnected = false;
      notifyListeners();
      return false;
    }
    final ok =
        await PrintBluetoothThermal.connect(macPrinterAddress: _savedMac!);
    _isConnected = ok;
    notifyListeners();
    return ok;
  }

  /// Prints a formatted 80mm (48-char width) ESC/POS BL or Facture receipt.
  Future<bool> printSaleReceipt(SaleReceiptData receipt) async {
    final connected = await ensureConnected();
    if (!connected) {
      throw Exception(
        'الطابعة غير متصلة. يرجى اختيار الطابعة من أيقونة البلوتوث أولاً.',
      );
    }

    final profile = await CapabilityProfile.load();
    final generator = Generator(PaperSize.mm80, profile);
    final bytes = <int>[];

    final isBL = receipt.docType.toUpperCase() == 'BL';
    final docHeader = isBL ? 'BON DE LIVRAISON (BL)' : 'FACTURE';

    // Header
    bytes.addAll(
      generator.text(
        'TOUCAN DISTRIBUTION',
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size2,
        ),
      ),
    );
    bytes.addAll(
      generator.text(
        docHeader,
        styles: const PosStyles(
          align: PosAlign.center,
          bold: true,
          height: PosTextSize.size2,
          width: PosTextSize.size1,
        ),
      ),
    );
    bytes.addAll(generator.hr(ch: '='));

    // Metadata
    bytes.addAll(generator.text('Date    : ${_formatDate(receipt.soldAt)}'));
    bytes.addAll(
      generator.text('Doc N.  : #${_asciiSafe(receipt.docNumber)}'),
    );
    bytes.addAll(
      generator.text('Client  : ${_asciiSafe(receipt.customerName)}'),
    );
    if (receipt.customerArea != null &&
        receipt.customerArea!.trim().isNotEmpty) {
      bytes.addAll(
        generator.text('Zone    : ${_asciiSafe(receipt.customerArea!)}'),
      );
    }
    bytes.addAll(
      generator.text('Livreur : ${_asciiSafe(receipt.driverName)}'),
    );
    bytes.addAll(generator.hr());

    // Itemized table header (80mm = 48 chars across 12 grid columns)
    bytes.addAll(
      generator.row([
        PosColumn(
          text: 'Article',
          width: 5,
          styles: const PosStyles(bold: true),
        ),
        PosColumn(
          text: 'Qte',
          width: 2,
          styles: const PosStyles(bold: true, align: PosAlign.right),
        ),
        PosColumn(
          text: 'P.U',
          width: 2,
          styles: const PosStyles(bold: true, align: PosAlign.right),
        ),
        PosColumn(
          text: 'Total',
          width: 3,
          styles: const PosStyles(bold: true, align: PosAlign.right),
        ),
      ]),
    );
    bytes.addAll(generator.hr());

    // Item rows
    for (final item in receipt.items) {
      final qtyStr = item.quantity == item.quantity.roundToDouble()
          ? item.quantity.toInt().toString()
          : item.quantity.toStringAsFixed(2);
      bytes.addAll(
        generator.row([
          PosColumn(
            text: _truncate(_asciiSafe(item.name), 19),
            width: 5,
          ),
          PosColumn(
            text: qtyStr,
            width: 2,
            styles: const PosStyles(align: PosAlign.right),
          ),
          PosColumn(
            text: item.unitPrice.toStringAsFixed(3),
            width: 2,
            styles: const PosStyles(align: PosAlign.right),
          ),
          PosColumn(
            text: item.lineTotal.toStringAsFixed(3),
            width: 3,
            styles: const PosStyles(align: PosAlign.right),
          ),
        ]),
      );
    }

    bytes.addAll(generator.hr());

    // Grand total
    bytes.addAll(
      generator.row([
        PosColumn(
          text: 'TOTAL NET (TND)',
          width: 6,
          styles: const PosStyles(bold: true, height: PosTextSize.size2),
        ),
        PosColumn(
          text: '${receipt.total.toStringAsFixed(3)} TND',
          width: 6,
          styles: const PosStyles(
            bold: true,
            align: PosAlign.right,
            height: PosTextSize.size2,
          ),
        ),
      ]),
    );

    bytes.addAll(generator.hr(ch: '='));

    // Signature lines (essential for BL & delivery confirmation)
    bytes.addAll(generator.feed(1));
    bytes.addAll(
      generator.row([
        PosColumn(
          text: 'Signature Client',
          width: 6,
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
        PosColumn(
          text: 'Signature Livreur',
          width: 6,
          styles: const PosStyles(align: PosAlign.center, bold: true),
        ),
      ]),
    );
    bytes.addAll(generator.feed(2));
    bytes.addAll(
      generator.row([
        PosColumn(
          text: '....................',
          width: 6,
          styles: const PosStyles(align: PosAlign.center),
        ),
        PosColumn(
          text: '....................',
          width: 6,
          styles: const PosStyles(align: PosAlign.center),
        ),
      ]),
    );

    bytes.addAll(generator.feed(1));
    bytes.addAll(
      generator.text(
        'Merci pour votre confiance',
        styles: const PosStyles(align: PosAlign.center),
      ),
    );
    bytes.addAll(generator.feed(3));
    bytes.addAll(generator.cut());

    return PrintBluetoothThermal.writeBytes(bytes);
  }

  Future<bool> printTestPage() async {
    return printSaleReceipt(
      SaleReceiptData(
        docType: 'BL',
        docNumber: 'TEST0001',
        soldAt: DateTime.now(),
        customerName: 'Client Test',
        customerArea: 'Tunis',
        driverName: 'Chauffeur Test',
        items: const [
          SaleReceiptItem(
            name: 'Eau Minerale 1.5L',
            quantity: 2,
            unitPrice: 1.250,
            lineTotal: 2.500,
          ),
        ],
        total: 2.500,
      ),
    );
  }

  String _formatDate(DateTime dt) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}';
  }

  String _truncate(String s, int maxLen) {
    if (s.length <= maxLen) return s;
    return '${s.substring(0, maxLen - 1)}.';
  }

  /// Normalizes accented Latin text and strips unsupported non-ASCII characters
  /// so ESC/POS Latin1 encoding never throws on Arabic/Unicode database strings.
  String _asciiSafe(String input) {
    const map = {
      'à': 'a', 'á': 'a', 'â': 'a', 'ä': 'a',
      'À': 'A', 'Á': 'A', 'Â': 'A', 'Ä': 'A',
      'è': 'e', 'é': 'e', 'ê': 'e', 'ë': 'e',
      'È': 'E', 'É': 'E', 'Ê': 'E', 'Ë': 'E',
      'ì': 'i', 'í': 'i', 'î': 'i', 'ï': 'i',
      'Ì': 'I', 'Í': 'I', 'Î': 'I', 'Ï': 'I',
      'ò': 'o', 'ó': 'o', 'ô': 'o', 'ö': 'o',
      'Ò': 'O', 'Ó': 'O', 'Ô': 'O', 'Ö': 'O',
      'ù': 'u', 'ú': 'u', 'û': 'u', 'ü': 'u',
      'Ù': 'U', 'Ú': 'U', 'Û': 'U', 'Ü': 'U',
      'ç': 'c', 'Ç': 'C', '°': 'o',
    };
    final sb = StringBuffer();
    for (final rune in input.runes) {
      final ch = String.fromCharCode(rune);
      if (map.containsKey(ch)) {
        sb.write(map[ch]);
      } else if (rune >= 32 && rune <= 126) {
        sb.write(ch);
      } else if (ch == '\n' || ch == '\r' || ch == '\t') {
        sb.write(' ');
      }
    }
    final cleaned = sb.toString().replaceAll(RegExp(r'\s+'), ' ').trim();
    return cleaned.isEmpty ? '-' : cleaned;
  }

  Future<void> showPrinterPickerDialog(BuildContext context) async {
    await scanPairedDevices();
    if (!context.mounted) return;

    await showDialog<void>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          return AlertDialog(
            title: const Row(
              children: [
                Icon(Icons.print, color: Color(0xff147d60)),
                SizedBox(width: 8),
                Expanded(child: Text('إعدادات الطابعة الحرارية (80mm)')),
              ],
            ),
            content: SizedBox(
              width: double.maxFinite,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  if (hasSavedPrinter)
                    Container(
                      padding: const EdgeInsets.all(10),
                      margin: const EdgeInsets.only(bottom: 10),
                      decoration: BoxDecoration(
                        color: _isConnected
                            ? Colors.green.shade50
                            : Colors.amber.shade50,
                        borderRadius: BorderRadius.circular(10),
                      ),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            'الطابعة المحفوظة: ${_savedName ?? _savedMac}',
                            style: const TextStyle(fontWeight: FontWeight.bold),
                          ),
                          Text(
                            'الحالة: ${_isConnected ? 'متصلة' : 'غير متصلة حالياً'} ($_savedMac)',
                            style: const TextStyle(fontSize: 12),
                          ),
                        ],
                      ),
                    ),
                  Row(
                    children: [
                      const Expanded(
                        child: Text(
                          'الأجهزة المقترنة بالبلوتوث:',
                          style: TextStyle(fontWeight: FontWeight.bold),
                        ),
                      ),
                      TextButton.icon(
                        onPressed: _isBusy
                            ? null
                            : () async {
                                await scanPairedDevices();
                                setModalState(() {});
                              },
                        icon: const Icon(Icons.refresh, size: 18),
                        label: const Text('تحديث'),
                      ),
                    ],
                  ),
                  if (_isBusy)
                    const Padding(
                      padding: EdgeInsets.all(16),
                      child: Center(child: CircularProgressIndicator()),
                    )
                  else if (_pairedDevices.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        'لا توجد أجهزة بلوتوث مقترنة. قم بإقران الطابعة من إعدادات البلوتوث في الهاتف أولاً.',
                        style: TextStyle(fontSize: 13),
                      ),
                    )
                  else
                    ConstrainedBox(
                      constraints: const BoxConstraints(maxHeight: 240),
                      child: ListView.builder(
                        shrinkWrap: true,
                        itemCount: _pairedDevices.length,
                        itemBuilder: (_, idx) {
                          final dev = _pairedDevices[idx];
                          final isSelected = dev.macAdress == _savedMac;
                          return ListTile(
                            dense: true,
                            leading: Icon(
                              Icons.bluetooth,
                              color: isSelected
                                  ? const Color(0xff147d60)
                                  : Colors.grey,
                            ),
                            title: Text(
                              dev.name.isEmpty ? 'طابعة بلوتوث' : dev.name,
                            ),
                            subtitle: Text(dev.macAdress),
                            trailing: isSelected && _isConnected
                                ? const Icon(Icons.check_circle,
                                    color: Colors.green)
                                : const Text('اتصال'),
                            onTap: () async {
                              final ok = await selectAndConnect(dev);
                              setModalState(() {});
                              if (ctx.mounted) {
                                ScaffoldMessenger.of(ctx).showSnackBar(
                                  SnackBar(
                                    content: Text(
                                      ok
                                          ? 'تم الاتصال بالطابعة ${dev.name}'
                                          : 'تعذر الاتصال بالطابعة ${dev.name}',
                                    ),
                                  ),
                                );
                              }
                            },
                          );
                        },
                      ),
                    ),
                ],
              ),
            ),
            actions: [
              if (hasSavedPrinter)
                TextButton(
                  onPressed: _isBusy
                      ? null
                      : () async {
                          try {
                            final ok = await printTestPage();
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(
                                  content: Text(
                                    ok
                                        ? 'تم إرسال صفحة الاختبار'
                                        : 'فشلت الطباعة التجريبية',
                                  ),
                                ),
                              );
                            }
                          } catch (e) {
                            if (ctx.mounted) {
                              ScaffoldMessenger.of(ctx).showSnackBar(
                                SnackBar(content: Text('$e')),
                              );
                            }
                          }
                        },
                  child: const Text('طباعة تجريبية'),
                ),
              FilledButton(
                onPressed: () => Navigator.pop(ctx),
                child: const Text('إغلاق'),
              ),
            ],
          );
        },
      ),
    );
  }
}



