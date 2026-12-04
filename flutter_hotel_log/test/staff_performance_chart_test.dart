import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ramada_key_log/models/key_issuance.dart';
import 'package:ramada_key_log/models/staff_roster_member.dart';
import 'package:ramada_key_log/widgets/staff_performance_chart.dart';

void main() {
  group('Staff performance chart', () {
    test('aggregates issued quantities and excludes carry-forward entries', () {
      final metrics = StaffPerformanceChart.calculateMetrics(
        entries: [
          _issuance(id: '1', staff: 'Hanseef', qty: 3),
          _issuance(id: '2', staff: 'hanseef', qty: 2),
          _issuance(
            id: 'carry',
            staff: 'Hanseef',
            qty: 3,
            isCarriedForward: true,
          ),
          _issuance(id: '3', staff: 'Azizul', qty: 4),
        ],
        staffRoster: const [
          StaffRosterMember(
            id: 1,
            name: 'Hanseef',
            hours: '00:00 - 09:00',
            isActive: true,
          ),
          StaffRosterMember(
            id: 2,
            name: 'Jonayed',
            hours: '08:00 - 17:00',
            isActive: true,
          ),
        ],
      );

      expect(
        metrics.map((metric) => (metric.staffName, metric.keysIssued)),
        [
          ('Hanseef', 5),
          ('Azizul', 4),
          ('Jonayed', 0),
        ],
      );
    });

    testWidgets('hovering a donut slice reveals exact staff metrics',
        (tester) async {
      tester.view.physicalSize = const Size(720, 500);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: const Scaffold(
            body: StaffPerformanceChart(
              metrics: [
                StaffIssueMetric(staffName: 'Hanseef', keysIssued: 7),
                StaffIssueMetric(staffName: 'Azizul', keysIssued: 4),
              ],
            ),
          ),
        ),
      );

      final donut = find.byKey(
        const ValueKey('staff-performance-donut'),
      );
      expect(donut, findsOneWidget);
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('staff-performance-hover-metric'),
              ),
            )
            .data,
        'Issued key share • all recorded shifts',
      );

      final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
      await mouse.addPointer(location: Offset.zero);
      await tester.pump();
      final center = tester.getCenter(donut);
      const sweep = 7 / 11 * math.pi * 2;
      const angle = -math.pi / 2 + sweep / 2;
      final radius = tester.getSize(donut).shortestSide * 0.38;
      await mouse.moveTo(
        center + Offset(math.cos(angle) * radius, math.sin(angle) * radius),
      );
      await tester.pump();

      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('staff-performance-hover-metric'),
              ),
            )
            .data,
        'Hanseef • 7 keys issued',
      );
      expect(
        tester
            .widget<Tooltip>(
              find.byKey(const ValueKey('staff-performance-tooltip')),
            )
            .message,
        'Hanseef • 7 keys issued',
      );
      await tester.pumpAndSettle();
      expect(find.text('Hanseef • 7 keys issued'), findsWidgets);
    });

    testWidgets('light chart uses high-contrast labels and borders',
        (tester) async {
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          home: const Scaffold(
            body: StaffPerformanceChart(
              metrics: [
                StaffIssueMetric(staffName: 'Hanseef', keysIssued: 7),
                StaffIssueMetric(staffName: 'Azizul', keysIssued: 4),
              ],
            ),
          ),
        ),
      );

      final card = tester.widget<Card>(find.byType(Card));
      final shape = card.shape! as RoundedRectangleBorder;
      expect(shape.side.color, const Color(0xFFCBD5E1));
      expect(
        tester.widget<Text>(find.text('Staff performance')).style?.color,
        const Color(0xFF1D1B20),
      );
      expect(
        tester
            .widget<Text>(
              find.byKey(
                const ValueKey('staff-performance-hover-metric'),
              ),
            )
            .style
            ?.color
            ?.computeLuminance(),
        lessThan(0.3),
      );
    });
  });
}

KeyIssuanceItem _issuance({
  required String id,
  required String staff,
  required int qty,
  bool isCarriedForward = false,
}) =>
    KeyIssuanceItem(
      id: id,
      sNo: 1,
      shiftDate: '2026-10-28',
      shiftPeriod: 'Morning',
      issuedDateTime: '28-Oct-2026 08:00 AM',
      issuingStaff: staff,
      roomOrAccess: 'Room 101',
      qtyIssued: qty,
      isCarriedForward: isCarriedForward,
    );
