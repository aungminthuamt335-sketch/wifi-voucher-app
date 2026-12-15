import 'dart:io';
import 'dart:typed_data';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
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
      title: 'WiFi Voucher Filter & Search',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const VoucherHomeShell(),
    );
  }
}

enum VoucherStatus { available, sold }

class VoucherPackage {
  final int id;
  final String name;
  final double price;
  final String label;
  final DateTime createdAt;

  VoucherPackage({
    required this.id,
    required this.name,
    required this.price,
    required this.label,
    required this.createdAt,
  });

  factory VoucherPackage.fromMap(Map<String, Object?> map) {
    return VoucherPackage(
      id: map['id'] as int,
      name: map['name'] as String,
      price: (map['price'] as num).toDouble(),
      label: map['duration_label'] as String,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
    );
  }
}

class VoucherItem {
  final int id;
  final String code;
  final int packageId;
  final String packageName;
  final double price;
  final VoucherStatus status;
  final DateTime createdAt;
  final DateTime? soldAt;

  VoucherItem({
    required this.id,
    required this.code,
    required this.packageId,
    required this.packageName,
    required this.price,
    required this.status,
    required this.createdAt,
    this.soldAt,
  });

  factory VoucherItem.fromMap(Map<String, Object?> map) {
    final statusStr = map['status'] as String? ?? 'available';
    final soldAtMs = map['sold_at'] as int?;
    return VoucherItem(
      id: map['id'] as int,
      code: map['code'] as String,
      packageId: map['package_id'] as int,
      packageName: map['package_name'] as String,
      price: (map['price'] as num).toDouble(),
      status: statusStr == 'sold' ? VoucherStatus.sold : VoucherStatus.available,
      createdAt: DateTime.fromMillisecondsSinceEpoch(map['created_at'] as int),
      soldAt: soldAtMs != null
          ? DateTime.fromMillisecondsSinceEpoch(soldAtMs)
          : null,
    );
  }
}

class SaleRecord {
  final int id;
  final int voucherId;
  final String voucherCode;
  final String packageName;
  final double amount;
  final DateTime soldAt;

  SaleRecord({
    required this.id,
    required this.voucherId,
    required this.voucherCode,
    required this.packageName,
    required this.amount,
    required this.soldAt,
  });

  factory SaleRecord.fromMap(Map<String, Object?> map) {
    return SaleRecord(
      id: map['id'] as int,
      voucherId: map['voucher_id'] as int,
      voucherCode: map['voucher_code'] as String,
      packageName: map['package_name'] as String,
      amount: (map['amount'] as num).toDouble(),
      soldAt: DateTime.fromMillisecondsSinceEpoch(map['sold_at'] as int),
    );
  }
}

class VoucherDatabaseHelper {
  VoucherDatabaseHelper._();
  static final VoucherDatabaseHelper instance = VoucherDatabaseHelper._();

  static const _dbName = 'wifi_voucher_manager.db';
  static const _dbVersion = 1;

  Database? _database;

  Future<Database> get database async {
    if (_database != null && _database!.isOpen) return _database!;
    _database = await _initDatabase();
    return _database!;
  }

  Future<String> getDbFilePath() async {
    final dbFolder = await getDatabasesPath();
    return p.join(dbFolder, _dbName);
  }

  Future<void> closeDatabase() async {
    if (_database != null && _database!.isOpen) {
      await _database!.close();
    }
    _database = null;
  }

  Future<Database> _initDatabase() async {
    final path = await getDbFilePath();

    return openDatabase(
      path,
      version: _dbVersion,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE packages (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            name TEXT NOT NULL,
            price REAL NOT NULL,
            duration_label TEXT NOT NULL,
            created_at INTEGER NOT NULL
          )
        ''');

        await db.execute('''
          CREATE TABLE vouchers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT NOT NULL UNIQUE,
            package_id INTEGER NOT NULL,
            package_name TEXT NOT NULL,
            price REAL NOT NULL,
            status TEXT NOT NULL DEFAULT 'available',
            created_at INTEGER NOT NULL,
            sold_at INTEGER,
            FOREIGN KEY (package_id) REFERENCES packages (id)
          )
        ''');

        await db.execute('''
          CREATE TABLE sales_records (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            voucher_id INTEGER NOT NULL,
            voucher_code TEXT NOT NULL,
            package_name TEXT NOT NULL,
            amount REAL NOT NULL,
            sold_at INTEGER NOT NULL
          )
        ''');

        final now = DateTime.now().millisecondsSinceEpoch;
        await db.insert('packages', {
          'name': '1 Hour',
          'price': 500,
          'duration_label': '60 Mins',
          'created_at': now,
        });
        await db.insert('packages', {
          'name': '1 Day',
          'price': 1500,
          'duration_label': '24 Hours',
          'created_at': now,
        });
        await db.insert('packages', {
          'name': '7 Days',
          'price': 8000,
          'duration_label': '1 Week',
          'created_at': now,
        });
      },
    );
  }

  String _buildBackupFileName() {
    final now = DateTime.now();
    final y = now.year.toString().padLeft(4, '0');
    final m = now.month.toString().padLeft(2, '0');
    final d = now.day.toString().padLeft(2, '0');
    final hh = now.hour.toString().padLeft(2, '0');
    final mm = now.minute.toString().padLeft(2, '0');
    return 'wifi_voucher_backup_$y$m${d}_$hh$mm.db';
  }

  Future<File> createTempBackupFile() async {
    final db = await database;
    final tempDir = await getTemporaryDirectory();
    final backupPath = p.join(tempDir.path, _buildBackupFileName());
    final backupFile = File(backupPath);

    if (await backupFile.exists()) {
      await backupFile.delete();
    }

    await db.execute('VACUUM INTO ?', [backupPath]);
    return backupFile;
  }

  Future<String?> saveBackupWithPicker() async {
    final tempBackup = await createTempBackupFile();
    final bytes = await tempBackup.readAsBytes();
    final fileName = p.basename(tempBackup.path);

    final savedPath = await FilePicker.platform.saveFile(
      dialogTitle: 'Save WiFi Voucher Backup',
      fileName: fileName,
      bytes: bytes,
    );

    if (savedPath != null && savedPath.isNotEmpty) {
      final outFile = File(savedPath);
      if (!await outFile.exists() || await outFile.length() == 0) {
        await outFile.writeAsBytes(bytes, flush: true);
      }
      return savedPath;
    }
    return null;
  }

  Future<void> shareBackupFile() async {
    final tempBackup = await createTempBackupFile();
    await Share.shareXFiles(
      [XFile(tempBackup.path)],
      text: 'WiFi Voucher SQLite Backup (${p.basename(tempBackup.path)})',
    );
  }

  bool _hasValidSqliteHeader(Uint8List bytes) {
    if (bytes.length < 16) return false;
    const header = 'SQLite format 3\u0000';
    for (int i = 0; i < header.length; i++) {
      if (bytes[i] != header.codeUnitAt(i)) return false;
    }
    return true;
  }

  Future<bool> restoreBackupFromPicker() async {
    final files = await FilePicker.platform.pickFiles(
      type: FileType.any,
    );
    if (files.isEmpty) return false;

    final picked = files.first;
    Uint8List? bytes;

    if (picked.bytes != null) {
      bytes = picked.bytes!;
    } else if (picked.path != null) {
      bytes = await File(picked.path!).readAsBytes();
    }

    if (bytes == null || !_hasValidSqliteHeader(bytes)) {
      throw const FormatException(
        'Selected file is not a valid SQLite (.db) database.',
      );
    }

    await closeDatabase();

    final dbPath = await getDbFilePath();
    final dbFile = File(dbPath);
    await dbFile.parent.create(recursive: true);
    await dbFile.writeAsBytes(bytes, flush: true);

    for (final suffix in ['-wal', '-shm', '-journal']) {
      final sidecar = File('$dbPath$suffix');
      if (await sidecar.exists()) {
        await sidecar.delete();
      }
    }

    final reopenedDb = await database;
    final tables = await reopenedDb.rawQuery(
      "SELECT name FROM sqlite_master WHERE type='table' AND name IN ('packages','vouchers','sales_records')",
    );
    if (tables.length < 3) {
      throw const FormatException(
        'Backup database is missing required voucher tables.',
      );
    }

    return true;
  }

  Future<List<VoucherPackage>> getPackages() async {
    final db = await database;
    final rows = await db.query('packages', orderBy: 'id ASC');
    return rows.map(VoucherPackage.fromMap).toList();
  }

  Future<void> insertPackage({
    required String name,
    required double price,
    required String label,
  }) async {
    final db = await database;
    await db.insert('packages', {
      'name': name,
      'price': price,
      'duration_label': label,
      'created_at': DateTime.now().millisecondsSinceEpoch,
    });
  }

  Future<List<VoucherItem>> getVouchers() async {
    final db = await database;
    final rows = await db.query('vouchers', orderBy: 'id DESC');
    return rows.map(VoucherItem.fromMap).toList();
  }

  Future<int> importVouchers({
    required VoucherPackage package,
    required List<String> codes,
  }) async {
    final db = await database;
    final now = DateTime.now().millisecondsSinceEpoch;
    int insertedCount = 0;

    await db.transaction((txn) async {
      for (final rawCode in codes) {
        final code = rawCode.trim();
        if (code.isEmpty) continue;

        final rowId = await txn.insert(
          'vouchers',
          {
            'code': code,
            'package_id': package.id,
            'package_name': package.name,
            'price': package.price,
            'status': 'available',
            'created_at': now,
            'sold_at': null,
          },
          conflictAlgorithm: ConflictAlgorithm.ignore,
        );

        if (rowId > 0) {
          insertedCount++;
        }
      }
    });

    return insertedCount;
  }

  Future<bool> sellVoucher(VoucherItem voucher) async {
    final db = await database;
    final nowMs = DateTime.now().millisecondsSinceEpoch;
    bool soldSuccess = false;

    await db.transaction((txn) async {
      final updatedRows = await txn.update(
        'vouchers',
        {
          'status': 'sold',
          'sold_at': nowMs,
        },
        where: 'id = ? AND status = ?',
        whereArgs: [voucher.id, 'available'],
      );

      if (updatedRows > 0) {
        await txn.insert('sales_records', {
          'voucher_id': voucher.id,
          'voucher_code': voucher.code,
          'package_name': voucher.packageName,
          'amount': voucher.price,
          'sold_at': nowMs,
        });
        soldSuccess = true;
      }
    });

    return soldSuccess;
  }

  Future<List<SaleRecord>> getSales() async {
    final db = await database;
    final rows = await db.query('sales_records', orderBy: 'sold_at DESC');
    return rows.map(SaleRecord.fromMap).toList();
  }
}

class VoucherHomeShell extends StatefulWidget {
  const VoucherHomeShell({super.key});

  @override
  State<VoucherHomeShell> createState() => _VoucherHomeShellState();
}

class _VoucherHomeShellState extends State<VoucherHomeShell> {
  int _currentIndex = 0;
  bool _isLoading = true;
  bool _isBusyBackup = false;

  int? _selectedPackageId;
  String _searchQuery = '';
  final TextEditingController _searchController = TextEditingController();

  List<VoucherPackage> _packages = [];
  List<VoucherItem> _vouchers = [];
  List<SaleRecord> _sales = [];

  @override
  void initState() {
    super.initState();
    _refreshAllData();
  }

  @override
  void dispose() {
    _searchController.dispose();
    super.dispose();
  }

  Future<void> _refreshAllData() async {
    final packages = await VoucherDatabaseHelper.instance.getPackages();
    final vouchers = await VoucherDatabaseHelper.instance.getVouchers();
    final sales = await VoucherDatabaseHelper.instance.getSales();

    if (!mounted) return;
    setState(() {
      _packages = packages;
      if (_selectedPackageId != null &&
          !_packages.any((p) => p.id == _selectedPackageId)) {
        _selectedPackageId = null;
      }
      _vouchers = vouchers;
      _sales = sales;
      _isLoading = false;
    });
  }

  void _showMsg(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _handleSaveBackup() async {
    setState(() => _isBusyBackup = true);
    try {
      final savedPath = await VoucherDatabaseHelper.instance.saveBackupWithPicker();
      if (savedPath != null) {
        _showMsg('Backup saved: $savedPath');
      }
    } catch (e) {
      _showMsg('Backup failed: $e');
    } finally {
      if (mounted) setState(() => _isBusyBackup = false);
    }
  }

  Future<void> _handleShareBackup() async {
    setState(() => _isBusyBackup = true);
    try {
      await VoucherDatabaseHelper.instance.shareBackupFile();
    } catch (e) {
      _showMsg('Share backup failed: $e');
    } finally {
      if (mounted) setState(() => _isBusyBackup = false);
    }
  }

  Future<void> _handleRestoreBackup() async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Restore Backup Database?'),
        content: const Text(
          'Current vouchers, packages, and sales records on this phone will be replaced by the selected backup file.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Choose Backup File'),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    setState(() => _isBusyBackup = true);
    try {
      final restored =
          await VoucherDatabaseHelper.instance.restoreBackupFromPicker();
      if (restored) {
        await _refreshAllData();
        _showMsg('Database restored successfully!');
      }
    } catch (e) {
      _showMsg('Restore failed: $e');
    } finally {
      if (mounted) setState(() => _isBusyBackup = false);
    }
  }

  Future<void> _importVouchersRaw({
    required VoucherPackage package,
    required String rawText,
  }) async {
    final tokens = rawText
        .split(RegExp(r'[\n,;]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toList();

    final addedCount = await VoucherDatabaseHelper.instance.importVouchers(
      package: package,
      codes: tokens,
    );

    await _refreshAllData();
    _showMsg('Saved $addedCount new vouchers for ${package.name} to SQLite');
  }

  Future<void> _sellAndCopyVoucher(VoucherItem voucher) async {
    if (voucher.status == VoucherStatus.sold) return;

    await Clipboard.setData(ClipboardData(text: voucher.code));
    final ok = await VoucherDatabaseHelper.instance.sellVoucher(voucher);
    await _refreshAllData();

    _showMsg(
      ok
          ? 'Copied "${voucher.code}" & saved sale (${voucher.price.toStringAsFixed(0)})'
          : 'Voucher already sold',
    );
  }

  Future<void> _addPackage(String name, double price, String label) async {
    await VoucherDatabaseHelper.instance.insertPackage(
      name: name,
      price: price,
      label: label,
    );
    await _refreshAllData();
  }

  double get _todayRevenue {
    final now = DateTime.now();
    return _sales
        .where((s) =>
            s.soldAt.year == now.year &&
            s.soldAt.month == now.month &&
            s.soldAt.day == now.day)
        .fold(0.0, (sum, item) => sum + item.amount);
  }

  double get _monthRevenue {
    final now = DateTime.now();
    return _sales
        .where((s) => s.soldAt.year == now.year && s.soldAt.month == now.month)
        .fold(0.0, (sum, item) => sum + item.amount);
  }

  int get _availableCount =>
      _vouchers.where((v) => v.status == VoucherStatus.available).length;

  int get _soldCount =>
      _vouchers.where((v) => v.status == VoucherStatus.sold).length;

  List<VoucherItem> get _filteredVouchers {
    final q = _searchQuery.trim().toLowerCase();
    return _vouchers.where((v) {
      final matchesPackage =
          _selectedPackageId == null || v.packageId == _selectedPackageId;
      final matchesQuery = q.isEmpty ||
          v.code.toLowerCase().contains(q) ||
          v.packageName.toLowerCase().contains(q);
      return matchesPackage && matchesQuery;
    }).toList();
  }

  void _openImportDialog() {
    if (_packages.isEmpty) return;
    VoucherPackage selectedPkg = _selectedPackageId != null
        ? _packages.firstWhere(
            (p) => p.id == _selectedPackageId,
            orElse: () => _packages.first,
          )
        : _packages.first;
    final controller = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setDialogState) => AlertDialog(
          title: const Text('Import Voucher Codes'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                DropdownButtonFormField<VoucherPackage>(
                  value: selectedPkg,
                  decoration: const InputDecoration(labelText: 'Select Package'),
                  items: _packages
                      .map((p) => DropdownMenuItem(
                            value: p,
                            child: Text('${p.name} (${p.price.toStringAsFixed(0)})'),
                          ))
                      .toList(),
                  onChanged: (val) {
                    if (val != null) setDialogState(() => selectedPkg = val);
                  },
                ),
                const SizedBox(height: 12),
                TextField(
                  controller: controller,
                  maxLines: 5,
                  decoration: const InputDecoration(
                    labelText: 'Voucher Codes',
                    hintText: 'Separate codes by comma, semicolon, or new line',
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () {
                final text = controller.text;
                Navigator.pop(ctx);
                _importVouchersRaw(
                  package: selectedPkg,
                  rawText: text,
                );
              },
              child: const Text('Save to DB'),
            ),
          ],
        ),
      ),
    );
  }

  void _openAddPackageDialog() {
    final nameCtrl = TextEditingController();
    final priceCtrl = TextEditingController();
    final labelCtrl = TextEditingController();

    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('New Voucher Package'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: nameCtrl,
              decoration: const InputDecoration(labelText: 'Package Name (e.g. 3 Days)'),
            ),
            TextField(
              controller: priceCtrl,
              keyboardType: TextInputType.number,
              decoration: const InputDecoration(labelText: 'Price (e.g. 3500)'),
            ),
            TextField(
              controller: labelCtrl,
              decoration: const InputDecoration(labelText: 'Duration / Quota (e.g. 72 Hours)'),
            ),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final name = nameCtrl.text.trim();
              final price = double.tryParse(priceCtrl.text.trim()) ?? 0;
              final label =
                  labelCtrl.text.trim().isEmpty ? name : labelCtrl.text.trim();
              if (name.isNotEmpty && price > 0) {
                Navigator.pop(ctx);
                _addPackage(name, price, label);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final pages = [
      _buildDashboard(),
      _buildVouchersTab(),
      _buildPackagesTab(),
      _buildReportsTab(),
    ];

    return Scaffold(
      appBar: AppBar(
        title: const Text('WiFi Voucher Manager'),
        actions: [
          IconButton(
            onPressed: _openImportDialog,
            icon: const Icon(Icons.playlist_add),
            tooltip: 'Import Vouchers',
          ),
        ],
      ),
      body: _isLoading
          ? const Center(child: CircularProgressIndicator())
          : pages[_currentIndex],
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (idx) => setState(() => _currentIndex = idx),
        destinations: const [
          NavigationDestination(icon: Icon(Icons.dashboard), label: 'Dashboard'),
          NavigationDestination(icon: Icon(Icons.confirmation_number), label: 'Vouchers'),
          NavigationDestination(icon: Icon(Icons.inventory_2), label: 'Packages'),
          NavigationDestination(icon: Icon(Icons.bar_chart), label: 'Reports'),
        ],
      ),
    );
  }

  Widget _buildDashboard() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: ListTile(
            leading: const Icon(Icons.payments, size: 32),
            title: const Text("Today's Revenue"),
            subtitle: Text('This Month: ${_monthRevenue.toStringAsFixed(0)}'),
            trailing: Text(
              _todayRevenue.toStringAsFixed(0),
              style: Theme.of(context).textTheme.headlineSmall,
            ),
          ),
        ),
        const SizedBox(height: 12),
        Row(
          children: [
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Available'),
                      const SizedBox(height: 6),
                      Text(
                        '$_availableCount',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                    ],
                  ),
                ),
              ),
            ),
            const SizedBox(width: 12),
            Expanded(
              child: Card(
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text('Sold Total'),
                      const SizedBox(height: 6),
                      Text(
                        '$_soldCount',
                        style: Theme.of(context).textTheme.headlineMedium,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
        const SizedBox(height: 16),
        FilledButton.icon(
          onPressed: _openImportDialog,
          icon: const Icon(Icons.upload_file),
          label: const Text('Import New Vouchers'),
        ),
        const SizedBox(height: 8),
        OutlinedButton.icon(
          onPressed: () => setState(() => _currentIndex = 1),
          icon: const Icon(Icons.sell),
          label: const Text('Go to Vouchers & Sell'),
        ),
      ],
    );
  }

  Widget _buildVouchersTab() {
    final matching = _filteredVouchers;
    final availableList =
        matching.where((v) => v.status == VoucherStatus.available).toList();
    final soldList =
        matching.where((v) => v.status == VoucherStatus.sold).toList();
    final hasActiveFilter =
        _selectedPackageId != null || _searchQuery.trim().isNotEmpty;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        TextField(
          controller: _searchController,
          decoration: InputDecoration(
            hintText: 'Search voucher code or package...',
            prefixIcon: const Icon(Icons.search),
            suffixIcon: _searchQuery.isNotEmpty
                ? IconButton(
                    icon: const Icon(Icons.clear),
                    onPressed: () {
                      _searchController.clear();
                      setState(() => _searchQuery = '');
                    },
                  )
                : null,
            border: OutlineInputBorder(
              borderRadius: BorderRadius.circular(12),
            ),
            isDense: true,
          ),
          onChanged: (value) => setState(() => _searchQuery = value),
        ),
        const SizedBox(height: 10),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('All'),
                selected: _selectedPackageId == null,
                onSelected: (_) => setState(() => _selectedPackageId = null),
              ),
              const SizedBox(width: 8),
              ..._packages.map(
                (pkg) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(pkg.name),
                    selected: _selectedPackageId == pkg.id,
                    onSelected: (_) =>
                        setState(() => _selectedPackageId = pkg.id),
                  ),
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 14),
        Text(
          'Available Vouchers (${availableList.length})',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (availableList.isEmpty)
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Text(
                hasActiveFilter
                    ? 'No matching available vouchers found.'
                    : 'No available vouchers. Tap top-right icon to import.',
              ),
            ),
          )
        else
          ...availableList.map(
            (v) => Card(
              child: ListTile(
                title: Text(
                  v.code,
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
                subtitle: Text('${v.packageName} • ${v.price.toStringAsFixed(0)}'),
                trailing: FilledButton(
                  onPressed: () => _sellAndCopyVoucher(v),
                  child: const Text('Copy & Sell'),
                ),
              ),
            ),
          ),
        const SizedBox(height: 20),
        Text(
          'Sold Vouchers (${soldList.length})',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        if (soldList.isEmpty && hasActiveFilter)
          const Card(
            child: Padding(
              padding: EdgeInsets.all(16),
              child: Text('No matching sold vouchers found.'),
            ),
          )
        else
          ...soldList.map(
            (v) => Card(
              child: ListTile(
                title: Text(v.code),
                subtitle: Text('${v.packageName} • Sold ${v.price.toStringAsFixed(0)}'),
                trailing: const Chip(label: Text('SOLD')),
              ),
            ),
          ),
      ],
    );
  }

  Widget _buildPackagesTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        FilledButton.icon(
          onPressed: _openAddPackageDialog,
          icon: const Icon(Icons.add),
          label: const Text('Add Package'),
        ),
        const SizedBox(height: 12),
        ..._packages.map((p) {
          final remaining = _vouchers
              .where((v) => v.packageId == p.id && v.status == VoucherStatus.available)
              .length;
          return Card(
            child: ListTile(
              title: Text(p.name),
              subtitle: Text('${p.label} • Price: ${p.price.toStringAsFixed(0)}'),
              trailing: Text('Left: $remaining'),
            ),
          );
        }),
      ],
    );
  }

  Widget _buildReportsTab() {
    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Today Revenue: ${_todayRevenue.toStringAsFixed(0)}'),
                const SizedBox(height: 4),
                Text('Monthly Revenue: ${_monthRevenue.toStringAsFixed(0)}'),
                const Divider(height: 24),
                const Text(
                  'Database Backup & Restore',
                  style: TextStyle(fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 8,
                  children: [
                    FilledButton.icon(
                      onPressed: _isBusyBackup ? null : _handleSaveBackup,
                      icon: const Icon(Icons.save_alt),
                      label: const Text('Save Backup (.db)'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isBusyBackup ? null : _handleShareBackup,
                      icon: const Icon(Icons.share),
                      label: const Text('Share Backup'),
                    ),
                    OutlinedButton.icon(
                      onPressed: _isBusyBackup ? null : _handleRestoreBackup,
                      icon: const Icon(Icons.restore),
                      label: const Text('Restore (.db)'),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 12),
        Text(
          'Sales History (${_sales.length})',
          style: Theme.of(context).textTheme.titleMedium,
        ),
        const SizedBox(height: 8),
        ..._sales.map(
          (s) => Card(
            child: ListTile(
              title: Text('${s.voucherCode} (${s.packageName})'),
              subtitle: Text(s.soldAt.toString()),
              trailing: Text('+${s.amount.toStringAsFixed(0)}'),
            ),
          ),
        ),
      ],
    );
  }
}
