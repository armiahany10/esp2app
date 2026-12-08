import 'package:flutter/material.dart';
import 'screens/home.dart';

void main() {
  runApp(const DualEspCamApp());
}

class DualEspCamApp extends StatelessWidget {
  const DualEspCamApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'DualEspCam',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF006D77),
        brightness: Brightness.light,
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorSchemeSeed: const Color(0xFF006D77),
        brightness: Brightness.dark,
      ),
      themeMode: ThemeMode.system,
      home: const HomeScreen(),
    );
  }
}