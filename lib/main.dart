import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import 'controller.dart';
import 'theme.dart';
import 'ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge);
  SystemChrome.setSystemUIOverlayStyle(const SystemUiOverlayStyle(
    statusBarColor: Colors.transparent,
    statusBarIconBrightness: Brightness.light,
    systemNavigationBarColor: Colors.transparent,
    systemNavigationBarIconBrightness: Brightness.light,
  ));
  final controller = DehumController();
  await controller.init();
  runApp(SmartDehumidifierApp(controller: controller));
}

class SmartDehumidifierApp extends StatelessWidget {
  const SmartDehumidifierApp({super.key, required this.controller});

  final DehumController controller;

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'Smart Dehumidifier',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(),
        home: Shell(c: controller),
      );
}
