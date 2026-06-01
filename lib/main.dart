import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;
import 'dart:math' as math; // Ditambahkan untuk Radar
import 'package:flutter/material.dart';
import 'package:firebase_core/firebase_core.dart';
import 'package:firebase_database/firebase_database.dart';
import 'package:percent_indicator/percent_indicator.dart';
import 'package:fl_chart/fl_chart.dart';
import 'package:intl/intl.dart';
import 'firebase_options.dart';

void main() async {
  try {
    WidgetsFlutterBinding.ensureInitialized();
    await Firebase.initializeApp(options: DefaultFirebaseOptions.currentPlatform);
    runApp(const PCDashboardApp());
  } catch (e, stackTrace) {
    runApp(
      MaterialApp(
        home: Scaffold(
          backgroundColor: Colors.red[900],
          body: Padding(
            padding: const EdgeInsets.all(20.0),
            child: SingleChildScrollView(
              child: Text(
                "Aplikasi gagal jalan di awal!\n\nError:\n$e\n\nStacktrace:\n$stackTrace",
                style: const TextStyle(color: Colors.white, fontSize: 16),
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class PCDashboardApp extends StatelessWidget {
  const PCDashboardApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      theme: ThemeData.dark().copyWith(
        scaffoldBackgroundColor: const Color(0xFF15151E),
        textTheme: ThemeData.dark().textTheme.apply(fontFamily: 'Roboto'),
      ),
      home: const DashboardScreen(),
    );
  }
}

class DashboardScreen extends StatefulWidget {
  const DashboardScreen({super.key});

  @override
  State<DashboardScreen> createState() => _DashboardScreenState();
}

class _DashboardScreenState extends State<DashboardScreen> {
  late DatabaseReference databaseRef;
  late DatabaseReference databaseRefRadar;
  late String deviceId;
  Timer? _timer;
  final DateTime _appStartTime = DateTime.now();


  int _cpuUsage = 0;
  double _ramUsedGb = 0.0;
  double _ramTotalGb = 1.0;
  double _ramPercent = 0.0;
  double _diskUsedGb = 0.0;
  double _diskTotalGb = 1.0;
  double _diskPercent = 0.0;
  int _pingMs = 0;
  String _gpuName = "Mendeteksi...";
  String _lastSeen = "--:--:--";

  List<Map<String, dynamic>> _topProcesses = [];
  List<Map<String, dynamic>> _activePorts = [];
  List<Map<String, dynamic>> _usbDevices = [];

  // DATA BARU UNTUK RADAR
  List<DetectedDevice> _detectedDevices = [];

  final List<FlSpot> _cpuHistory = [];
  double _timeCounter = 0;

  late final AppLifecycleListener _listener;

  @override
  void initState() {
    super.initState();
    deviceId = Platform.localHostname;

    databaseRef = FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: "https://monitoringproject-b79fc-default-rtdb.firebaseio.com",
    ).ref("pc_metrics/$deviceId");


    databaseRef.child("status").onDisconnect().set("OFFLINE");
    databaseRef.child("last_seen").onDisconnect().set(0);

    _listener = AppLifecycleListener(onExitRequested: _handleExit);

    // LISTENER BARU UNTUK WHITE_LIST (LILYGO)
    FirebaseDatabase.instanceFor(
      app: Firebase.app(),
      databaseURL: "https://monitoringproject-b79fc-default-rtdb.firebaseio.com",
    ).ref("system_monitor/white_list").onValue.listen((event) {
      if (event.snapshot.value != null) {
        final Map<dynamic, dynamic> data = event.snapshot.value as Map<dynamic, dynamic>;
        List<DetectedDevice> tempDevices = [];
        data.forEach((key, value) {
          tempDevices.add(DetectedDevice(
            mac: value['mac_address'] ?? "",
            name: value['device_name'] ?? "Unknown",
            rssi: value['rssi'] ?? -100,
            isTrusted: value['is_trusted'] ?? false,
          ));
        });
        setState(() {
          _detectedDevices = tempDevices;
        });
      }
    });

    _fetchAndSendMetrics();
    _timer = Timer.periodic(const Duration(seconds: 2), (timer) {
      _fetchAndSendMetrics();
    });
  }

  Future<ui.AppExitResponse> _handleExit() async {
    try {
      await databaseRef.update({"status": "OFFLINE", "last_seen": 0});
    } catch (e) {
      debugPrint("Gagal kirim status offline: $e");
    }
    return ui.AppExitResponse.exit;
  }

  Future<void> _fetchAndSendMetrics() async {
    try {
      final processResult = await Process.run('powershell', [
        '-command',
        r'''
        $ram = Get-CimInstance Win32_OperatingSystem | Select-Object TotalVisibleMemorySize, FreePhysicalMemory
        $cpu = Get-CimInstance Win32_Processor | Measure-Object -Property LoadPercentage -Average
        $disk = Get-CimInstance Win32_LogicalDisk -Filter "DeviceID='C:'" | Select-Object Size, FreeSpace
        
        $ping = New-Object System.Net.NetworkInformation.Ping
        $reply = $ping.Send("8.8.8.8", 1000)
        $latency = if ($reply.Status -eq "Success") { $reply.RoundtripTime } else { -1 }

        $gpuObj = Get-CimInstance Win32_VideoController | Select-Object -First 1
        $gpuName = if ($gpuObj) { $gpuObj.Name } else { "Unknown" }

        # FITUR PORTS
        $ports = Get-NetTCPConnection | Where-Object { $_.State -eq 'Listen' } | 
                 Select-Object LocalPort, OwningProcess -Unique | 
                 Sort-Object LocalPort | Select-Object -First 8 | ForEach-Object {
                    $pName = (Get-Process -Id $_.OwningProcess -ErrorAction SilentlyContinue).Name
                    @{ Port = $_.LocalPort; Process = if($pName){$pName}else{"System"} }
                 }

        # FITUR USB
        $usb = Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'USB' -and $_.FriendlyName -ne $null } | 
               Select-Object FriendlyName, Status | Select-Object -First 8 | ForEach-Object {
                  @{ Name = $_.FriendlyName; Status = $_.Status }
               }

        $topProc = Get-Process | Sort-Object WorkingSet -Descending | Select-Object -First 8 | ForEach-Object {
            @{ Name = $_.Name; RamMb = [math]::Round($_.WorkingSet / 1MB, 1) }
        }

        @{ 
           TotalRam = $ram.TotalVisibleMemorySize; 
           FreeRam = $ram.FreePhysicalMemory; 
           CpuLoad = $cpu.Average;
           DiskTotal = $disk.Size;
           DiskFree = $disk.FreeSpace;
           PingMs = $latency;
           GpuName = $gpuName;
           TopProcesses = $topProc;
           ActivePorts = $ports;
           UsbDevices = $usb
        } | ConvertTo-Json -Depth 3
        ''',
      ]);

      if (processResult.exitCode != 0) throw Exception("PowerShell Error");

      final Map<String, dynamic> sysData = jsonDecode(processResult.stdout);


      final double totalRamKb = double.parse(sysData['TotalRam'].toString());
      final double freeRamKb = double.parse(sysData['FreeRam'].toString());
      final int cpuLoad = int.parse(sysData['CpuLoad'].toString());
      final double totalRamMb = totalRamKb / 1024;
      final double usedRamMb = totalRamMb - (freeRamKb / 1024);
      final double ramPercentage = totalRamMb > 0 ? (usedRamMb / totalRamMb) : 0.0;

      final double diskTotalBytes = double.parse(sysData['DiskTotal'].toString());
      final double diskFreeBytes = double.parse(sysData['DiskFree'].toString());
      final double dTotalGb = diskTotalBytes / (1024 * 1024 * 1024);
      final double dFreeGb = diskFreeBytes / (1024 * 1024 * 1024);
      final double dUsedGb = dTotalGb - dFreeGb;
      final double diskPercentage = dTotalGb > 0 ? (dUsedGb / dTotalGb) : 0.0;

      setState(() {
        _cpuUsage = cpuLoad;
        _ramUsedGb = usedRamMb / 1024;
        _ramTotalGb = totalRamMb / 1024;
        _ramPercent = ramPercentage;

        _diskTotalGb = dTotalGb;
        _diskUsedGb = dUsedGb;
        _diskPercent = diskPercentage;

        _pingMs = int.parse(sysData['PingMs'].toString());
        _gpuName = sysData['GpuName']?.toString() ?? "Unknown";
        _topProcesses = List<Map<String, dynamic>>.from(sysData['TopProcesses'] ?? []);
        _activePorts = List<Map<String, dynamic>>.from(sysData['ActivePorts'] ?? []);
        _usbDevices = List<Map<String, dynamic>>.from(sysData['UsbDevices'] ?? []);
        _lastSeen = DateFormat('HH:mm:ss').format(DateTime.now());

        _cpuHistory.add(FlSpot(_timeCounter, _cpuUsage.toDouble()));
        if (_cpuHistory.length > 20) _cpuHistory.removeAt(0);
        _timeCounter++;
      });


      databaseRef.update({ // Pake update agar tidak hapus node lain (white_list)
        "device_id": deviceId,
        "status": "ONLINE",
        "cpu_usage": _cpuUsage,
        "ram_percentage": (ramPercentage * 100).toStringAsFixed(2),
        "disk_percentage": (diskPercentage * 100).toStringAsFixed(2),
        "gpu_name": _gpuName,
        "ping_ms": _pingMs,
        "active_ports": _activePorts,
        "usb_devices": _usbDevices,
        "top_processes": _topProcesses,
        "last_seen": ServerValue.timestamp,
      });
    } catch (e) {
      debugPrint("Telemetry Error: $e");
    }
  }

  String _getUptime() {
    final diff = DateTime.now().difference(_appStartTime);
    return "${diff.inHours}h ${diff.inMinutes.remainder(60)}m ${diff.inSeconds.remainder(60)}s";
  }

  String _getFormattedGpuName() {
    if (_gpuName.length > 18) return "${_gpuName.substring(0, 18)}...";
    return _gpuName;
  }

  @override
  void dispose() {
    _timer?.cancel();
    _listener.dispose();
    super.dispose();
  }


  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: SingleChildScrollView(
        child: Padding(
          padding: const EdgeInsets.all(24.0),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              // --- HEADER ---
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  const Text(
                    "Sistem Monitor Pro",
                    style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: Colors.white),
                  ),
                  Row(
                    children: [
                      _buildTopMetric("NAMA PC", deviceId, Colors.cyanAccent),
                      const SizedBox(width: 20),
                      _buildTopMetric("KONEKSI", _pingMs == -1 ? "OFFLINE" : "${_pingMs}ms", _pingMs == -1 ? Colors.redAccent : Colors.greenAccent),
                      const SizedBox(width: 20),
                      _buildTopMetric("GRAFIS (GPU)", _getFormattedGpuName(), Colors.purpleAccent),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 25),

              // --- BARIS 1: CPU & RAM + RADAR (BARU) ---
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: Column(
                      children: [
                        Row(
                          children: [
                            Expanded(child: _buildGlassCard(height: 160, child: _buildCpuSection())),
                            const SizedBox(width: 20),
                            Expanded(child: _buildGlassCard(height: 160, child: _buildRamSection())),
                          ],
                        ),
                        const SizedBox(height: 20),
                        _buildGlassCard(height: 150, child: _buildDiskSection()),
                      ],
                    ),
                  ),
                  const SizedBox(width: 20),
                  // MODUL RADAR ANIMASI DISISI KANAN ATAS
                  Expanded(
                      flex: 1,
                      child: _buildGlassCard(
                          height: 330,
                          child: Column(
                            children: [
                              const Text("NETWORK RADAR (LILYGO)", style: TextStyle(color: Colors.grey, fontSize: 10, fontWeight: FontWeight.bold)),
                              const SizedBox(height: 15),
                              Expanded(child: AnimatedRadar(devices: _detectedDevices)),
                            ],
                          )
                      )
                  ),
                ],
              ),
              const SizedBox(height: 20),

              // --- BARIS 2: UPTIME & INFO LAIN ---
              Row(
                children: [
                  Expanded(child: _buildGlassCard(height: 130, child: _buildUptimeSection())),
                ],
              ),
              const SizedBox(height: 20),

              // --- BARIS 3: CHART & LISTS ---
              Row(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Expanded(
                    flex: 2,
                    child: Column(
                      children: [
                        _buildGlassCard(height: 280, child: _buildChartSection()),
                        const SizedBox(height: 20),
                        Row(
                          children: [
                            Expanded(child: _buildGlassCard(height: 250, child: _buildPortListSection())),
                            const SizedBox(width: 20),
                            Expanded(child: _buildGlassCard(height: 250, child: _buildUsbListSection())),
                          ],
                        ),
                      ],
                    ),
                  ),
                  const SizedBox(width: 20),
                  Expanded(flex: 1, child: _buildGlassCard(height: 550, child: _buildTopAppsSection())),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  // --- WIDGET HELPER TETAP SAMA ---
  Widget _buildCpuSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("PROSESOR (CPU)", style: TextStyle(color: Colors.grey, fontSize: 12)),
            Icon(Icons.memory, size: 18, color: Colors.grey),
          ],
        ),
        const Spacer(),
        Center(
          child: Text(
            "$_cpuUsage%",
            style: TextStyle(fontSize: 42, fontWeight: FontWeight.bold, color: _cpuUsage > 85 ? Colors.redAccent : const Color(0xFFC0D860)),
          ),
        ),
        const Spacer(),
        LinearPercentIndicator(
          lineHeight: 8.0,
          percent: _cpuUsage / 100,
          backgroundColor: Colors.white12,
          progressColor: _cpuUsage > 85 ? Colors.redAccent : const Color(0xFFC0D860),
          barRadius: const Radius.circular(10),
          padding: EdgeInsets.zero,
        ),
      ],
    );
  }

  Widget _buildRamSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("MEMORI (RAM)", style: TextStyle(color: Colors.grey, fontSize: 12)),
            Icon(Icons.speed, size: 18, color: Colors.grey),
          ],
        ),
        const Spacer(),
        Center(
          child: CircularPercentIndicator(
            radius: 45.0,
            lineWidth: 10.0,
            percent: _ramPercent.clamp(0.0, 1.0),
            center: Text("${_ramUsedGb.toStringAsFixed(1)} GB", style: const TextStyle(fontWeight: FontWeight.bold, fontSize: 16)),
            progressColor: _ramPercent > 0.85 ? Colors.redAccent : const Color(0xFF82B1FF),
            backgroundColor: Colors.white12,
            circularStrokeCap: CircularStrokeCap.round,
          ),
        ),
        const Spacer(),
      ],
    );
  }

  Widget _buildDiskSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("STORAGE (C:)", style: TextStyle(color: Colors.grey, fontSize: 12)),
            Icon(Icons.storage, size: 18, color: Colors.grey),
          ],
        ),
        const Spacer(),
        Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("${_diskUsedGb.round()} GB Terpakai", style: const TextStyle(fontWeight: FontWeight.bold)),
            Text("${_diskTotalGb.round()} GB Total", style: const TextStyle(color: Colors.grey)),
          ],
        ),
        const SizedBox(height: 10),
        LinearPercentIndicator(
          lineHeight: 12.0,
          percent: _diskPercent.clamp(0.0, 1.0),
          backgroundColor: Colors.white12,
          progressColor: _diskPercent > 0.9 ? Colors.redAccent : Colors.orangeAccent,
          barRadius: const Radius.circular(10),
          padding: EdgeInsets.zero,
        ),
      ],
    );
  }

  Widget _buildUptimeSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text("UPTIME", style: TextStyle(color: Colors.grey, fontSize: 12)),
        const SizedBox(height: 10),
        Text(_getUptime(), style: const TextStyle(fontSize: 18, fontWeight: FontWeight.bold)),
        const Spacer(),
        Row(
          children: [
            Icon(Icons.circle, color: _pingMs == -1 ? Colors.red : Colors.greenAccent, size: 10),
            const SizedBox(width: 8),
            const Text("Agen Aktif", style: TextStyle(color: Colors.grey, fontSize: 12)),
          ],
        ),
        Text("Sync: $_lastSeen", style: const TextStyle(color: Colors.white24, fontSize: 10)),
      ],
    );
  }

  Widget _buildChartSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Text(
          "CPU LOAD HISTORY (%)",
          style: TextStyle(color: Colors.grey, fontSize: 12, fontWeight: FontWeight.bold),
        ),
        const SizedBox(height: 15),
        Expanded(
          child: LineChart(
            LineChartData(
              gridData: const FlGridData(show: true, drawVerticalLine: true),
              titlesData: FlTitlesData(
                leftTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 40,
                    getTitlesWidget: (value, meta) => Text(value.toInt().toString(), style: const TextStyle(color: Colors.grey, fontSize: 10)),
                  ),
                ),
                bottomTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                topTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
                rightTitles: const AxisTitles(sideTitles: SideTitles(showTitles: false)),
              ),
              borderData: FlBorderData(show: true, border: Border.all(color: Colors.white12)),
              minY: 0,
              maxY: 100,
              lineBarsData: [
                LineChartBarData(
                  spots: _cpuHistory,
                  isCurved: true,
                  color: const Color(0xFF82B1FF),
                  barWidth: 3,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(show: true, color: const Color(0xFF82B1FF).withOpacity(0.1)),
                ),
              ],
            ),
          ),
        ),
      ],
    );
  }

  Widget _buildPortListSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("NETWORK PORTS", style: TextStyle(color: Colors.grey, fontSize: 12, fontWeight: FontWeight.bold)),
            Icon(Icons.lan, size: 16, color: Colors.cyanAccent),
          ],
        ),
        const Divider(color: Colors.white12),
        Expanded(child: _buildList(_activePorts, (i) => "Port ${i['Port']}", (i) => "${i['Process']}")),
      ],
    );
  }

  Widget _buildUsbListSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("USB DEVICES", style: TextStyle(color: Colors.grey, fontSize: 12, fontWeight: FontWeight.bold)),
            Icon(Icons.usb, size: 16, color: Colors.purpleAccent),
          ],
        ),
        const Divider(color: Colors.white12),
        Expanded(child: _buildList(_usbDevices, (i) => "${i['Name']}", (i) => "${i['Status']}")),
      ],
    );
  }

  Widget _buildTopAppsSection() {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Row(
          mainAxisAlignment: MainAxisAlignment.spaceBetween,
          children: [
            Text("TOP RAM APPS", style: TextStyle(color: Colors.grey, fontSize: 12, fontWeight: FontWeight.bold)),
            Icon(Icons.list_alt, size: 18, color: Colors.grey),
          ],
        ),
        const Divider(color: Colors.white12),
        Expanded(child: _buildList(_topProcesses, (i) => "${i['Name']}", (i) => "${i['RamMb']} MB")),
      ],
    );
  }

  Widget _buildList(List list, String Function(dynamic) t, String Function(dynamic) s) {
    if (list.isEmpty) return const Center(child: Text("Mencari data...", style: TextStyle(color: Colors.white24, fontSize: 11)));
    return ListView.builder(
      itemCount: list.length,
      itemBuilder: (context, index) {
        final item = list[index];
        return Padding(
          padding: const EdgeInsets.symmetric(vertical: 8.0),
          child: Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(child: Text(t(item), style: const TextStyle(color: Colors.white, fontWeight: FontWeight.bold, fontSize: 12), overflow: TextOverflow.ellipsis)),
              Text(s(item), style: const TextStyle(color: Colors.orangeAccent, fontSize: 11)),
            ],
          ),
        );
      },
    );
  }

  Widget _buildTopMetric(String label, String value, Color valueColor) {
    return Column(crossAxisAlignment: CrossAxisAlignment.end, children: [
      Text(label, style: const TextStyle(color: Colors.grey, fontSize: 10, letterSpacing: 1.5)),
      const SizedBox(height: 4),
      Text(value, style: TextStyle(color: valueColor, fontWeight: FontWeight.bold, fontSize: 16)),
    ]);
  }

  Widget _buildGlassCard({required double height, required Widget child}) {
    return Container(
      height: height,
      padding: const EdgeInsets.all(20),
      decoration: BoxDecoration(
        color: const Color(0xFF2A2A35).withOpacity(0.6),
        borderRadius: BorderRadius.circular(16),
        border: Border.all(color: Colors.white.withOpacity(0.05), width: 1.5),
        boxShadow: [BoxShadow(color: Colors.black.withOpacity(0.2), blurRadius: 10, offset: const Offset(0, 5))],
      ),
      child: ClipRRect(child: BackdropFilter(filter: ui.ImageFilter.blur(sigmaX: 10, sigmaY: 10), child: child)),
    );
  }
}

// ==========================================
// MODUL RADAR (TIDAK MERUBAH KODE DIATAS)
// ==========================================

class DetectedDevice {
  final String mac;
  final String name;
  final int rssi;
  final bool isTrusted;
  DetectedDevice({required this.mac, required this.name, required this.rssi, required this.isTrusted});
}

class AnimatedRadar extends StatefulWidget {
  final List<DetectedDevice> devices;
  const AnimatedRadar({super.key, required this.devices});

  @override
  State<AnimatedRadar> createState() => _AnimatedRadarState();
}

class _AnimatedRadarState extends State<AnimatedRadar> with SingleTickerProviderStateMixin {
  late AnimationController _controller;
  Offset? _mousePos;

  @override
  void initState() {
    super.initState();
    _controller = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return MouseRegion(
      onHover: (event) => setState(() => _mousePos = event.localPosition),
      onExit: (event) => setState(() => _mousePos = null),
      child: GestureDetector(
        onTapDown: (details) => _showDeviceInfo(details.localPosition),
        child: AnimatedBuilder(
          animation: _controller,
          builder: (context, child) {
            return CustomPaint(
              size: Size.infinite,
              painter: RadarPainter(widget.devices, _controller.value * 2 * math.pi, _mousePos),
            );
          },
        ),
      ),
    );
  }

  void _showDeviceInfo(Offset tapPos) {
    final center = Offset(150, 150); // Sesuaikan dengan ukuran card
    final maxRadius = 150.0;

    for (var device in widget.devices) {
      double dist = (device.rssi.abs() - 30) / (95 - 30);
      dist = dist.clamp(0.0, 1.0) * maxRadius;
      double angle = (device.mac.hashCode % 360) * (math.pi / 180);
      Offset dotPos = Offset(center.dx + dist * math.cos(angle), center.dy + dist * math.sin(angle));

      if ((tapPos - dotPos).distance < 15) {
        showDialog(
          context: context,
          builder: (context) => AlertDialog(
            backgroundColor: const Color(0xFF2A2A35),
            title: Text("Device Info: ${device.mac}", style: const TextStyle(color: Colors.cyanAccent)),
            content: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("Signal (RSSI): ${device.rssi} dBm"),
                const SizedBox(height: 8),
                Text("Status: ${device.isTrusted ? 'TRUSTED' : 'UNTRUSTED'}"),
                const SizedBox(height: 8),
                Text("Source: LILYGO ESP32-WROOM"),
              ],
            ),
            actions: [
              TextButton(onPressed: () => Navigator.pop(context), child: const Text("CLOSE")),
            ],
          ),
        );
        break;
      }
    }
  }
}

class RadarPainter extends CustomPainter {
  final List<DetectedDevice> devices;
  final double scanAngle;
  final Offset? mousePosition;
  RadarPainter(this.devices, this.scanAngle, this.mousePosition);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = math.min(size.width, size.height) / 2;

    final bgPaint = Paint()..color = Colors.cyan.withOpacity(0.1)..style = PaintingStyle.stroke..strokeWidth = 1.0;
    for (var i = 1; i <= 4; i++) { canvas.drawCircle(center, maxRadius * (i / 4), bgPaint); }

    final sweepPaint = Paint()..shader = SweepGradient(
      center: Alignment.center,
      colors: [Colors.cyan.withOpacity(0.0), Colors.cyan.withOpacity(0.3)],
      stops: const [0.8, 1.0],
    ).createShader(Rect.fromCircle(center: center, radius: maxRadius));

    canvas.save();
    canvas.translate(center.dx, center.dy);
    canvas.rotate(scanAngle);
    canvas.translate(-center.dx, -center.dy);
    canvas.drawCircle(center, maxRadius, sweepPaint..style = PaintingStyle.fill);
    canvas.restore();

    for (var device in devices) {
      double dist = (device.rssi.abs() - 30) / (95 - 30);
      dist = dist.clamp(0.0, 1.0);
      double r = dist * maxRadius;
      double angle = (device.mac.hashCode % 360) * (math.pi / 180);
      double x = center.dx + r * math.cos(angle);
      double y = center.dy + r * math.sin(angle);

      Offset dotPos = Offset(x, y);
      bool isHovered = mousePosition != null && (mousePosition! - dotPos).distance < 10;

      final dotPaint = Paint()..color = device.isTrusted ? Colors.greenAccent : Colors.redAccent;

      // Efek Hover: Lingkaran putih di sekitar titik
      if (isHovered) {
        canvas.drawCircle(dotPos, 12, Paint()..color = Colors.white.withOpacity(0.3));
        // Gambar Teks singkat (MAC) di sebelah titik saat hover
        TextPainter(
          text: TextSpan(
            text: device.mac,
            style: const TextStyle(color: Colors.white, fontSize: 10, backgroundColor: Colors.black54),
          ),
          textDirection: ui.TextDirection.ltr,
        )..layout()..paint(canvas, Offset(x + 10, y - 10));
      }

      if (!device.isTrusted) canvas.drawCircle(dotPos, 6, dotPaint);
      canvas.drawCircle(dotPos, isHovered ? 5 : 3, dotPaint);
    }
  }
  @override
  bool shouldRepaint(RadarPainter oldDelegate) => true;
}