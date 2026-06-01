import 'dart:math' as math;
import 'package:flutter/material.dart';

class DetectedDevice {
  final String mac;
  final String name;
  final int rssi;
  final bool isTrusted;

  DetectedDevice({required this.mac, required this.name, required this.rssi, required this.isTrusted});
}

class RadarPainter extends CustomPainter {
  final List<DetectedDevice> devices;

  RadarPainter(this.devices);

  @override
  void paint(Canvas canvas, Size size) {
    final center = Offset(size.width / 2, size.height / 2);
    final maxRadius = size.width / 2;

    // 1. Gambar Lingkaran Radar (Background)
    final bgPaint = Paint()
      ..color = Colors.cyan.withOpacity(0.1)
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.0;

    for (var i = 1; i <= 4; i++) {
      canvas.drawCircle(center, maxRadius * (i / 4), bgPaint);
    }

    // 2. Gambar Garis Silang
    canvas.drawLine(Offset(center.dx, 0), Offset(center.dx, size.height), bgPaint);
    canvas.drawLine(Offset(0, center.dy), Offset(size.width, center.dy), bgPaint);

    // 3. Gambar Perangkat (Dots)
    for (var device in devices) {
      // Mapping RSSI ke Jarak (Radius)
      // Kita asumsikan -30dBm adalah pusat, -95dBm adalah pinggir luar
      double normalizedDistance = (device.rssi.abs() - 30) / (95 - 30);
      normalizedDistance = normalizedDistance.clamp(0.0, 1.0);
      double r = normalizedDistance * maxRadius;

      // Beri sudut acak berdasarkan MAC address agar posisi titik tidak menumpuk
      double angle = (device.mac.hashCode % 360) * (math.pi / 180);

      double x = center.dx + r * math.cos(angle);
      double y = center.dy + r * math.sin(angle);

      final dotPaint = Paint()
        ..color = device.isTrusted ? Colors.greenAccent : Colors.redAccent
        ..style = PaintingStyle.fill;

      // Efek Glow untuk perangkat asing
      if (!device.isTrusted) {
        canvas.drawCircle(Offset(x, y), 8, dotPaint);
      }

      canvas.drawCircle(Offset(x, y), 4, dotPaint);
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => true;
}