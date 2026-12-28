import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'firebase_options.dart';
import 'data.dart';
import 'home.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await Db.init();
  runApp(
    MaterialApp(
      title: 'RedLine',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const Home(),
    ),
  );
}
