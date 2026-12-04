import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:ramada_key_log/widgets/inventory_distribution_chart.dart';

void main() {
  testWidgets('hovering a segment highlights and reveals its exact metric',
      (tester) async {
    tester.view.physicalSize = const Size(720, 500);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);

    await tester.pumpWidget(
      MaterialApp(
        theme: ThemeData.light(),
        home: const Scaffold(
          body: Padding(
            padding: EdgeInsets.all(16),
            child: InventoryDistributionChart(
              metrics: [
                InventoryMetric(
                  label: 'Total Keys',
                  count: 60,
                  color: Color(0xFFE85D75),
                ),
                InventoryMetric(
                  label: 'Handover Issued',
                  count: 40,
                  color: Color(0xFF3B9AE1),
                ),
              ],
            ),
          ),
        ),
      ),
    );

    final donut = find.byKey(
      const ValueKey('inventory-distribution-donut'),
    );
    final mouse = await tester.createGesture(kind: PointerDeviceKind.mouse);
    await mouse.addPointer(location: Offset.zero);
    await tester.pump();

    final center = tester.getCenter(donut);
    const angle = -math.pi / 2 + (60 / 100 * math.pi * 2) / 2;
    final radius = tester.getSize(donut).shortestSide * 0.37;
    await mouse.moveTo(
      center + Offset(math.cos(angle) * radius, math.sin(angle) * radius),
    );
    await tester.pump();

    expect(
      find.descendant(of: donut, matching: find.text('60')),
      findsOneWidget,
    );
    expect(find.text('Total Keys'), findsWidgets);
    expect(
      tester
          .widget<Tooltip>(
            find.byKey(const ValueKey('inventory-distribution-tooltip')),
          )
          .message,
      'Total Keys • 60',
    );
    await tester.pumpAndSettle();
    expect(find.text('Total Keys • 60'), findsOneWidget);
  });

  testWidgets('legend tap opens the selected metric summary', (tester) async {
    String? selectedMetric;
    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: InventoryDistributionChart(
            metrics: const [
              InventoryMetric(
                label: 'Available at Desk',
                count: 12,
                color: Color(0xFFB387E8),
              ),
            ],
            onMetricTap: (label) => selectedMetric = label,
          ),
        ),
      ),
    );

    await tester.tap(find.text('Available at Desk'));
    expect(selectedMetric, 'Available at Desk');
  });

  testWidgets('inventory labels and counts remain readable in both themes',
      (tester) async {
    const metric = InventoryMetric(
      label: 'Total Keys',
      count: 70,
      color: Color(0xFFE85D75),
    );
    for (final theme in [ThemeData.light(), ThemeData.dark()]) {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData.light(),
          darkTheme: ThemeData.dark(),
          themeMode: theme.brightness == Brightness.light
              ? ThemeMode.light
              : ThemeMode.dark,
          home: const Scaffold(
            body: InventoryDistributionChart(metrics: [metric]),
          ),
        ),
      );

      final totalCount = find.descendant(
        of: find.byKey(const ValueKey('inventory-metric-Total Keys')),
        matching: find.text('70'),
      );
      final expectedTextColor = theme.brightness == Brightness.light
          ? const Color(0xFF1F2937)
          : theme.colorScheme.onSurface;
      expect(tester.widget<Text>(totalCount).style?.color, expectedTextColor);
      expect(
        tester
            .widget<Text>(
              find.descendant(
                of: find.byKey(
                  const ValueKey('inventory-metric-Total Keys'),
                ),
                matching: find.text('Total Keys'),
              ),
            )
            .style
            ?.color,
        expectedTextColor,
      );
      if (theme.brightness == Brightness.light) {
        final legendItem = tester.widget<Container>(
          find
              .ancestor(
                of: find.text('Total Keys').last,
                matching: find.byType(Container),
              )
              .first,
        );
        expect(
          (legendItem.decoration! as BoxDecoration).border!.top.color,
          const Color(0xFFCBD5E1),
        );
      }
    }
  });
}
