import 'package:flutter/material.dart';
import 'package:get/get.dart';

import 'invoice_page.dart';
import 'printer_controller.dart';

void main() {
  runApp(const MyApp());
}

class PrinterBinding extends Bindings {
   PrinterBinding();

  @override
  void dependencies() {
    Get.put(PrinterController(), permanent: true);
  }
}

class MyApp extends StatelessWidget {
  const MyApp({super.key});
  @override
  Widget build(BuildContext context) {
    return GetMaterialApp(
      title: 'Sunmi Invoice Demo (4.1.1)',
      theme: ThemeData(useMaterial3: true, colorSchemeSeed: Colors.indigo),
      initialBinding:  PrinterBinding(),
      home: const InvoicePage(),
    );
  }
}
