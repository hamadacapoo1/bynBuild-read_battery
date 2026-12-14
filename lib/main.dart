import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const BatteryCheckerApp());
}

class BatteryCheckerApp extends StatelessWidget {
  const BatteryCheckerApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'فاحص البطارية',
      debugShowCheckedModeBanner: false,
      locale: const Locale('ar'),
      supportedLocales: const [Locale('ar')],
      localizationsDelegates: const [
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      theme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF00897B),
          brightness: Brightness.light,
        ),
        fontFamily: 'sans-serif',
      ),
      darkTheme: ThemeData(
        useMaterial3: true,
        colorScheme: ColorScheme.fromSeed(
          seedColor: const Color(0xFF26A69A),
          brightness: Brightness.dark,
        ),
      ),
      themeMode: ThemeMode.system,
      home: const HomeScreen(),
    );
  }
}

class LithiumCalculator {
  static const List<List<double>> _curve = [
    [4.20, 100.0],
    [4.15, 95.0],
    [4.11, 90.0],
    [4.08, 85.0],
    [4.02, 80.0],
    [3.98, 75.0],
    [3.95, 70.0],
    [3.91, 65.0],
    [3.87, 60.0],
    [3.85, 55.0],
    [3.84, 50.0],
    [3.82, 45.0],
    [3.80, 40.0],
    [3.79, 35.0],
    [3.77, 30.0],
    [3.75, 25.0],
    [3.73, 20.0],
    [3.71, 15.0],
    [3.69, 10.0],
    [3.61, 5.0],
    [3.27, 1.0],
    [3.00, 0.0],
  ];

  static double voltageToPercentage(double cellVoltage) {
    if (cellVoltage >= 4.20) return 100.0;
    if (cellVoltage <= 3.00) return 0.0;

    for (int i = 0; i < _curve.length - 1; i++) {
      final vHigh = _curve[i][0];
      final pHigh = _curve[i][1];
      final vLow = _curve[i + 1][0];
      final pLow = _curve[i + 1][1];

      if (cellVoltage <= vHigh && cellVoltage >= vLow) {
        final ratio = (cellVoltage - vLow) / (vHigh - vLow);
        return pLow + ratio * (pHigh - pLow);
      }
    }
    return 0.0;
  }

  static String getStatusLabel(double voltage) {
    if (voltage > 4.23) return 'جهد مرتفع (تحقق من الشاحن)';
    if (voltage >= 4.10) return 'ممتلئة تقريباً';
    if (voltage >= 3.85) return 'جيدة جداً';
    if (voltage >= 3.70) return 'متوسطة (جهد اسمي)';
    if (voltage >= 3.45) return 'منخفضة - تحتاج شحن';
    if (voltage >= 3.00) return 'فارغة تقريباً';
    return 'تفريغ عميق (خطر على الخلية)';
  }

  static Color getStatusColor(double percentage) {
    if (percentage >= 60) return const Color(0xFF2E7D32);
    if (percentage >= 25) return const Color(0xFFEF6C00);
    return const Color(0xFFC62828);
  }
}

class ReadingRecord {
  final String id;
  final String label;
  final double voltage;
  final int cells;
  final double percentage;
  final String source;
  final String timestamp;

  ReadingRecord({
    required this.id,
    required this.label,
    required this.voltage,
    required this.cells,
    required this.percentage,
    required this.source,
    required this.timestamp,
  });

  Map<String, dynamic> toJson() => {
        'id': id,
        'label': label,
        'voltage': voltage,
        'cells': cells,
        'percentage': percentage,
        'source': source,
        'timestamp': timestamp,
      };

  factory ReadingRecord.fromJson(Map<String, dynamic> json) => ReadingRecord(
        id: json['id'] ?? '',
        label: json['label'] ?? 'بطارية ليثيوم',
        voltage: (json['voltage'] as num?)?.toDouble() ?? 3.7,
        cells: (json['cells'] as num?)?.toInt() ?? 1,
        percentage: (json['percentage'] as num?)?.toDouble() ?? 50.0,
        source: json['source'] ?? 'يدوي',
        timestamp: json['timestamp'] ?? '',
      );
}

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  static const MethodChannel _usbChannel =
      MethodChannel('com.bynbuild.battery_checker/usb');
  static const EventChannel _usbStreamChannel =
      EventChannel('com.bynbuild.battery_checker/usb_stream');

  int _currentIndex = 0;

  bool _usbConnected = false;
  bool _usbReading = false;
  String _usbDeviceName = 'لا يوجد جهاز متصل عبر OTG';
  String _usbRawLine = '';
  double? _usbVoltage;
  String? _usbError;
  int _baudRate = 9600;
  StreamSubscription? _usbSub;

  double _manualVoltage = 3.85;
  int _cellCount = 1;
  final TextEditingController _voltageCtrl = TextEditingController(text: '3.85');
  final TextEditingController _nameCtrl = TextEditingController(text: 'خلية 18650');

  Map<String, dynamic> _phonePortInfo = {};
  Timer? _portTimer;

  List<ReadingRecord> _history = [];

  @override
  void initState() {
    super.initState();
    _loadHistory();
    _scanUsbDevices();
    _listenToUsbStream();
    _refreshPhonePort();
    _portTimer = Timer.periodic(const Duration(seconds: 2), (_) {
      if (_currentIndex == 1) {
        _refreshPhonePort();
      }
    });
  }

  @override
  void dispose() {
    _usbSub?.cancel();
    _portTimer?.cancel();
    _voltageCtrl.dispose();
    _nameCtrl.dispose();
    super.dispose();
  }

  Future<void> _loadHistory() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getStringList('battery_history') ?? [];
    setState(() {
      _history = raw
          .map((e) => ReadingRecord.fromJson(jsonDecode(e)))
          .toList()
          .reversed
          .toList();
    });
  }

  Future<void> _saveRecord(ReadingRecord record) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = [record, ..._history];
    final encoded = updated.reversed.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList('battery_history', encoded);
    setState(() {
      _history = updated;
    });
    if (mounted) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('تم حفظ قراءة البطارية في السجل')),
      );
    }
  }

  Future<void> _deleteRecord(String id) async {
    final prefs = await SharedPreferences.getInstance();
    final updated = _history.where((e) => e.id != id).toList();
    final encoded = updated.reversed.map((e) => jsonEncode(e.toJson())).toList();
    await prefs.setStringList('battery_history', encoded);
    setState(() {
      _history = updated;
    });
  }

  void _listenToUsbStream() {
    _usbSub = _usbStreamChannel.receiveBroadcastStream().listen(
      (dynamic event) {
        if (!mounted) return;
        final text = event.toString().trim();
        if (text.isEmpty) return;

        final match = RegExp(r'(\d+(?:\.\d+)?)').firstMatch(text);
        double? parsed;
        if (match != null) {
          final val = double.tryParse(match.group(1)!);
          if (val != null) {
            if (val > 100) {
              parsed = val / 1000.0;
            } else if (val >= 0.5 && val <= 30.0) {
              parsed = val;
            }
          }
        }

        setState(() {
          _usbRawLine = text;
          if (parsed != null) {
            _usbVoltage = parsed;
            _usbError = null;
          }
        });
      },
      onError: (err) {
        if (!mounted) return;
        setState(() {
          _usbError = 'انقطع الاتصال بالجهاز: $err';
          _usbReading = false;
        });
      },
    );
  }

  Future<void> _scanUsbDevices() async {
    try {
      final result = await _usbChannel.invokeMethod('scanDevices');
      if (!mounted) return;
      final map = Map<String, dynamic>.from(result ?? {});
      setState(() {
        _usbConnected = map['connected'] == true;
        _usbDeviceName = map['deviceName']?.toString() ?? 'لا يوجد جهاز متصل عبر OTG';
        _usbError = map['error']?.toString();
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _usbError = 'تعذر فحص منفذ USB: $e';
      });
    }
  }

  Future<void> _connectAndReadUsb() async {
    setState(() {
      _usbError = null;
    });
    try {
      final result = await _usbChannel.invokeMethod('connectSerial', {
        'baudRate': _baudRate,
      });
      if (!mounted) return;
      final map = Map<String, dynamic>.from(result ?? {});
      if (map['success'] == true) {
        setState(() {
          _usbConnected = true;
          _usbReading = true;
          _usbDeviceName = map['deviceName']?.toString() ?? _usbDeviceName;
        });
      } else {
        setState(() {
          _usbReading = false;
          _usbError = map['error']?.toString() ?? 'فشل فتح الاتصال التسلسلي';
        });
      }
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _usbReading = false;
        _usbError = 'خطأ في الاتصال: $e';
      });
    }
  }

  Future<void> _disconnectUsb() async {
    try {
      await _usbChannel.invokeMethod('disconnectSerial');
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      _usbReading = false;
    });
  }

  Future<void> _refreshPhonePort() async {
    try {
      final result = await _usbChannel.invokeMethod('getBatteryPortStatus');
      if (!mounted) return;
      setState(() {
        _phonePortInfo = Map<String, dynamic>.from(result ?? {});
      });
    } catch (_) {}
  }

  String _formatNow() {
    final now = DateTime.now();
    return '${now.year}/${now.month.toString().padLeft(2, '0')}/${now.day.toString().padLeft(2, '0')} - ${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
  }

  @override
  Widget build(BuildContext context) {
    final cs = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(
        title: const Text(
          'فاحص البطارية الذكي',
          style: TextStyle(fontWeight: FontWeight.bold),
        ),
        centerTitle: true,
        actions: [
          IconButton(
            tooltip: 'مخطط التوصيل الآمن',
            icon: const Icon(Icons.electrical_services_rounded),
            onPressed: _showWiringDialog,
          ),
        ],
      ),
      body: IndexedStack(
        index: _currentIndex,
        children: [
          _buildUsbOtgTab(cs),
          _buildManualAndPortTab(cs),
          _buildHistoryTab(cs),
        ],
      ),
      bottomNavigationBar: NavigationBar(
        selectedIndex: _currentIndex,
        onDestinationSelected: (idx) {
          setState(() => _currentIndex = idx);
          if (idx == 0) _scanUsbDevices();
          if (idx == 1) _refreshPhonePort();
        },
        destinations: const [
          NavigationDestination(
            icon: Icon(Icons.usb_outlined),
            selectedIcon: Icon(Icons.usb),
            label: 'قراءة USB OTG',
          ),
          NavigationDestination(
            icon: Icon(Icons.battery_charging_full_outlined),
            selectedIcon: Icon(Icons.battery_charging_full),
            label: 'حاسبة الفولت والمنفذ',
          ),
          NavigationDestination(
            icon: Icon(Icons.history_outlined),
            selectedIcon: Icon(Icons.history),
            label: 'السجل',
          ),
        ],
      ),
    );
  }

  Widget _buildUsbOtgTab(ColorScheme cs) {
    final voltage = _usbVoltage;
    final pct = voltage != null
        ? LithiumCalculator.voltageToPercentage(voltage)
        : null;
    final statusColor = pct != null
        ? LithiumCalculator.getStatusColor(pct)
        : cs.primary;

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Container(
          padding: const EdgeInsets.all(14),
          decoration: BoxDecoration(
            color: cs.errorContainer,
            borderRadius: BorderRadius.circular(16),
          ),
          child: Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Icon(Icons.warning_amber_rounded,
                  color: cs.onErrorContainer, size: 28),
              const SizedBox(width: 12),
              Expanded(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'تنبيه حماية الهاتف والبطارية',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        color: cs.onErrorContainer,
                        fontSize: 15,
                      ),
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'لا توصل سلكي البطارية مباشرة بـ OTG؛ لأن منفذ OTG يخرج 5V وقد يتلف الهاتف أو البطارية. استخدم دائرة قراءة جهد (Arduino / ESP32 / CH340) لقراءة الفولت بأمان.',
                      style: TextStyle(
                        color: cs.onErrorContainer,
                        fontSize: 13,
                        height: 1.4,
                      ),
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),

        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    CircleAvatar(
                      backgroundColor: _usbConnected
                          ? Colors.green.withOpacity(0.15)
                          : cs.surfaceContainerHighest,
                      child: Icon(
                        _usbConnected ? Icons.usb : Icons.usb_off,
                        color: _usbConnected ? Colors.green : cs.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            _usbConnected ? 'جهاز USB متصل' : 'في انتظار توصيل OTG',
                            style: const TextStyle(
                              fontWeight: FontWeight.bold,
                              fontSize: 16,
                            ),
                          ),
                          Text(
                            _usbDeviceName,
                            style: TextStyle(
                              color: cs.onSurfaceVariant,
                              fontSize: 13,
                            ),
                          ),
                        ],
                      ),
                    ),
                    IconButton(
                      onPressed: _scanUsbDevices,
                      icon: const Icon(Icons.refresh_rounded),
                      tooltip: 'تحديث الفحص',
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                Row(
                  children: [
                    const Text('سرعة البيانات (Baud):'),
                    const SizedBox(width: 12),
                    DropdownButton<int>(
                      value: _baudRate,
                      items: const [
                        DropdownMenuItem(value: 9600, child: Text('9600')),
                        DropdownMenuItem(value: 115200, child: Text('115200')),
                      ],
                      onChanged: _usbReading
                          ? null
                          : (val) {
                              if (val != null) setState(() => _baudRate = val);
                            },
                    ),
                    const Spacer(),
                    FilledButton.icon(
                      onPressed:
                          _usbReading ? _disconnectUsb : _connectAndReadUsb,
                      icon: Icon(_usbReading ? Icons.stop : Icons.play_arrow),
                      label: Text(_usbReading ? 'إيقاف' : 'بدء القراءة'),
                    ),
                  ],
                ),
                if (_usbError != null) ...[
                  const SizedBox(height: 10),
                  Text(
                    _usbError!,
                    style: TextStyle(color: cs.error, fontSize: 13),
                  ),
                ],
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        Card(
          elevation: 0,
          color: cs.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(vertical: 28, horizontal: 20),
            child: Column(
              children: [
                _BatteryGaugeWidget(
                  percentage: pct ?? 0,
                  voltage: voltage,
                  color: statusColor,
                ),
                const SizedBox(height: 16),
                Text(
                  voltage != null
                      ? LithiumCalculator.getStatusLabel(voltage)
                      : 'بانتظار إشارة الفولت من منفذ USB',
                  style: TextStyle(
                    fontSize: 16,
                    fontWeight: FontWeight.w600,
                    color: voltage != null ? statusColor : cs.onSurfaceVariant,
                  ),
                ),
                if (_usbRawLine.isNotEmpty) ...[
                  const SizedBox(height: 8),
                  Text(
                    'آخر إشارة: $_usbRawLine',
                    style: TextStyle(
                      fontSize: 12,
                      color: cs.onSurfaceVariant,
                    ),
                  ),
                ],
                if (voltage != null && pct != null) ...[
                  const SizedBox(height: 18),
                  OutlinedButton.icon(
                    onPressed: () {
                      _saveRecord(
                        ReadingRecord(
                          id: DateTime.now().millisecondsSinceEpoch.toString(),
                          label: 'قراءة USB OTG',
                          voltage: voltage,
                          cells: 1,
                          percentage: pct,
                          source: 'USB Serial',
                          timestamp: _formatNow(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.bookmark_add_outlined),
                    label: const Text('حفظ القراءة في السجل'),
                  ),
                ],
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildManualAndPortTab(ColorScheme cs) {
    final singleCellV = _manualVoltage / _cellCount;
    final pct = LithiumCalculator.voltageToPercentage(singleCellV);
    final color = LithiumCalculator.getStatusColor(pct);

    final isCharging = _phonePortInfo['isCharging'] == true;
    final portVoltageMv = _phonePortInfo['voltageMv'] ?? 0;
    final currentMa = _phonePortInfo['currentMa'] ?? 0;
    final chargeSource = _phonePortInfo['source'] ?? 'غير متصل';

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(24),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: Padding(
            padding: const EdgeInsets.all(18),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                const Text(
                  'حاسبة نسبة شحن الليثيوم (3.7V)',
                  style: TextStyle(fontSize: 17, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 4),
                Text(
                  'أدخل قراءة الفولت من الأفوميتر أو دائرة الفحص لمعرفة النسبة الحقيقية',
                  style: TextStyle(fontSize: 13, color: cs.onSurfaceVariant),
                ),
                const SizedBox(height: 20),
                Center(
                  child: _BatteryGaugeWidget(
                    percentage: pct,
                    voltage: _manualVoltage,
                    color: color,
                  ),
                ),
                const SizedBox(height: 12),
                Center(
                  child: Text(
                    LithiumCalculator.getStatusLabel(singleCellV),
                    style: TextStyle(
                      fontWeight: FontWeight.bold,
                      color: color,
                      fontSize: 15,
                    ),
                  ),
                ),
                const SizedBox(height: 20),
                Row(
                  children: [
                    const Text('عدد الخلايا (توالي):'),
                    const SizedBox(width: 12),
                    SegmentedButton<int>(
                      segments: const [
                        ButtonSegment(value: 1, label: Text('1S (3.7V)')),
                        ButtonSegment(value: 2, label: Text('2S (7.4V)')),
                        ButtonSegment(value: 3, label: Text('3S (11.1V)')),
                      ],
                      selected: {_cellCount},
                      onSelectionChanged: (set) {
                        final newCells = set.first;
                        setState(() {
                          _cellCount = newCells;
                          _manualVoltage = double.parse(
                              (3.85 * newCells).toStringAsFixed(2));
                          _voltageCtrl.text =
                              _manualVoltage.toStringAsFixed(2);
                        });
                      },
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Slider(
                  value: _manualVoltage.clamp(
                      2.8 * _cellCount, 4.25 * _cellCount),
                  min: 2.8 * _cellCount,
                  max: 4.25 * _cellCount,
                  divisions: 145 * _cellCount,
                  label: '${_manualVoltage.toStringAsFixed(2)} V',
                  onChanged: (val) {
                    setState(() {
                      _manualVoltage = double.parse(val.toStringAsFixed(2));
                      _voltageCtrl.text = _manualVoltage.toStringAsFixed(2);
                    });
                  },
                ),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _voltageCtrl,
                        keyboardType: const TextInputType.numberWithOptions(
                            decimal: true),
                        decoration: const InputDecoration(
                          labelText: 'قراءة الفولت (V)',
                          border: OutlineInputBorder(),
                          suffixText: 'فولت',
                        ),
                        onChanged: (txt) {
                          final v = double.tryParse(txt);
                          if (v != null && v > 0 && v <= 20) {
                            setState(() => _manualVoltage = v);
                          }
                        },
                      ),
                    ),
                    const SizedBox(width: 12),
                    Expanded(
                      child: TextField(
                        controller: _nameCtrl,
                        decoration: const InputDecoration(
                          labelText: 'اسم البطارية',
                          border: OutlineInputBorder(),
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 14),
                SizedBox(
                  width: double.infinity,
                  child: FilledButton.icon(
                    onPressed: () {
                      _saveRecord(
                        ReadingRecord(
                          id: DateTime.now().millisecondsSinceEpoch.toString(),
                          label: _nameCtrl.text.trim().isEmpty
                              ? 'بطارية ليثيوم'
                              : _nameCtrl.text.trim(),
                          voltage: _manualVoltage,
                          cells: _cellCount,
                          percentage: pct,
                          source: 'قياس يدوي',
                          timestamp: _formatNow(),
                        ),
                      );
                    },
                    icon: const Icon(Icons.save_rounded),
                    label: const Text('حفظ النتيجة في السجل'),
                  ),
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),

        Card(
          elevation: 0,
          color: cs.surfaceContainerLow,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(20),
          ),
          child: Padding(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    Icon(Icons.power_rounded, color: cs.primary),
                    const SizedBox(width: 8),
                    const Text(
                      'حالة منفذ Type-C بالهاتف الآن',
                      style:
                          TextStyle(fontWeight: FontWeight.bold, fontSize: 16),
                    ),
                    const Spacer(),
                    IconButton(
                      onPressed: _refreshPhonePort,
                      icon: const Icon(Icons.refresh),
                    ),
                  ],
                ),
                const Divider(),
                _infoRow('مصدر الطاقة المتصل:', chargeSource),
                _infoRow('حالة الشحن:', isCharging ? 'يشحن حالياً' : 'غير متصل بشاحن'),
                _infoRow('جهد بطارية الهاتف:',
                    '${(portVoltageMv / 1000.0).toStringAsFixed(2)} V'),
                _infoRow('تيار المنفذ:', '$currentMa mA'),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildHistoryTab(ColorScheme cs) {
    if (_history.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.battery_unknown_rounded,
                size: 64, color: cs.outline),
            const SizedBox(height: 12),
            Text(
              'لا توجد قياسات محفوظة بعد',
              style: TextStyle(color: cs.onSurfaceVariant, fontSize: 16),
            ),
          ],
        ),
      );
    }

    return ListView.separated(
      padding: const EdgeInsets.all(16),
      itemCount: _history.length,
      separatorBuilder: (_, __) => const SizedBox(height: 10),
      itemBuilder: (context, index) {
        final item = _history[index];
        final color = LithiumCalculator.getStatusColor(item.percentage);
        return Card(
          elevation: 0,
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(16),
            side: BorderSide(color: cs.outlineVariant),
          ),
          child: ListTile(
            leading: CircleAvatar(
              backgroundColor: color.withOpacity(0.15),
              child: Text(
                '${item.percentage.round()}%',
                style: TextStyle(
                  color: color,
                  fontWeight: FontWeight.bold,
                  fontSize: 12,
                ),
              ),
            ),
            title: Text(
              '${item.label} (${item.voltage.toStringAsFixed(2)}V)',
              style: const TextStyle(fontWeight: FontWeight.bold),
            ),
            subtitle: Text('${item.source} • ${item.timestamp}'),
            trailing: IconButton(
              icon: Icon(Icons.delete_outline, color: cs.error),
              onPressed: () => _deleteRecord(item.id),
            ),
          ),
        );
      },
    );
  }

  Widget _infoRow(String title, String value) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 6),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Text(title),
          Text(value, style: const TextStyle(fontWeight: FontWeight.bold)),
        ],
      ),
    );
  }

  void _showWiringDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('طريقة التوصيل الآمنة عبر OTG'),
        content: const SingleChildScrollView(
          child: Text(
            'لقراءة نسبة شحن بطارية 18650 (3.7V) على الهاتف عبر Type-C بأمان:\n\n'
            '1. استخدم قطعة Arduino Nano أو ESP32 أو مبرمجة CH340 + متحكم.\n'
            '2. وصل سالب البطارية (-) مع GND المتحكم.\n'
            '3. وصل موجب البطارية (+) إلى مدخل A0 في Arduino.\n'
            '4. ارفع كود يرسل الفولت عبر Serial.println(analogRead(A0) * (5.0 / 1023.0)); بسرعة 9600.\n'
            '5. وصل القطعة بالهاتف عبر وصلة OTG واضغط "بدء القراءة" في التطبيق.',
            style: TextStyle(height: 1.5),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('فهمت'),
          ),
        ],
      ),
    );
  }
}

class _BatteryGaugeWidget extends StatelessWidget {
  final double percentage;
  final double? voltage;
  final Color color;

  const _BatteryGaugeWidget({
    required this.percentage,
    required this.voltage,
    required this.color,
  });

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: 170,
      height: 170,
      child: CustomPaint(
        painter: _GaugePainter(
          progress: (percentage / 100.0).clamp(0.0, 1.0),
          color: color,
          bgColor: color.withOpacity(0.15),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                voltage != null ? '${percentage.round()}%' : '--%',
                style: TextStyle(
                  fontSize: 36,
                  fontWeight: FontWeight.bold,
                  color: color,
                ),
              ),
              const SizedBox(height: 4),
              Text(
                voltage != null
                    ? '${voltage!.toStringAsFixed(2)} V'
                    : '0.00 V',
                style: const TextStyle(
                  fontSize: 16,
                  fontWeight: FontWeight.w600,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _GaugePainter extends CustomPainter {
  final double progress;
  final Color color;
  final Color bgColor;

  _GaugePainter({
    required this.progress,
    required this.color,
    required this.bgColor,
  });

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final radius = (size.width / 2) - 12;
    const strokeWidth = 14.0;

    final bgPaint = Paint()
      ..color = bgColor
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    final fgPaint = Paint()
      ..color = color
      ..style = PaintingStyle.stroke
      ..strokeWidth = strokeWidth
      ..strokeCap = StrokeCap.round;

    canvas.drawCircle(center, radius, bgPaint);
    canvas.drawArc(
      Rect.fromCircle(center: center, radius: radius),
      -math.pi / 2,
      2 * math.pi * progress,
      false,
      fgPaint,
    );
  }

  @override
  bool shouldRepaint(covariant _GaugePainter oldDelegate) =>
      oldDelegate.progress != progress || oldDelegate.color != color;
}
