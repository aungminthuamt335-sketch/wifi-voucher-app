import 'dart:async';
import 'dart:io';

import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:google_mlkit_text_recognition/google_mlkit_text_recognition.dart';
import 'package:image_picker/image_picker.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';
import 'package:share_plus/share_plus.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:sqflite/sqflite.dart';
import 'package:webview_flutter/webview_flutter.dart';

void main() async {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const VoucherLedgerApp());
}

class VoucherLedgerApp extends StatelessWidget {
  const VoucherLedgerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Voucher Ledger',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const LedgerHomePage(),
    );
  }
}

class VoucherRecord {
  final int? id;
  final String code;
  final String packageName;
  final double price;
  final double dataQuotaMb;
  final double dataUsedMb;
  final String saleStatus; // 'Unsold', 'Sold'
  final String usageStatus; // 'Not used', 'In use', 'Expired'
  final String createdAt;

  VoucherRecord({
    this.id,
    required this.code,
    required this.packageName,
    required this.price,
    required this.dataQuotaMb,
    required this.dataUsedMb,
    required this.saleStatus,
    required this.usageStatus,
    required this.createdAt,
  });

  double get remainingMb =>
      (dataQuotaMb - dataUsedMb) < 0 ? 0 : (dataQuotaMb - dataUsedMb);

  Map<String, dynamic> toMap() {
    return {
      'id': id,
      'code': code,
      'package_name': packageName,
      'price': price,
      'data_quota_mb': dataQuotaMb,
      'data_used_mb': dataUsedMb,
      'sale_status': saleStatus,
      'usage_status': usageStatus,
      'created_at': createdAt,
    };
  }

  factory VoucherRecord.fromMap(Map<String, dynamic> map) {
    return VoucherRecord(
      id: map['id'] as int?,
      code: map['code'] as String,
      packageName: map['package_name'] as String,
      price: (map['price'] as num?)?.toDouble() ?? 0.0,
      dataQuotaMb: (map['data_quota_mb'] as num?)?.toDouble() ?? 0.0,
      dataUsedMb: (map['data_used_mb'] as num?)?.toDouble() ?? 0.0,
      saleStatus: map['sale_status'] as String? ?? 'Unsold',
      usageStatus: map['usage_status'] as String? ?? 'Not used',
      createdAt: map['created_at'] as String,
    );
  }
}

String _formatMb(double mb) {
  if (mb >= 1024) {
    return '${(mb / 1024).toStringAsFixed(2)} GB';
  }
  return '${mb.toStringAsFixed(0)} MB';
}

String _normalizeUrl(String raw) {
  var u = raw.trim();
  if (u.isEmpty) return 'http://192.168.110.1';
  if (!u.startsWith('http://') && !u.startsWith('https://')) {
    u = 'http://$u';
  }
  while (u.endsWith('/')) {
    u = u.substring(0, u.length - 1);
  }
  return u;
}

class LedgerDatabase {
  static final LedgerDatabase instance = LedgerDatabase._init();
  static Database? _database;
  LedgerDatabase._init();

  Future<String> getDbFilePath() async {
    final folder = await getDatabasesPath();
    return p.join(folder, 'voucher_screenshot_ledger.db');
  }

  Future<Database> get database async {
    if (_database != null) return _database!;
    final path = await getDbFilePath();
    _database = await openDatabase(
      path,
      version: 2,
      onCreate: (db, version) async {
        await db.execute('''
          CREATE TABLE vouchers (
            id INTEGER PRIMARY KEY AUTOINCREMENT,
            code TEXT NOT NULL UNIQUE,
            package_name TEXT NOT NULL,
            price REAL NOT NULL DEFAULT 0,
            data_quota_mb REAL NOT NULL DEFAULT 0,
            data_used_mb REAL NOT NULL DEFAULT 0,
            sale_status TEXT NOT NULL DEFAULT 'Unsold',
            usage_status TEXT NOT NULL DEFAULT 'Not used',
            created_at TEXT NOT NULL
          )
        ''');
      },
      onUpgrade: (db, oldVersion, newVersion) async {
        if (oldVersion < 2) {
          await db.execute(
            'ALTER TABLE vouchers ADD COLUMN data_quota_mb REAL NOT NULL DEFAULT 0',
          );
          await db.execute(
            'ALTER TABLE vouchers ADD COLUMN data_used_mb REAL NOT NULL DEFAULT 0',
          );
        }
      },
    );
    return _database!;
  }

  Future<void> closeDB() async {
    if (_database != null) {
      await _database!.close();
      _database = null;
    }
  }

  Future<int> upsertBatch(List<VoucherRecord> items) async {
    if (items.isEmpty) return 0;
    final db = await database;
    final batch = db.batch();
    for (final item in items) {
      batch.insert(
        'vouchers',
        item.toMap(),
        conflictAlgorithm: ConflictAlgorithm.replace,
      );
    }
    final res = await batch.commit(noResult: false);
    return res.length;
  }

  Future<List<VoucherRecord>> queryVouchers({
    String filter = 'All',
    String search = '',
  }) async {
    final db = await database;
    final wheres = <String>[];
    final args = <dynamic>[];

    switch (filter) {
      case 'Unsold':
        wheres.add("sale_status = 'Unsold'");
        break;
      case 'Sold':
        wheres.add("sale_status = 'Sold'");
        break;
      case 'In use':
        wheres.add("usage_status = 'In use'");
        break;
      case 'Not used':
        wheres.add("usage_status = 'Not used'");
        break;
      case 'Expired':
        wheres.add("usage_status = 'Expired'");
        break;
    }

    if (search.trim().isNotEmpty) {
      wheres.add('(code LIKE ? OR package_name LIKE ?)');
      final q = '%${search.trim()}%';
      args.addAll([q, q]);
    }

    final rows = await db.query(
      'vouchers',
      where: wheres.isEmpty ? null : wheres.join(' AND '),
      whereArgs: args.isEmpty ? null : args,
      orderBy: 'id DESC',
    );
    return rows.map((r) => VoucherRecord.fromMap(r)).toList();
  }

  Future<void> toggleSale(VoucherRecord item) async {
    final db = await database;
    final next = item.saleStatus == 'Sold' ? 'Unsold' : 'Sold';
    await db.update(
      'vouchers',
      {'sale_status': next},
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<void> cycleUsage(VoucherRecord item) async {
    final db = await database;
    final next = switch (item.usageStatus) {
      'Not used' => 'In use',
      'In use' => 'Expired',
      _ => 'Not used',
    };
    await db.update(
      'vouchers',
      {'usage_status': next},
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<void> updateDataUsed(VoucherRecord item, double usedMb) async {
    final db = await database;
    await db.update(
      'vouchers',
      {'data_used_mb': usedMb < 0 ? 0 : usedMb},
      where: 'id = ?',
      whereArgs: [item.id],
    );
  }

  Future<void> deleteById(int id) async {
    final db = await database;
    await db.delete('vouchers', where: 'id = ?', whereArgs: [id]);
  }
}

class GatewayWebViewPage extends StatefulWidget {
  final String gatewayUrl;

  const GatewayWebViewPage({
    super.key,
    required this.gatewayUrl,
  });

  @override
  State<GatewayWebViewPage> createState() => _GatewayWebViewPageState();
}

class _GatewayWebViewPageState extends State<GatewayWebViewPage> {
  late final WebViewController _controller;
  int _progress = 0;

  @override
  void initState() {
    super.initState();
    final targetUrl = _normalizeUrl(widget.gatewayUrl);
    _controller = WebViewController()
      ..setJavaScriptMode(JavaScriptMode.unrestricted)
      ..setNavigationDelegate(
        NavigationDelegate(
          onProgress: (p) {
            if (mounted) setState(() => _progress = p);
          },
        ),
      )
      ..loadRequest(Uri.parse(targetUrl));
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(
        title: Text(_normalizeUrl(widget.gatewayUrl)),
        actions: [
          IconButton(
            tooltip: 'Back',
            onPressed: () async {
              if (await _controller.canGoBack()) {
                await _controller.goBack();
              }
            },
            icon: const Icon(Icons.arrow_back_ios_new),
          ),
          IconButton(
            tooltip: 'Reload',
            onPressed: () => _controller.reload(),
            icon: const Icon(Icons.refresh),
          ),
        ],
        bottom: _progress < 100
            ? PreferredSize(
                preferredSize: const Size.fromHeight(3),
                child: LinearProgressIndicator(value: _progress / 100),
              )
            : null,
      ),
      body: WebViewWidget(controller: _controller),
    );
  }
}

class LedgerHomePage extends StatefulWidget {
  const LedgerHomePage({super.key});

  @override
  State<LedgerHomePage> createState() => _LedgerHomePageState();
}

class _LedgerHomePageState extends State<LedgerHomePage> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _searchCtrl = TextEditingController();
  String _selectedFilter = 'All';
  String _gatewayUrl = 'http://192.168.110.1';
  List<VoucherRecord> _items = [];
  bool _loading = true;
  bool _scanning = false;

  @override
  void initState() {
    super.initState();
    _initAll();
  }

  @override
  void dispose() {
    _searchCtrl.dispose();
    super.dispose();
  }

  Future<void> _initAll() async {
    final prefs = await SharedPreferences.getInstance();
    final savedUrl = prefs.getString('gateway_url') ?? 'http://192.168.110.1';
    if (mounted) {
      setState(() => _gatewayUrl = _normalizeUrl(savedUrl));
    }
    await _refresh();
  }

  Future<void> _refresh() async {
    setState(() => _loading = true);
    final list = await LedgerDatabase.instance.queryVouchers(
      filter: _selectedFilter,
      search: _searchCtrl.text,
    );
    if (!mounted) return;
    setState(() {
      _items = list;
      _loading = false;
    });
  }

  void _snack(String msg) {
    if (!mounted) return;
    ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(msg)));
  }

  Future<void> _editGatewayUrlDialog() async {
    final ctrl = TextEditingController(text: _gatewayUrl);
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Gateway URL'),
        content: TextField(
          controller: ctrl,
          decoration: const InputDecoration(
            labelText: 'e.g. http://192.168.110.1 or remote URL',
            border: OutlineInputBorder(),
          ),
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
    if (ok == true) {
      final normalized = _normalizeUrl(ctrl.text);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('gateway_url', normalized);
      if (mounted) setState(() => _gatewayUrl = normalized);
      _snack('Gateway URL saved: $normalized');
    }
  }

  void _openGatewayPage() {
    Navigator.of(context).push(
      MaterialPageRoute(
        builder: (_) => GatewayWebViewPage(gatewayUrl: _gatewayUrl),
      ),
    );
  }

  double _parseQuotaMbFromPackage(String pkg) {
    final gbMatch = RegExp(r'(\d+(?:\.\d+)?)\s*GB', caseSensitive: false)
        .firstMatch(pkg);
    if (gbMatch != null) {
      return (double.tryParse(gbMatch.group(1)!) ?? 0) * 1024;
    }
    final mbMatch = RegExp(r'(\d+(?:\.\d+)?)\s*MB', caseSensitive: false)
        .firstMatch(pkg);
    if (mbMatch != null) {
      return double.tryParse(mbMatch.group(1)!) ?? 0;
    }
    return 2048;
  }

  Future<void> _scanScreenshot() async {
    if (_scanning) return;
    try {
      final picked = await _picker.pickImage(source: ImageSource.gallery);
      if (picked == null) return;

      setState(() => _scanning = true);
      final inputImage = InputImage.fromFilePath(picked.path);
      final recognizer = TextRecognizer(script: TextRecognitionScript.latin);
      final recognized = await recognizer.processImage(inputImage);
      await recognizer.close();

      final raw = recognized.text;
      final codeMatches = RegExp(r'\b\d{6,14}\b').allMatches(raw);
      final codes = <String>[];
      for (final m in codeMatches) {
        final c = m.group(0)!.trim();
        if (!codes.contains(c)) codes.add(c);
      }

      final lower = raw.toLowerCase();
      String detectedUsage = 'Not used';
      if (lower.contains('in use')) {
        detectedUsage = 'In use';
      } else if (lower.contains('expired')) {
        detectedUsage = 'Expired';
      }

      final pkgMatch = RegExp(
        r'\b(\d+\s*(?:GB|MB|Day|Days|Hr|Hrs|Hour|Hours))\b',
        caseSensitive: false,
      ).firstMatch(raw);
      final detectedPkg = pkgMatch?.group(1)?.replaceAll(' ', '') ?? '2GB';
      final quotaMb = _parseQuotaMbFromPackage(detectedPkg);

      if (mounted) setState(() => _scanning = false);

      if (codes.isEmpty) {
        _snack('No voucher codes detected in screenshot.');
        return;
      }

      await _showConfirmOcrDialog(
        detectedCodes: codes,
        defaultPkg: detectedPkg,
        defaultPrice: '1000',
        defaultQuotaMb: quotaMb.toStringAsFixed(0),
        defaultUsedMb: '0',
        defaultUsage: detectedUsage,
        defaultSale: 'Unsold',
      );
    } catch (e) {
      if (mounted) setState(() => _scanning = false);
      _snack('Screenshot scan error: $e');
    }
  }

  Future<void> _showConfirmOcrDialog({
    required List<String> detectedCodes,
    required String defaultPkg,
    required String defaultPrice,
    required String defaultQuotaMb,
    required String defaultUsedMb,
    required String defaultUsage,
    required String defaultSale,
  }) async {
    final codesCtrl = TextEditingController(text: detectedCodes.join('\n'));
    final pkgCtrl = TextEditingController(text: defaultPkg);
    final priceCtrl = TextEditingController(text: defaultPrice);
    final quotaCtrl = TextEditingController(text: defaultQuotaMb);
    final usedCtrl = TextEditingController(text: defaultUsedMb);
    String sale = defaultSale;
    String usage = defaultUsage;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setD) => AlertDialog(
          title: const Text('Save Vouchers & Data Usage'),
          content: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                TextField(
                  controller: codesCtrl,
                  maxLines: 4,
                  decoration: const InputDecoration(
                    labelText: 'Voucher Codes (one per line)',
                    border: OutlineInputBorder(),
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: pkgCtrl,
                        decoration: const InputDecoration(
                          labelText: 'Package',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: priceCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Price (Ks)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: quotaCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Quota (MB)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    Expanded(
                      child: TextField(
                        controller: usedCtrl,
                        keyboardType: TextInputType.number,
                        decoration: const InputDecoration(
                          labelText: 'Used (MB)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: sale,
                  decoration: const InputDecoration(
                    labelText: 'Sale Status',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                        value: 'Unsold', child: Text('Unsold (မရောင်းရသေး)')),
                    DropdownMenuItem(
                        value: 'Sold', child: Text('Sold (ရောင်းပြီး)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setD(() => sale = v);
                  },
                ),
                const SizedBox(height: 10),
                DropdownButtonFormField<String>(
                  value: usage,
                  decoration: const InputDecoration(
                    labelText: 'Usage Status',
                    border: OutlineInputBorder(),
                  ),
                  items: const [
                    DropdownMenuItem(
                        value: 'Not used',
                        child: Text('Not used (မသုံးရသေး)')),
                    DropdownMenuItem(
                        value: 'In use', child: Text('In use (သုံးနေ)')),
                    DropdownMenuItem(
                        value: 'Expired', child: Text('Expired (သက်တမ်းကုန်)')),
                  ],
                  onChanged: (v) {
                    if (v != null) setD(() => usage = v);
                  },
                ),
              ],
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx, false),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(ctx, true),
              child: const Text('Save All'),
            ),
          ],
        ),
      ),
    );

    if (confirmed != true) return;
    final list = codesCtrl.text
        .split(RegExp(r'[\r\n,;\s]+'))
        .map((e) => e.trim())
        .where((e) => e.isNotEmpty)
        .toSet()
        .toList();

    if (list.isEmpty) {
      _snack('No codes to save.');
      return;
    }

    final priceVal = double.tryParse(priceCtrl.text.trim()) ?? 0.0;
    final quotaVal = double.tryParse(quotaCtrl.text.trim()) ?? 0.0;
    final usedVal = double.tryParse(usedCtrl.text.trim()) ?? 0.0;
    final pkgVal = pkgCtrl.text.trim().isEmpty ? '2GB' : pkgCtrl.text.trim();
    final now = DateTime.now().toIso8601String();

    final records = list
        .map(
          (c) => VoucherRecord(
            code: c,
            packageName: pkgVal,
            price: priceVal,
            dataQuotaMb: quotaVal,
            dataUsedMb: usedVal,
            saleStatus: sale,
            usageStatus: usage,
            createdAt: now,
          ),
        )
        .toList();

    final count = await LedgerDatabase.instance.upsertBatch(records);
    await _refresh();
    _snack('Saved $count vouchers to ledger.');
  }

  Future<void> _editDataUsedDialog(VoucherRecord item) async {
    final ctrl = TextEditingController(text: item.dataUsedMb.toStringAsFixed(0));
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text('Update Data Used (${item.code})'),
        content: TextField(
          controller: ctrl,
          keyboardType: TextInputType.number,
          decoration: const InputDecoration(
            labelText: 'Data Used (MB)',
            border: OutlineInputBorder(),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(ctx, true),
            child: const Text('Update'),
          ),
        ],
      ),
    );
    if (ok == true) {
      final val = double.tryParse(ctrl.text.trim()) ?? item.dataUsedMb;
      await LedgerDatabase.instance.updateDataUsed(item, val);
      await _refresh();
    }
  }

  Future<void> _exportCsv() async {
    if (_items.isEmpty) {
      _snack('No records to export.');
      return;
    }
    final buf = StringBuffer();
    buf.writeln(
      'code,package,price,data_quota_mb,data_used_mb,remaining_mb,sale_status,usage_status,created_at',
    );
    for (final v in _items) {
      buf.writeln(
        '${v.code},${v.packageName},${v.price},${v.dataQuotaMb},${v.dataUsedMb},${v.remainingMb},${v.saleStatus},${v.usageStatus},${v.createdAt}',
      );
    }
    final dir = await getTemporaryDirectory();
    final file = File(
      p.join(dir.path, 'voucher_ledger_${DateTime.now().millisecondsSinceEpoch}.csv'),
    );
    await file.writeAsString(buf.toString());
    await Share.shareXFiles([XFile(file.path)], text: 'Voucher Ledger CSV');
  }

  Future<void> _backupDb() async {
    await LedgerDatabase.instance.closeDB();
    final dbPath = await LedgerDatabase.instance.getDbFilePath();
    final src = File(dbPath);
    if (!await src.exists()) {
      await _refresh();
      _snack('Database not found.');
      return;
    }
    final dir = await getTemporaryDirectory();
    final out = File(
      p.join(dir.path, 'voucher_ledger_backup_${DateTime.now().millisecondsSinceEpoch}.db'),
    );
    await src.copy(out.path);
    await Share.shareXFiles([XFile(out.path)], text: 'Voucher Ledger DB Backup');
    await _refresh();
  }

  Future<void> _restoreDb() async {
    final res = await FilePicker.platform.pickFiles(type: FileType.any);
    final path = res?.files.first.path;
    if (path == null || path.isEmpty) return;
    await LedgerDatabase.instance.closeDB();
    final dbPath = await LedgerDatabase.instance.getDbFilePath();
    await File(path).copy(dbPath);
    await _refresh();
    _snack('Database restored.');
  }

  @override
  Widget build(BuildContext context) {
    final unsoldCount = _items.where((e) => e.saleStatus == 'Unsold').length;
    final soldCount = _items.where((e) => e.saleStatus == 'Sold').length;
    final soldAmount = _items
        .where((e) => e.saleStatus == 'Sold')
        .fold<double>(0, (sum, e) => sum + e.price);
    final totalUsedMb =
        _items.fold<double>(0, (sum, e) => sum + e.dataUsedMb);

    const filters = ['All', 'Unsold', 'Sold', 'Not used', 'In use', 'Expired'];

    return Scaffold(
      appBar: AppBar(
        title: const Text('Voucher Ledger'),
        actions: [
          IconButton(
            tooltip: 'Open Gateway',
            onPressed: _openGatewayPage,
            icon: const Icon(Icons.router),
          ),
          IconButton(
            tooltip: 'Gateway URL',
            onPressed: _editGatewayUrlDialog,
            icon: const Icon(Icons.link),
          ),
          IconButton(
            tooltip: 'Pick Screenshot (OCR)',
            onPressed: _scanning ? null : _scanScreenshot,
            icon: _scanning
                ? const SizedBox(
                    width: 18,
                    height: 18,
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : const Icon(Icons.image_search),
          ),
          IconButton(
            tooltip: 'Export CSV',
            onPressed: _exportCsv,
            icon: const Icon(Icons.file_download),
          ),
          IconButton(
            tooltip: 'Backup DB',
            onPressed: _backupDb,
            icon: const Icon(Icons.upload_file),
          ),
          IconButton(
            tooltip: 'Restore DB',
            onPressed: _restoreDb,
            icon: const Icon(Icons.download),
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: () => _showConfirmOcrDialog(
          detectedCodes: const [],
          defaultPkg: '2GB',
          defaultPrice: '1000',
          defaultQuotaMb: '2048',
          defaultUsedMb: '0',
          defaultUsage: 'Not used',
          defaultSale: 'Unsold',
        ),
        icon: const Icon(Icons.add),
        label: const Text('Add'),
      ),
      body: Column(
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 10, 12, 6),
            child: TextField(
              controller: _searchCtrl,
              onChanged: (_) => _refresh(),
              decoration: InputDecoration(
                hintText: 'Search code or package...',
                prefixIcon: const Icon(Icons.search),
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(12),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 4),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text('Unsold: $unsoldCount | Sold: $soldCount'),
                Text('Used: ${_formatMb(totalUsedMb)}'),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 2),
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceBetween,
              children: [
                Text(
                  'Sold Total: ${soldAmount.toStringAsFixed(0)} Ks',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
                Text(
                  _gatewayUrl.replaceFirst('http://', '').replaceFirst('https://', ''),
                  style: const TextStyle(fontSize: 12),
                ),
              ],
            ),
          ),
          SizedBox(
            height: 44,
            child: ListView.separated(
              padding: const EdgeInsets.symmetric(horizontal: 12),
              scrollDirection: Axis.horizontal,
              itemCount: filters.length,
              separatorBuilder: (_, __) => const SizedBox(width: 8),
              itemBuilder: (ctx, i) {
                final f = filters[i];
                return ChoiceChip(
                  label: Text(f),
                  selected: _selectedFilter == f,
                  onSelected: (_) {
                    setState(() => _selectedFilter = f);
                    _refresh();
                  },
                );
              },
            ),
          ),
          const Divider(height: 8),
          Expanded(
            child: _loading
                ? const Center(child: CircularProgressIndicator())
                : _items.isEmpty
                    ? const Center(child: Text('No voucher records yet.'))
                    : ListView.builder(
                        itemCount: _items.length,
                        itemBuilder: (ctx, i) {
                          final v = _items[i];
                          final isSold = v.saleStatus == 'Sold';
                          return ListTile(
                            leading: Icon(
                              isSold ? Icons.sell : Icons.inventory_2_outlined,
                              color: isSold ? Colors.orange : Colors.teal,
                            ),
                            title: Text(
                              '${v.code}  (${v.price.toStringAsFixed(0)} Ks)',
                              style:
                                  const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Text(
                              '${v.packageName} • Used: ${_formatMb(v.dataUsedMb)} / Rem: ${_formatMb(v.remainingMb)}\nSale: ${v.saleStatus} • Use: ${v.usageStatus}',
                            ),
                            isThreeLine: true,
                            trailing: Row(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                IconButton(
                                  tooltip: 'Edit Data Used',
                                  icon: const Icon(Icons.data_usage),
                                  onPressed: () => _editDataUsedDialog(v),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    await LedgerDatabase.instance.toggleSale(v);
                                    await _refresh();
                                  },
                                  child: Text(isSold ? 'Unsold' : 'Mark Sold'),
                                ),
                                TextButton(
                                  onPressed: () async {
                                    await LedgerDatabase.instance.cycleUsage(v);
                                    await _refresh();
                                  },
                                  child: const Text('Use'),
                                ),
                                IconButton(
                                  icon: const Icon(Icons.delete_outline),
                                  onPressed: () async {
                                    if (v.id != null) {
                                      await LedgerDatabase.instance
                                          .deleteById(v.id!);
                                      await _refresh();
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
