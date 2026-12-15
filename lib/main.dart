import 'dart:io';
import 'package:flutter/material.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:sqflite/sqflite.dart';
import 'package:file_picker/file_picker.dart';
import 'package:share_plus/share_plus.dart';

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

    return await db.query(
      'vouchers',
      where: whereClauses.isEmpty ? null : whereClauses.join(' AND '),
      whereArgs: whereArgs.isEmpty ? null : whereArgs,
      orderBy: 'id DESC',
    ).then((rows) => rows.map((r) => VoucherItem.fromMap(r)).toList());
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
  String _selectedPackage = 'All';
  List<String> _packages = ['All'];
  List<VoucherItem> _vouchers = [];
  bool _isLoading = true;

  @override
  void initState() {
    super.initState();
    _refreshData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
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
        packageName: pkgCtrl.text.trim().isEmpty ? 'Default' : pkgCtrl.text.trim(),
        status: 'Unused',
        createdAt: DateTime.now().toIso8601String(),
      );
      await VoucherDatabase.instance.insertVoucher(item);
      await _refreshData();
      _showSnack('Voucher added.');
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
      final backupName = 'wifi_vouchers_backup_${DateTime.now().millisecondsSinceEpoch}.db';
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('WiFi Voucher Manager'),
        actions: [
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
                                decoration:
                                    isUsed ? TextDecoration.lineThrough : null,
                              ),
                            ),
                            subtitle: Text('${item.packageName} • ${item.status}'),
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                TextButton(
                                  onPressed: () async {
                                    await VoucherDatabase.instance
                                        .toggleStatus(item);
                                    await _refreshData();
                                  },
                                  child: Text(isUsed ? 'Mark Unused' : 'Mark Used'),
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
