import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const WifiVoucherApp());
}

class WifiVoucherApp extends StatelessWidget {
  const WifiVoucherApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'WiFi Voucher Manager',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const VoucherHomePage(),
    );
  }
}

enum ConnectionMode { hybrid, localOnly, cloudOnly }

class RuijieConfig {
  final ConnectionMode mode;
  final String localUrl;
  final String localUsername;
  final String localPassword;
  final String cloudBaseUrl;
  final String cloudAppId;
  final String cloudAppSecret;
  final String deviceSn;
  final bool pushOnAdd;

  const RuijieConfig({
    this.mode = ConnectionMode.hybrid,
    this.localUrl = 'http://192.168.110.1',
    this.localUsername = 'admin',
    this.localPassword = '',
    this.cloudBaseUrl = 'https://cloud-as.ruijienetworks.com',
    this.cloudAppId = '',
    this.cloudAppSecret = '',
    this.deviceSn = '',
    this.pushOnAdd = true,
  });

  RuijieConfig copyWith({
    ConnectionMode? mode,
    String? localUrl,
    String? localUsername,
    String? localPassword,
    String? cloudBaseUrl,
    String? cloudAppId,
    String? cloudAppSecret,
    String? deviceSn,
    bool? pushOnAdd,
  }) {
    return RuijieConfig(
      mode: mode ?? this.mode,
      localUrl: localUrl ?? this.localUrl,
      localUsername: localUsername ?? this.localUsername,
      localPassword: localPassword ?? this.localPassword,
      cloudBaseUrl: cloudBaseUrl ?? this.cloudBaseUrl,
      cloudAppId: cloudAppId ?? this.cloudAppId,
      cloudAppSecret: cloudAppSecret ?? this.cloudAppSecret,
      deviceSn: deviceSn ?? this.deviceSn,
      pushOnAdd: pushOnAdd ?? this.pushOnAdd,
    );
  }

  static Future<RuijieConfig> load() async {
    final prefs = await SharedPreferences.getInstance();
    final modeIndex = prefs.getInt('ruijie_mode') ?? 0;
    final safeMode = ConnectionMode
        .values[modeIndex.clamp(0, ConnectionMode.values.length - 1)];
    return RuijieConfig(
      mode: safeMode,
      localUrl: prefs.getString('ruijie_local_url') ?? 'http://192.168.110.1',
      localUsername: prefs.getString('ruijie_local_user') ?? 'admin',
      localPassword: prefs.getString('ruijie_local_pass') ?? '',
      cloudBaseUrl: prefs.getString('ruijie_cloud_url') ??
          'https://cloud-as.ruijienetworks.com',
      cloudAppId: prefs.getString('ruijie_cloud_app_id') ?? '',
      cloudAppSecret: prefs.getString('ruijie_cloud_app_secret') ?? '',
      deviceSn: prefs.getString('ruijie_device_sn') ?? '',
      pushOnAdd: prefs.getBool('ruijie_push_on_add') ?? true,
    );
  }

  Future<void> save() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setInt('ruijie_mode', mode.index);
    await prefs.setString('ruijie_local_url', localUrl.trim());
    await prefs.setString('ruijie_local_user', localUsername.trim());
    await prefs.setString('ruijie_local_pass', localPassword);
    await prefs.setString('ruijie_cloud_url', cloudBaseUrl.trim());
    await prefs.setString('ruijie_cloud_app_id', cloudAppId.trim());
    await prefs.setString('ruijie_cloud_app_secret', cloudAppSecret.trim());
    await prefs.setString('ruijie_device_sn', deviceSn.trim());
    await prefs.setBool('ruijie_push_on_add', pushOnAdd);
  }
}

class RuijieHybridService {
  final http.Client _client;
  RuijieHybridService({http.Client? client}) : _client = client ?? http.Client();

  String _normalizeBaseUrl(String raw) {
    var trimmed = raw.trim();
    if (!trimmed.startsWith('http://') && !trimmed.startsWith('https://')) {
      trimmed = 'http://$trimmed';
    }
    while (trimmed.endsWith('/')) {
      trimmed = trimmed.substring(0, trimmed.length - 1);
    }
    return trimmed;
  }

  Future<bool> isLocalReachable(RuijieConfig config) async {
    try {
      final base = _normalizeBaseUrl(config.localUrl);
      final uri = Uri.parse(base);
      final resp = await _client
          .get(uri, headers: {'Accept': 'application/json, text/html'})
          .timeout(const Duration(seconds: 3));
      return resp.statusCode >= 200 && resp.statusCode < 500;
    } catch (_) {
      return false;
    }
  }

  Future<String?> _getCloudToken(RuijieConfig config) async {
    if (config.cloudAppId.trim().isEmpty ||
        config.cloudAppSecret.trim().isEmpty) {
      return null;
    }
    final base = _normalizeBaseUrl(config.cloudBaseUrl);
    final candidates = [
      Uri.parse('$base/oauth/token'),
      Uri.parse('$base/api/oauth/token'),
    ];
    for (final uri in candidates) {
      try {
        final resp = await _client
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'appId': config.cloudAppId.trim(),
                'appSecret': config.cloudAppSecret.trim(),
              }),
            )
            .timeout(const Duration(seconds: 6));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          final body = jsonDecode(resp.body);
          if (body is Map<String, dynamic>) {
            final token = body['access_token'] ??
                body['token'] ??
                (body['data'] is Map ? body['data']['access_token'] : null);
            if (token != null && token.toString().isNotEmpty) {
              return token.toString();
            }
          }
        }
      } catch (_) {}
    }
    return null;
  }

  Future<String> pushVoucher(RuijieConfig config, VoucherItem item) async {
    final bool useLocal;
    if (config.mode == ConnectionMode.localOnly) {
      useLocal = true;
    } else if (config.mode == ConnectionMode.cloudOnly) {
      useLocal = false;
    } else {
      useLocal = await isLocalReachable(config);
    }

    if (useLocal) {
      return await _pushViaLocal(config, item);
    } else {
      return await _pushViaCloud(config, item);
    }
  }

  Future<String> _pushViaLocal(RuijieConfig config, VoucherItem item) async {
    final base = _normalizeBaseUrl(config.localUrl);
    final endpoints = [
      Uri.parse('$base/cgi-bin/luci'),
      Uri.parse('$base/api/voucher/add'),
      Uri.parse('$base/api/portal/voucher'),
    ];

    for (final uri in endpoints) {
      try {
        final resp = await _client
            .post(
              uri,
              headers: {'Content-Type': 'application/json'},
              body: jsonEncode({
                'username': config.localUsername,
                'password': config.localPassword,
                'action': 'add_voucher',
                'voucher_code': item.code,
                'package_name': item.packageName,
              }),
            )
            .timeout(const Duration(seconds: 5));
        if (resp.statusCode >= 200 && resp.statusCode < 300) {
          return 'Synced via Local Gateway (${config.localUrl})';
        }
      } catch (_) {}
    }

    final reachable = await isLocalReachable(config);
    if (reachable) {
      return 'Local Gateway reachable (${config.localUrl}) — check firmware voucher endpoint';
    }
    throw Exception('Local Gateway unreachable at ${config.localUrl}');
  }

  Future<String> _pushViaCloud(RuijieConfig config, VoucherItem item) async {
    final token = await _getCloudToken(config);
    if (token == null) {
      throw Exception('Ruijie Cloud auth failed (check AppID / AppSecret)');
    }

    final base = _normalizeBaseUrl(config.cloudBaseUrl);
    final uri = Uri.parse('$base/api/v1/voucher/create');
    final resp = await _client
        .post(
          uri,
          headers: {
            'Content-Type': 'application/json',
            'Authorization': 'Bearer $token',
          },
          body: jsonEncode({
            'sn': config.deviceSn.trim(),
            'code': item.code,
            'packageName': item.packageName,
          }),
        )
        .timeout(const Duration(seconds: 8));

    if (resp.statusCode >= 200 && resp.statusCode < 300) {
      return 'Synced via Ruijie Cloud API';
    }
    throw Exception('Ruijie Cloud HTTP ${resp.statusCode}');
  }

  Future<String> testHybridConnection(RuijieConfig config) async {
    final localOk = await isLocalReachable(config);
    final cloudToken = await _getCloudToken(config);
    final cloudOk = cloudToken != null;

    if (config.mode == ConnectionMode.localOnly) {
      return localOk
          ? 'Local Gateway OK (${config.localUrl})'
          : 'Local Gateway unreachable (${config.localUrl})';
    }
    if (config.mode == ConnectionMode.cloudOnly) {
      return cloudOk
          ? 'Ruijie Cloud OK (${config.cloudBaseUrl})'
          : 'Ruijie Cloud unreachable or invalid credentials';
    }

    final parts = <String>[
      localOk ? 'Local: Online' : 'Local: Offline',
      cloudOk ? 'Cloud: Connected' : 'Cloud: Check credentials',
    ];
    return 'Hybrid Status • ${parts.join(' | ')}';
  }
}

class VoucherItem {
  final int? id;
  final String code;
  final String packageName;
  final String status; // 'Unused', 'Used'
  final String createdAt;

  VoucherItem({
    this.id,
    required this.code,
    required this.packageName,
    required this.status,
    required this.createdAt,
  });

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'code': code,
      'package_name': packageName,
      'status': status,
      'created_at': createdAt,
    };
  }

  factory VoucherItem.fromMap(Map<String, dynamic> map) {
    return VoucherItem(
      id: map['id'] as int?,
      code: map['code'] as String,
      packageName: map['package_name'] as String,
      status: map['status'] as String,
      createdAt: map['created_at'] as String,
    );
  }
}

class VoucherDatabase {
  static final VoucherDatabase instance = VoucherDatabase._init();
  static Database? _database;

  VoucherDatabase._init();

  Future<String> getDbFilePath() async {
    final dbFolder = await getDatabasesPath();
    return p.join(dbFolder, 'wifi_vouchers.db');
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    _database = await _initDB();
    return _database!;
  }

  Future<Database> _initDB() async {
    final path = await getDbFilePath();
    return await openDatabase(
      path,
      version: 1,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE vouchers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT NOT NULL UNIQUE,
            package_name TEXT NOT NULL,
            status TEXT NOT NULL DEFAULT 'Unused',
            created_at TEXT NOT NULL
          )
        ''');
      },
    );
  }

  Future<void> closeDB() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }

  Future<int> insertVoucher(VoucherItem item) async {
    final db = await instance.database;
    return await db.insert(
      'vouchers',
      item.toMap(),
      conflictAlgorithm: ConflictAlgorithm.replace,
    );
  }

  Future<List<VoucherItem>> getVouchers({
    String packageFilter = 'All',
    String searchQuery = '',
  }) async {
    final db = await instance.database;
    final whereClauses = <String>[];
    final whereArgs = <dynamic>[];

    if (packageFilter != 'All') {
      whereClauses.add('package_name = ?');
      whereArgs.add(packageFilter);
    }

    if (searchQuery.trim().isNotEmpty) {
      whereClauses.add('(code LIKE ? OR package_name LIKE ?)');
      final q = '%${searchQuery.trim()}%';
      whereArgs.addAll([q, q]);
    }

    return await db
        .query(
          'vouchers',
          where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
          whereArgs: whereArgs.isEmpty ? null : whereArgs,
          orderBy: 'id DESC',
        )
        .then((rows) => rows.map((r) => VoucherItem.fromMap(r)).toList());
  }

  Future<List<String>> getDistinctPackages() async {
    final db = await instance.database;
    final rows = await db.rawQuery(
      'SELECT DISTINCT package_name FROM vouchers ORDER BY package_name ASC',
    );
    final pkgs = rows
        .map((r) => r['package_name']?.toString() ?? '')
        .where((s) => s.isNotEmpty)
        .toList();
    return ['All', ...pkgs];
  }

  Future<int> toggleStatus(VoucherItem item) async {
    final db = await instance.database;
    final nextStatus = item.status == 'Unused' ? 'Used' : 'Unused';
    return await db.update(
      'vouchers',
      {'status': nextStatus},
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<int> deleteVoucher(int id) async {
    final db = await instance.database;
    return await db.delete('vouchers', where: 'id = ?', whereArgs: [id]);
  }
}

class VoucherHomePage extends StatefulWidget {
  const VoucherHomePage({super.key});

  @override
  State<VoucherHomePage> createState() => _VoucherHomePageState();
}

class _VoucherHomePageState extends State<VoucherHomePage> {
  final TextEditingController _searchController = TextEditingController();
  final RuijieHybridService _ruijieService = RuijieHybridService();
  RuijieConfig _config = const RuijieConfig();
  String _selectedPackage = 'All';
  List<String> _packages = ['All'];
  List<VoucherItem> _vouchers = [];
  bool _isLoading = true;
  bool _isSyncing = false;

  @override
  void initState() {
    super.initState();
    _initPage();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _initPage() async {
    final cfg = await RuijieConfig.load();
    if (mounted) {
      setState(() => _config = cfg);
    }
    await _refreshData();
  }

  Future<void> _refreshData() async {
    setState(() => _isLoading = true);
    final pkgs = await VoucherDatabase.instance.getDistinctPackages();
    final currentPkg = pkgs.contains(_selectedPackage) ? _selectedPackage : 'All';
    final items = await VoucherDatabase.instance.getVouchers(
      packageFilter: currentPkg,
      searchQuery: _searchController.text,
    );
    if (!mounted) return;
    setState(() {
      _packages = pkgs;
      _selectedPackage = currentPkg;
      _vouchers = items;
      _isLoading = false;
    });
  }

  void _showSnack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(msg)),
    );
  }

  Future<void> _openRuijieSettings() async {
    ConnectionMode mode = _config.mode;
    bool pushOnAdd = _config.pushOnAdd;
    final localUrlCtrl = TextEditingController(text: _config.localUrl);
    final localUserCtrl = TextEditingController(text: _config.localUsername);
    final localPassCtrl = TextEditingController(text: _config.localPassword);
    final cloudUrlCtrl = TextEditingController(text: _config.cloudBaseUrl);
    final cloudAppIdCtrl = TextEditingController(text: _config.cloudAppId);
    final cloudSecretCtrl = TextEditingController(text: _config.cloudAppSecret);
    final snCtrl = TextEditingController(text: _config.deviceSn);

    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      builder: (ctx) {
        return StatefulBuilder(
          builder: (ctx, setModalState) {
            return Padding(
              padding: EdgeInsets.only(
                left: 16,
                right: 16,
                top: 16,
                bottom: MediaQuery.of(ctx).viewInsets.bottom + 20,
              ),
              child: SingleChildScrollView(
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    const Text(
                      'Ruijie Hybrid Connection',
                      style:
                          TextStyle(fontSize: 18, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 12),
                    SegmentedButton<ConnectionMode>(
                      segments: const [
                        ButtonSegment(
                          value: ConnectionMode.hybrid,
                          label: Text('Hybrid'),
                        ),
                        ButtonSegment(
                          value: ConnectionMode.localOnly,
                          label: Text('Local'),
                        ),
                        ButtonSegment(
                          value: ConnectionMode.cloudOnly,
                          label: Text('Cloud'),
                        ),
                      ],
                      selected: {mode},
                      onSelectionChanged: (sel) {
                        setModalState(() => mode = sel.first);
                      },
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: localUrlCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Local Gateway URL (e.g. http://192.168.110.1)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    Row(
                      children: [
                        Expanded(
                          child: TextField(
                            controller: localUserCtrl,
                            decoration: const InputDecoration(
                              labelText: 'Local User',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        Expanded(
                          child: TextField(
                            controller: localPassCtrl,
                            obscureText: true,
                            decoration: const InputDecoration(
                              labelText: 'Local Password',
                              border: OutlineInputBorder(),
                            ),
                          ),
                        ),
                      ],
                    ),
                    const SizedBox(height: 12),
                    TextField(
                      controller: cloudUrlCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Ruijie Cloud OpenAPI URL',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: cloudAppIdCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Cloud AppID',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: cloudSecretCtrl,
                      obscureText: true,
                      decoration: const InputDecoration(
                        labelText: 'Cloud AppSecret',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    const SizedBox(height: 10),
                    TextField(
                      controller: snCtrl,
                      decoration: const InputDecoration(
                        labelText: 'Gateway Serial Number (SN)',
                        border: OutlineInputBorder(),
                      ),
                    ),
                    SwitchListTile(
                      contentPadding: EdgeInsets.zero,
                      title: const Text('Auto-push to Ruijie when adding voucher'),
                      value: pushOnAdd,
                      onChanged: (v) => setModalState(() => pushOnAdd = v),
                    ),
                    const SizedBox(height: 8),
                    Row(
                      children: [
                        Expanded(
                          child: OutlinedButton.icon(
                            onPressed: () async {
                              final draft = RuijieConfig(
                                mode: mode,
                                localUrl: localUrlCtrl.text,
                                localUsername: localUserCtrl.text,
                                localPassword: localPassCtrl.text,
                                cloudBaseUrl: cloudUrlCtrl.text,
                                cloudAppId: cloudAppIdCtrl.text,
                                cloudAppSecret: cloudSecretCtrl.text,
                                deviceSn: snCtrl.text,
                                pushOnAdd: pushOnAdd,
                              );
                              final status =
                                  await _ruijieService.testHybridConnection(draft);
                              _showSnack(status);
                            },
                            icon: const Icon(Icons.network_check),
                            label: const Text('Test'),
                          ),
                        ),
                        const SizedBox(width: 10),
                        Expanded(
                          child: FilledButton.icon(
                            onPressed: () async {
                              final updated = RuijieConfig(
                                mode: mode,
                                localUrl: localUrlCtrl.text,
                                localUsername: localUserCtrl.text,
                                localPassword: localPassCtrl.text,
                                cloudBaseUrl: cloudUrlCtrl.text,
                                cloudAppId: cloudAppIdCtrl.text,
                                cloudAppSecret: cloudSecretCtrl.text,
                                deviceSn: snCtrl.text,
                                pushOnAdd: pushOnAdd,
                              );
                              await updated.save();
                              if (mounted) {
                                setState(() => _config = updated);
                              }
                              if (ctx.mounted) Navigator.pop(ctx);
                              _showSnack('Ruijie Hybrid settings saved.');
                            },
                            icon: const Icon(Icons.save),
                            label: const Text('Save'),
                          ),
                        ),
                      ],
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Future<void> _syncAllVouchers() async {
    if (_isSyncing) return;
    if (_vouchers.isEmpty) {
      _showSnack('No vouchers to sync.');
      return;
    }
    setState(() => _isSyncing = true);
    int synced = 0;
    String lastMsg = '';
    for (final v in _vouchers) {
      try {
        lastMsg = await _ruijieService.pushVoucher(_config, v);
        synced++;
      } catch (e) {
        lastMsg = e.toString();
      }
    }
    if (mounted) setState(() => _isSyncing = false);
    _showSnack('Synced $synced/${_vouchers.length} • $lastMsg');
  }

  Future<void> _showAddVoucherDialog() async {
    final codeCtrl = TextEditingController();
    final pkgCtrl = TextEditingController(
      text: _selectedPackage == 'All' ? '1 Day' : _selectedPackage,
    );

    final saved = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Add WiFi Voucher'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: codeCtrl,
              decoration: const InputDecoration(
                labelText: 'Voucher Code',
                border: OutlineInputBorder(),
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: pkgCtrl,
              decoration: const InputDecoration(
                labelText: 'Package (e.g. 1 Day, 7 Days, 10GB)',
                border: OutlineInputBorder(),
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Save'),
          ),
        ],
      ),
    );

    if (saved == true && codeCtrl.text.trim().isNotEmpty) {
      final item = VoucherItem(
        code: codeCtrl.text.trim(),
        packageName:
            pkgCtrl.text.trim().isEmpty ? 'Default' : pkgCtrl.text.trim(),
        status: 'Unused',
        createdAt: DateTime.now().toIso8601String(),
      );
      await VoucherDatabase.instance.insertVoucher(item);
      await _refreshData();

      if (_config.pushOnAdd) {
        try {
          final syncStatus = await _ruijieService.pushVoucher(_config, item);
          _showSnack('Saved & $syncStatus');
        } catch (e) {
          _showSnack('Saved locally ($e)');
        }
      } else {
        _showSnack('Voucher added.');
      }
    }
  }

  Future<void> _backupDatabase() async {
    try {
      await VoucherDatabase.instance.closeDB();
      final dbPath = await VoucherDatabase.instance.getDbFilePath();
      final sourceFile = File(dbPath);
      if (!await sourceFile.exists()) {
        _showSnack('Database file not found.');
        await _refreshData();
        return;
      }

      final tempDir = await getTemporaryDirectory();
      final backupName =
          'wifi_vouchers_backup_${DateTime.now().millisecondsSinceEpoch}.db';
      final backupFile = File(p.join(tempDir.path, backupName));
      await sourceFile.copy(backupFile.path);

      await Share.shareXFiles(
        [XFile(backupFile.path)],
        text: 'WiFi Voucher Database Backup',
      );
      await _refreshData();
      _showSnack('Backup file ready to save/share.');
    } catch (e) {
      await _refreshData();
      _showSnack('Backup error: $e');
    }
  }

  Future<void> _restoreDatabase() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.any,
        allowMultiple: false,
      );
      if (result == null || result.files.isEmpty) {
        _showSnack('No file selected.');
        return;
      }

      final picked = result.files.first;
      final pickedPath = picked.path;
      if (pickedPath == null || pickedPath.isEmpty) {
        _showSnack('Invalid file path.');
        return;
      }

      await VoucherDatabase.instance.closeDB();
      final dbPath = await VoucherDatabase.instance.getDbFilePath();
      await File(pickedPath).copy(dbPath);
      await _refreshData();
      _showSnack('Database restored successfully.');
    } catch (e) {
      await _refreshData();
      _showSnack('Restore error: $e');
    }
  }

  @override
  Widget build(BuildContext context) {
    final modeLabel = switch (_config.mode) {
      ConnectionMode.hybrid => 'Hybrid',
      ConnectionMode.localOnly => 'Local',
      ConnectionMode.cloudOnly => 'Cloud',
    };

    return Scaffold(
      appBar: AppBar(
        title: Text('WiFi Voucher ($modeLabel)'),
        actions: [
          IconButton(
            tooltip: 'Sync to Ruijie',
            onPressed: _isSyncing ? null : _syncAllVouchers,
            icon: _isSyncing
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.sync),
          ),
          IconButton(
            tooltip: 'Ruijie Settings',
            onPressed: _openRuijieSettings,
            icon: const Icon(Icons.settings),
          ),
          IconButton(
            tooltip: 'Backup DB',
            onPressed: _backupDatabase,
            icon: const Icon(Icons.upload_file),
          ),
          IconButton(
            tooltip: 'Restore DB',
            onPressed: _restoreDatabase,
            icon: const Icon(Icons.download),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _showAddVoucherDialog,
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _searchController,
              onChanged: (_) => _refreshData(),
              decoration: InputDecoration(
                hintText: 'Search voucher code or package...',
                prefixIcon: const Icon(Icons.search),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        icon: const Icon(Icons.clear),
                        onPressed: () {
                          _searchController.clear();
                          _refreshData();
                        },
                      ),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          SizedBox(
            height: 48,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: _packages.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (context, index) {
                final pkg = _packages[index];
                final selected = pkg == _selectedPackage;
                return ChoiceChip(
                  label: Text(pkg),
                  selected: selected,
                  onSelected: (_) {
                    setState(() => _selectedPackage = pkg);
                    _refreshData();
                  },
                );
              },
            ),
          ),
          const Divider(height: 8),
          Expanded(
            child: _isLoading
                ? const Center(child: CircularProgressIndicator())
                : _vouchers.isEmpty
                    ? const Center(child: Text('No vouchers found.'))
                    : ListView.builder(
                        itemCount: _vouchers.length,
                        itemBuilder: (context, index) {
                          final item = _vouchers[index];
                          final isUsed = item.status == 'Used';
                          return ListTile(
                            leading: Icon(
                              isUsed ? Icons.check_circle : Icons.wifi,
                              color: isUsed ? Colors.grey : Colors.green,
                            ),
                            title: Text(
                              item.code,
                              style: TextStyle(
                                fontWeight: FontWeight.bold,
                                decoration: isUsed
                                    ? TextDecoration.lineThrough
                                    : null,
                              ),
                            ),
                            subtitle:
                                Text('${item.packageName} • ${item.status}'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  onPressed: () async {
                                    await VoucherDatabase.instance
                                        .toggleStatus(item);
                                    await _refreshData();
                                  },
                                  child:
                                      Text(isUsed ? 'Mark Unused' : 'Mark Used'),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () async {
                                    if (item.id != null) {
                                      await VoucherDatabase.instance
                                          .deleteVoucher(item.id!);
                                      await _refreshData();
                                    }
                                  },
                                ),
                              ],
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
