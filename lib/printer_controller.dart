import 'dart:io' show Platform;
import 'package:get/get.dart';
import 'package:flutter/scheduler.dart' show SchedulerBinding;
import 'package:flutter/services.dart' show PlatformException;

// Packages
import 'package:sunmi_printer_plus/sunmi_printer_plus.dart';
import 'package:permission_handler/permission_handler.dart';
import 'package:device_info_plus/device_info_plus.dart';

class PrinterController extends GetxController {
  /// Live log buffer
  final RxList<String> logs = <String>[].obs;

  /// Printer status and device flags
  PrinterStatus? status;
  bool get ready => status == PrinterStatus.READY;
  bool isSunmi = false;

  /// UI helpers ---------------------------------------------------------------

  void _log(String msg) {
    final ts = DateTime.now().toIso8601String();
    final line = "[$ts] $msg";
    logs.add(line);
    // also print to console for devs
    // ignore: avoid_print
    print(line);
  }

  void _snack(String title, String message) {
    Get.snackbar(title, message, duration: const Duration(seconds: 3));
  }

  /// Lifecycle ----------------------------------------------------------------

  @override
  void onInit() {
    super.onInit();
    _bootstrap();
  }

  /// after first frame, do the native check to avoid races
  @override
  void onReady() {
    super.onReady();
    SchedulerBinding.instance.addPostFrameCallback((_) async {
      _log('First frame rendered; scheduling printer check…');
      await Future.delayed(const Duration(milliseconds: 300));
      if (isSunmi) {
        await checkPrinter();
      } else {
        status = PrinterStatus.OFFLINE;
        update();
        final msg =
            'This device is not a Sunmi terminal; built-in Sunmi printer is unavailable.';
        _log(msg);
        _snack('Printer', msg);
      }
    });
  }

  /// Bootstrap: device detect + permissions
  Future<void> _bootstrap() async {
    _log('App started. Platform: ${Platform.operatingSystem}');
    await _detectDevice();
    await _ensurePermissions();
  }

  // Detect whether we’re on a Sunmi terminal
  Future<void> _detectDevice() async {
    if (!Platform.isAndroid) return;
    try {
      final info = await DeviceInfoPlugin().androidInfo;
      final m = (info.manufacturer ?? '').toUpperCase();
      final b = (info.brand ?? '').toUpperCase();
      final model = info.model ?? '';
      isSunmi = m.contains('SUNMI') || b.contains('SUNMI');
      _log('Device: manufacturer=$m brand=$b model=$model -> isSunmi=$isSunmi');
    } catch (e) {
      _log('device_info_plus failed: $e');
      isSunmi = false;
    }
  }

  /// Optional: request helpful permissions (Bluetooth scan/connect, location).
  Future<void> _ensurePermissions() async {
    if (!Platform.isAndroid) {
      _log('Non-Android platform; skipping permission checks.');
      return;
    }
    try {
      _log('Requesting permissions (BT scan/connect, location)…');
      final reqs = <Permission>[
        Permission.bluetoothScan,
        Permission.bluetoothConnect,
        Permission.locationWhenInUse,
        // If you load images from storage to print, add: Permission.storage,
      ];
      final statuses = await reqs.request();
      statuses.forEach((perm, status) {
        _log('Permission $perm -> $status');
      });

      final permanentlyDenied = statuses.entries
          .where((e) => e.value.isPermanentlyDenied)
          .map((e) => e.key.toString())
          .toList();

      if (permanentlyDenied.isNotEmpty) {
        _snack(
          'Permissions',
          'Permanently denied: ${permanentlyDenied.join(", ")}. Open settings if printing fails.',
        );
      }
    } catch (e) {
      _log('Permission check failed: $e');
      _snack('Permissions', 'Check failed: $e');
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

        final notReady =
        combined.contains('configPrinter has not been initialized');

        if (notReady && attempt < maxAttempts) {
          final delayMs =
              200 * (1 << (attempt - 1)); // 200,400,800,1600,3200,6400…
          _log('Plugin not ready (attempt $attempt). Retrying in ${delayMs}ms…');
          await Future.delayed(Duration(milliseconds: delayMs));
          continue;
        }

        _log('Printer not ready after $attempt attempts: $combined');
        _snack('Printer', 'Not ready: $msg');
        rethrow; // let caller handle state
      } catch (e) {
        _log('Unexpected error in _withPrinterReady: $e');
        rethrow;
      }
    }
  }

  /// Throws if plugin isn’t ready; the retry wrapper will catch and backoff.
  Future<void> _fetchAndUpdatePrinterStatus() async {
    if (!Platform.isAndroid) {
      status = PrinterStatus.OFFLINE;
      _log('Non-Android; status=OFFLINE');
      update();
      return;
    }

    _log('Fetching printer status & device info…');

    final statusStr = await SunmiConfig.getStatus(); // may throw if not ready
    _log('SunmiConfig.getStatus() = $statusStr');

    status = PrinterStatus.values.firstWhere(
          (e) => e.name == statusStr,
      orElse: () => PrinterStatus.UNKNOWN,
    );

    final id = await SunmiConfig.getId();
    final type = await SunmiConfig.getType();
    final version = await SunmiConfig.getVersion();
    final paper = await SunmiConfig.getPaper();

    _log('Device ID: $id');
    _log('Device Type: $type');
    _log('Firmware/Service Version: $version');
    _log('Paper Width: $paper');

    update();
    _snack('Printer', 'Status: ${status?.name ?? 'UNKNOWN'}');
  }

  /// Public check that uses the retry wrapper and shows friendly UI errors.
  Future<void> checkPrinter() async {
    _log('Checking Sunmi printer status…');
    try {
      await _withPrinterReady(_fetchAndUpdatePrinterStatus);
    } on PlatformException catch (e) {
      status = PrinterStatus.UNKNOWN;
      _log('Printer status check failed (PlatformException): ${e.message}');
      update();
      _snack('Printer', 'Status check failed: ${e.message}');
    } catch (e) {
      status = PrinterStatus.UNKNOWN;
      _log('Printer status check failed: $e');
      update();
      _snack('Printer', 'Status check failed: $e');
    }
  }

  Future<void> printInvoice() async {
    _log('Print button pressed.');
    if (!isSunmi) {
      final msg = 'This device is not a Sunmi terminal.';
      _log(msg);
      _snack('Printer', msg);
      return;
    }

    try {
      await _withPrinterReady(() async {
        if (!ready) {
          _log('Printer not READY; aborting print.');
          _snack('Printer', 'Printer not ready');
          return;
        }

        _log('Starting invoice print…');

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
        Future<void> row(String name, String qty, String amt) =>
            SunmiPrinter.printRow(
              cols: [
                SunmiColumn(text: name, width: 7, style: SunmiTextStyle()),
                SunmiColumn(
                  text: qty,
                  width: 2,
                  style:
                  SunmiTextStyle(align: SunmiPrintAlign.RIGHT),
                ),
                SunmiColumn(
                  text: amt,
                  width: 3,
                  style:
                  SunmiTextStyle(align: SunmiPrintAlign.RIGHT),
                ),
              ],
            );

        await row('Chicken Biryani', 'x2', '900.00');
        await row('Beef Burger', 'x1', '700.00');
        await row('Fresh Lime', 'x3', '540.00');

        await SunmiPrinter.line();

        Future<void> total(String label, String val, {bool bold = false}) =>
            SunmiPrinter.printRow(
              cols: [
                SunmiColumn(
                  text: label,
                  width: 9,
                  style: SunmiTextStyle(bold: bold),
                ),
                SunmiColumn(
                  text: val,
                  width: 3,
                  style: SunmiTextStyle(
                    align: SunmiPrintAlign.RIGHT,
                    bold: bold,
                  ),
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
          style:
          SunmiQrcodeStyle(qrcodeSize: 4, align: SunmiPrintAlign.CENTER),
        );

        await SunmiPrinter.lineWrap(2);
        await SunmiPrinter.cutPaper();

        _log('Invoice printed successfully.');
        _snack('Printer', 'Printed successfully');
      });
    } catch (e) {
      _log('Print failed: $e');
      _snack('Printer', 'Print failed: $e');
    }
  }
}
