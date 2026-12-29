import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_auth/firebase_auth.dart';

import 'auth.dart';
import 'firebase_options.dart';
import 'data.dart';
import 'home.dart';
import 'theme.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
  await Db.init();
  await Pin.load();
  await FirebaseAuth.instance
      .authStateChanges()
      .first; // restores the saved login
  runApp(
    MaterialApp(
      title: 'RedLine',
      debugShowCheckedModeBanner: false,
      theme: buildTheme(),
      home: const AuthGate(child: Home()),
      navigatorKey: Auth.nav,
    ),
  );
}
