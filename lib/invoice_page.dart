import 'package:flutter/material.dart';
import 'package:get/get.dart';
import 'printer_controller.dart';

class InvoicePage extends GetView<PrinterController> {
  const InvoicePage({super.key});

  @override
  Widget build(BuildContext context) {
    return GetBuilder<PrinterController>(
      builder: (c) {
        final statusLabel =
        c.isSunmi ? (c.status?.name ?? 'Checking…') : 'Not a Sunmi device';

        return Scaffold(
          appBar: AppBar(
            title: const Text('Sunmi Printer — Invoice Demo'),
            actions: [
              IconButton(
                tooltip: 'Clear logs',
                onPressed: () => c.logs.clear(),
                icon: const Icon(Icons.clear_all),
              ),
            ],
          ),
          body: Column(
            children: [
              ListTile(
                leading: Icon(
                  (c.ready && c.isSunmi) ? Icons.print : Icons.print_disabled,
                  color: (c.ready && c.isSunmi) ? Colors.green : Colors.red,
                ),
                title: Text('Status: $statusLabel'),
                subtitle: Text(
                  c.isSunmi
                      ? 'Sunmi built-in printer (Android only)'
                      : 'Built-in Sunmi printer not available on this device',
                ),
                trailing: IconButton(
                  tooltip: 'Re-check',
                  icon: const Icon(Icons.refresh),
                  onPressed: c.isSunmi ? () async => c.checkPrinter() : null,
                ),
              ),
              const Divider(height: 0),
              Padding(
                padding:
                const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                child: Row(
                  children: [
                    Expanded(
                      child: FilledButton.icon(
                        onPressed:
                        (c.ready && c.isSunmi) ? c.printInvoice : null,
                        icon: const Icon(Icons.receipt_long),
                        label: Text(
                          c.isSunmi ? 'Print Invoice' : 'Not a Sunmi device',
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const Divider(height: 0),

              // Live log viewer
              Expanded(
                child: Obx(() {
                  final lines = c.logs;
                  return ListView.separated(
                    padding: const EdgeInsets.all(12),
                    itemCount: lines.length,
                    separatorBuilder: (_, __) => const SizedBox(height: 6),
                    itemBuilder: (context, i) => Text(
                      lines[i],
                      style: const TextStyle(
                        fontFamily: 'monospace',
                        fontSize: 12,
                      ),
                    ),
                  );
                }),
              ),
            ],
          ),
        );
      },
    );
  }
}
