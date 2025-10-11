import 'dart:io' show Platform;
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show PlatformException;

// Packages
import 'package:sunmi_printer_plus/sunmi_printer_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';

void main() => runApp(const MyApp());

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Sunmi Invoice Demo (4.1.1)',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      home: const InvoicePage(),
    );
  }
}

/// Simple log buffer to show live logs on screen and in console
class LogBuffer extends ChangeNotifier {
  final List<String> _lines = [];
  List<String> get lines => List.unmodifiable(_lines);

  void add(String msg) {
    final ts = DateTime.now().toIso8601String();
    final line = "[$ts] $msg";
    _lines.add(line);
    debugPrint(line);
    notifyListeners();
  }

  void clear() {
    _lines.clear();
    notifyListeners();
  }
}

class InvoicePage extends StatefulWidget {
  const InvoicePage({super.key});
  @override
  State<InvoicePage> createState() => _InvoicePageState();
}

class _InvoicePageState extends State<InvoicePage> {
  final LogBuffer _log = LogBuffer();
  PrinterStatus? _status;
  bool get _ready => _status == PrinterStatus.READY;
  bool _isSunmi = false;

  @override
  void initState() {
    super.initState();
    _bootstrap();
  }

  Future<void> _bootstrap() async {
    _log.add('App started. Platform: ${Platform.operatingSystem}');
    await _detectDevice();
    await _ensurePermissions();

    // Defer native calls until first frame to avoid the configPrinter race
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      _log.add('First frame rendered; scheduling printer check…');
      await Future.delayed(const Duration(milliseconds: 300)); // tiny grace
      if (_isSunmi) {
        await _checkPrinter(); // uses retry wrapper internally
      } else {
        _status = PrinterStatus.OFFLINE;
        if (mounted) setState(() {});
        final msg =
            'This device is not a Sunmi terminal; built-in Sunmi printer is unavailable.';
        _log.add(msg);
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
        }
      }
    });
  }

  // Detect whether we’re on a Sunmi terminal
  Future<void> _detectDevice() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final m = (info.manufacturer ?? '').toUpperCase();
      final b = (info.brand ?? '').toUpperCase();
      final model = info.model ?? '';
      _isSunmi = m.contains('SUNMI') || b.contains('SUNMI');
      _log.add('Device: manufacturer=$m brand=$b model=$model -> isSunmi=$_isSunmi');
    } catch (e) {
      _log.add('device_info_plus failed: $e');
      _isSunmi = false;
    }
  }

  /// Optional: request helpful permissions (Bluetooth scan/connect, location).
  /// Built-in Sunmi printer usually works without these; we handle denials gracefully.
  Future<void> _ensurePermissions() async {
    if (!Platform.isAndroid) {
      _log.add('Non-Android platform; skipping permission checks.');
      return;
    }
    try {
      _log.add('Requesting permissions (BT scan/connect, location)…');
      final reqs = <Permission>[
        // If you don’t use external Bluetooth printers/scanners, you can remove these:
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
        // If you load images from storage to print, add: Permission.storage,
      ];
      final statuses = await reqs.request();
      statuses.forEach((perm, status) {
        _log.add('Permission $perm -> $status');
      });

      final permanentlyDenied = statuses.entries
          .where((e) => e.value.isPermanentlyDenied)
          .map((e) => e.key.toString())
          .toList();

      if (permanentlyDenied.isNotEmpty && mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              'Permissions permanently denied: ${permanentlyDenied.join(", ")}. '
                  'Open settings if printing features fail.',
            ),
            action: SnackBarAction(label: 'Settings', onPressed: openAppSettings),
            duration: const Duration(seconds: 6),
          ),
        );
      }
    } catch (e) {
      _log.add('Permission check failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Permission check failed: $e')),
        );
      }
    }
  }

  /// Retry wrapper that waits for the native plugin to finish binding.
  /// Fixes: "lateinit property configPrinter has not been initialized".
  Future<T?> _withPrinterReady<T>(Future<T> Function() action) async {
    const maxAttempts = 8; // slightly longer for slow ROMs
    int attempt = 0;
    while (true) {
      attempt++;
      try {
        return await action();
      } on PlatformException catch (e) {
        final msg = e.message ?? '';
        final details = e.details?.toString() ?? '';
        final combined = '$msg $details';

        final notReady = combined.contains('configPrinter has not been initialized');

        if (notReady && attempt < maxAttempts) {
          final delayMs = 200 * (1 << (attempt - 1)); // 200,400,800,1600,3200,6400…
          _log.add('Plugin not ready (attempt $attempt). Retrying in ${delayMs}ms…');
          await Future.delayed(Duration(milliseconds: delayMs));
          continue;
        }

        _log.add('Printer not ready after $attempt attempts: $combined');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(content: Text('Printer not ready: $msg')),
          );
        }
        rethrow; // let caller handle UI state
      } catch (e) {
        _log.add('Unexpected error in _withPrinterReady: $e');
        rethrow;
      }
    }
  }

  /// Throws if plugin isn’t ready; the retry wrapper will catch and backoff.
  Future<void> _fetchAndUpdatePrinterStatus() async {
    if (!Platform.isAndroid) {
      _status = PrinterStatus.OFFLINE;
      _log.add('Non-Android; status=OFFLINE');
      if (mounted) setState(() {});
      return;
    }

    _log.add('Fetching printer status & device info…');

    final statusStr = await SunmiConfig.getStatus(); // may throw if not ready
    _log.add('SunmiConfig.getStatus() = $statusStr');

    _status = PrinterStatus.values.firstWhere(
          (e) => e.name == statusStr,
      orElse: () => PrinterStatus.UNKNOWN,
    );

    final id = await SunmiConfig.getId();
    final type = await SunmiConfig.getType();
    final version = await SunmiConfig.getVersion();
    final paper = await SunmiConfig.getPaper();

    _log
      ..add('Device ID: $id')
      ..add('Device Type: $type')
      ..add('Firmware/Service Version: $version')
      ..add('Paper Width: $paper');

    if (mounted) {
      setState(() {});
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(content: Text('Printer status: ${_status?.name ?? 'UNKNOWN'}')),
      );
    }
  }

  /// Public check that uses the retry wrapper and shows friendly UI errors.
  Future<void> _checkPrinter() async {
    _log.add('Checking Sunmi printer status…');
    try {
      await _withPrinterReady(_fetchAndUpdatePrinterStatus);
    } on PlatformException catch (e) {
      _status = PrinterStatus.UNKNOWN;
      _log.add('Printer status check failed (PlatformException): ${e.message}');
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Printer status check failed: ${e.message}')),
        );
      }
    } catch (e) {
      _status = PrinterStatus.UNKNOWN;
      _log.add('Printer status check failed: $e');
      if (mounted) {
        setState(() {});
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Printer status check failed: $e')),
        );
      }
    }
  }

  Future<void> _printInvoice() async {
    _log.add('Print button pressed.');
    if (!_isSunmi) {
      final msg = 'This device is not a Sunmi terminal.';
      _log.add(msg);
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
      }
      return;
    }

    try {
      await _withPrinterReady(() async {
        if (!_ready) {
          _log.add('Printer not READY; aborting print.');
          if (mounted) {
            ScaffoldMessenger.of(context).showSnackBar(
              const SnackBar(content: Text('Printer not ready')),
            );
          }
          return;
        }

        _log.add('Starting invoice print…');

        // ====== Header ======
        await SunmiPrinter.printText(
          'The Byte Bistro',
          style: SunmiTextStyle(
            align: SunmiPrintAlign.CENTER,
            bold: true,
            fontSize: 36,
          ),
        );
        await SunmiPrinter.printText(
          '☎ 021-1234567\n123 Food Street, Karachi\n',
          style: SunmiTextStyle(align: SunmiPrintAlign.CENTER),
        );
        await SunmiPrinter.line();

        // ====== Meta ======
        final now = DateTime.now();
        final dateStr =
            '${now.year}-${now.month.toString().padLeft(2, '0')}-${now.day.toString().padLeft(2, '0')} '
            '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';

        await SunmiPrinter.printText('Invoice #: INV-2025-0101');
        await SunmiPrinter.printText('Date: $dateStr');
        await SunmiPrinter.printText('Server: Ahsan');
        await SunmiPrinter.line();

        // ====== Items (widths must sum to 12) ======
        Future<void> row(String name, String qty, String amt) => SunmiPrinter.printRow(
          cols: [
            SunmiColumn(text: name, width: 7, style: SunmiTextStyle()),
            SunmiColumn(text: qty,  width: 2, style: SunmiTextStyle(align: SunmiPrintAlign.RIGHT)),
            SunmiColumn(text: amt,  width: 3, style: SunmiTextStyle(align: SunmiPrintAlign.RIGHT)),
          ],
        );

        await row('Chicken Biryani', 'x2', '900.00');
        await row('Beef Burger', 'x1', '700.00');
        await row('Fresh Lime', 'x3', '540.00');

        await SunmiPrinter.line();

        Future<void> total(String label, String val, {bool bold = false}) =>
            SunmiPrinter.printRow(
              cols: [
                SunmiColumn(text: label, width: 9, style: SunmiTextStyle(bold: bold)),
                SunmiColumn(
                  text: val,
                  width: 3,
                  style: SunmiTextStyle(align: SunmiPrintAlign.RIGHT, bold: bold),
                ),
              ],
            );

        await total('Subtotal', '2,140.00');
        await total('Tax (13%)', '278.20');
        await total('Service (5%)', '107.00');
        await SunmiPrinter.line();
        await total('Grand Total', '2,525.20', bold: true);

        await SunmiPrinter.lineWrap(1);
        await SunmiPrinter.printText(
          'Thank you for dining with us!',
          style: SunmiTextStyle(align: SunmiPrintAlign.CENTER),
        );

        await SunmiPrinter.printQRCode(
          'https://example.com/order/INV-2025-0101',
          style: SunmiQrcodeStyle(qrcodeSize: 4, align: SunmiPrintAlign.CENTER),
        );

        await SunmiPrinter.lineWrap(2);
        await SunmiPrinter.cutPaper();

        _log.add('Invoice printed successfully.');
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            const SnackBar(content: Text('Printed successfully')),
          );
        }
      });
    } catch (e) {
      _log.add('Print failed: $e');
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text('Print failed: $e')),
        );
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final statusLabel = _isSunmi
        ? (_status?.name ?? 'Checking…')
        : 'Not a Sunmi device';

    return Scaffold(
      appBar: AppBar(
        title: const Text('Sunmi Printer — Invoice Demo'),
        actions: [
          IconButton(
            tooltip: 'Clear logs',
            onPressed: _log.clear,
            icon: const Icon(Icons.clear_all),
          ),
        ],
      ),
      body: Column(
        children: [
          ListTile(
            leading: Icon(
              (_ready && _isSunmi) ? Icons.print : Icons.print_disabled,
              color: (_ready && _isSunmi) ? Colors.green : Colors.red,
            ),
            title: Text('Status: $statusLabel'),
            subtitle: Text(_isSunmi
                ? 'Sunmi built-in printer (Android only)'
                : 'Built-in Sunmi printer not available on this device'),
            trailing: IconButton(
              tooltip: 'Re-check',
              icon: const Icon(Icons.refresh),
              onPressed: _isSunmi ? () async => _checkPrinter() : null,
            ),
          ),
          const Divider(height: 0),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            child: Row(
              children: [
                Expanded(
                  child: FilledButton.icon(
                    onPressed: (_ready && _isSunmi) ? _printInvoice : null,
                    icon: const Icon(Icons.receipt_long),
                    label: Text(_isSunmi ? 'Print Invoice' : 'Not a Sunmi device'),
                  ),
                ),
              ],
            ),
          ),
          const Divider(height: 0),
          // Live log viewer
          Expanded(
            child: AnimatedBuilder(
              animation: _log,
              builder: (context, _) {
                final lines = _log.lines;
                return ListView.separated(
                  padding: const EdgeInsets.all(12),
                  itemCount: lines.length,
                  separatorBuilder: (_, __) => const SizedBox(height: 6),
                  itemBuilder: (context, i) => Text(
                    lines[i],
                    style: const TextStyle(fontFamily: 'monospace', fontSize: 12),
                  ),
                );
              },
            ),
          ),
        ],
      ),
    );
  }
}
