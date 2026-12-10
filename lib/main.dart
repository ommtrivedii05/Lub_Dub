import 'dart:io';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import 'app.dart';
import 'data/local/local_store.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  LocalStore? store;
  try {
    final dir = await getApplicationSupportDirectory();
    store = LocalStore(Directory('${dir.path}/data'));
  } catch (e) {
    debugPrint('Storage unavailable, data will not be saved: $e');
  }
  runApp(ProviderScope(
    overrides: [localStoreProvider.overrideWithValue(store)],
    child: const LubDubApp(),
  ));
}
