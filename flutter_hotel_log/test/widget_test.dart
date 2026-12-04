import 'dart:async';
import 'dart:convert';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:intl/intl.dart';
import 'package:ramada_key_log/main.dart';
import 'package:ramada_key_log/services/api_service.dart';
import 'package:shared_preferences/shared_preferences.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('signup, persistent login session, role and logout',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    expect(
      (jsonDecode(_activeRosterJson()) as List)
          .map(
            (staff) => (
              (staff as Map<String, dynamic>)['name'],
              staff['hours'],
            ),
          )
          .toList(),
      [
        ('Jonayed', '08:00 - 17:00'),
        ('Azizul', '15:00 - 00:00'),
        ('Wahaj', '12:00 - 21:00'),
        ('Hanseef', '00:00 - 09:00'),
        ('Supervisor Hania', '08:00 - 17:00'),
        ('Manager Mehbuba', '08:00 - 17:00'),
      ],
    );
    final storedLogs = <Map<String, dynamic>>[];
    final requests = <http.Request>[];
    var nextId = 1;
    final service = ApiService(
      client: MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST' && request.url.path == '/auth/signup') {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          expect(payload.containsKey('role'), isFalse);
          return http.Response(
            jsonEncode(_sessionJson(role: 'reception')),
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
              jsonEncode(_sessionJson(role: 'reception')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          expect(
            request.headers['authorization'],
            'Bearer reception-session',
          );
          return http.Response(jsonEncode(_userJson(role: 'reception')), 200);
        }
        if (request.method == 'POST' && request.url.path == '/auth/logout') {
          return http.Response('{"message":"signed out"}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/auth/forgot-password') {
          expect(
            (jsonDecode(request.body) as Map<String, dynamic>)['username'],
            'rehan',
          );
          return http.Response('{"message":"request received"}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          expect(request.headers['authorization'], 'Bearer reception-session');
          return http.Response(jsonEncode(storedLogs.reversed.toList()), 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response('{"shift_period":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        if (request.method == 'POST' && request.url.path == '/logs') {
          expect(request.headers['authorization'], 'Bearer reception-session');
          final item = Map<String, dynamic>.from(
            jsonDecode(request.body) as Map<String, dynamic>,
          );
          item['id'] = nextId++;
          storedLogs.add(item);
          return http.Response(jsonEncode(item), 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('Login'), findsOneWidget);
    expect(find.text('Admin access is provisioned by hotel management.'),
        findsOneWidget);
    final rememberOption = tester.widget<CheckboxListTile>(find.byKey(
      const ValueKey('auth:remember-username'),
    ));
    expect(rememberOption.title, isA<Text>());
    expect(
      (rememberOption.title! as Text).style!.color,
      RamadaColors.charcoalDark,
    );

    await tester.tap(find.text('Forgot password?'));
    await tester.pumpAndSettle();
    final forgotDialog = tester.widget<AlertDialog>(find.byType(AlertDialog));
    expect(forgotDialog.backgroundColor, RamadaColors.charcoalSurface);
    final usernameField = tester.widget<TextField>(
      find.byKey(const ValueKey('forgot-username')),
    );
    expect(usernameField.style?.color, Colors.white);
    expect(
      usernameField.decoration?.fillColor,
      RamadaColors.charcoalRaised,
    );
    expect(
      tester
          .widget<TextButton>(find.widgetWithText(TextButton, 'Cancel'))
          .style
          ?.foregroundColor
          ?.resolve({}),
      Colors.white,
    );
    expect(
      tester
          .widget<FilledButton>(
              find.widgetWithText(FilledButton, 'Request reset'))
          .style
          ?.backgroundColor
          ?.resolve({}),
      RamadaColors.burgundy,
    );
    await tester.enterText(
        find.byKey(const ValueKey('forgot-username')), 'rehan');
    await tester.tap(find.text('Request reset'));
    await tester.pumpAndSettle();
    expect(
      find.textContaining('If the account exists'),
      findsOneWidget,
    );
    final confirmationBanner = tester.widget<SnackBar>(find.byType(SnackBar));
    expect(confirmationBanner.behavior, SnackBarBehavior.floating);
    expect(
      confirmationBanner.backgroundColor,
      RamadaColors.charcoalSurface,
    );
    expect(
      tester
          .widget<Text>(find.textContaining('If the account exists'))
          .style
          ?.color,
      Colors.white,
    );
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('New staff member? Create account'));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Full name'), 'Rehan Ahmed');
    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.enterText(
      _field('Re-type password'),
      'frontdesk123',
    );
    await tester.ensureVisible(find.text('Sign Up'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Sign Up'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Rehan Ahmed'), findsOneWidget);
    expect(find.textContaining('Reception / Front Desk'), findsOneWidget);
    expect(find.byTooltip('Manage key stock'), findsNothing);

    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('+ Issue Key'));
    await tester.pumpAndSettle();
    final staffNameField = find.byKey(const ValueKey('issue:staff-name'));
    expect(staffNameField, findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    await tester.tap(staffNameField);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Jonayed (08:00 - 17:00)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('issue:check-out-date')));
    await tester.pumpAndSettle();
    expect(find.byType(CalendarDatePicker), findsOneWidget);
    await tester.tap(find.text('OK'));
    await tester.pumpAndSettle();
    final roomField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField && widget.decoration?.hintText == 'e.g. Room 405',
    );
    await tester.tap(roomField);
    await tester.enterText(roomField, 'Room 405');
    await tester.pump();
    expect(
      tester
          .widget<ElevatedButton>(
            find.ancestor(
              of: find.text('Issue'),
              matching: find.byType(ElevatedButton),
            ),
          )
          .onPressed,
      isNotNull,
    );
    await tester.tap(find.text('Issue'));
    await tester.pumpAndSettle();
    expect(
      requests.map((request) => '${request.method} ${request.url.path}'),
      contains('POST /logs'),
    );
    expect(storedLogs.single['room_no'], 'Room 405');
    expect(storedLogs.single['staff_name'], 'Jonayed');
    expect(
      storedLogs.single['check_out_date'],
      matches(RegExp(r'^\d{4}-\d{2}-\d{2}$')),
    );
    expect(find.byTooltip('Delete log (audited)'), findsOneWidget);
    expect(find.byTooltip('Correct log (audited)'), findsOneWidget);

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump();
    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(find.text('Welcome Back'), findsNothing);
    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    expect(find.text('Room 405'), findsOneWidget);
    expect(requests.any((request) => request.url.path == '/auth/me'), isTrue);

    await tester.tap(find.byTooltip('Logout'));
    await tester.pumpAndSettle();
    expect(find.text('Welcome Back'), findsOneWidget);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('auth_access_token'), isNull);

    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    expect(find.text('Room 405'), findsOneWidget);
  });

  testWidgets('admin session shows protected row controls', (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    var inventory = 70;
    final roster = List<Map<String, dynamic>>.from(
      jsonDecode(_activeRosterJson()) as List,
    );
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(jsonEncode(_sessionJson(role: 'admin')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          final includeInactive =
              request.url.queryParameters['include_inactive'] == 'true';
          return http.Response(
            jsonEncode(
              roster
                  .where(
                    (member) => includeInactive || member['is_active'] == true,
                  )
                  .toList(),
            ),
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/admin/staff-roster') {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          final added = {
            'id': 7,
            ...payload,
            'is_active': true,
          };
          roster.add(added);
          return http.Response(jsonEncode(added), 201);
        }
        if (request.method == 'PUT' &&
            request.url.path.startsWith('/admin/staff-roster/')) {
          final id = int.parse(request.url.path.split('/').last);
          final member = roster.firstWhere((item) => item['id'] == id);
          member.addAll(jsonDecode(request.body) as Map<String, dynamic>);
          return http.Response(jsonEncode(member), 200);
        }
        if (request.method == 'DELETE' &&
            request.url.path.startsWith('/admin/staff-roster/')) {
          final id = int.parse(request.url.path.split('/').last);
          roster.removeWhere((item) => item['id'] == id);
          return http.Response('{"message":"Staff member removed"}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response(
            jsonEncode({'total_inventory': inventory}),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response(
            jsonEncode([
              {
                'id': 42,
                'issued_date': DateTime.now().toIso8601String(),
                'staff_name': 'Admin',
                'room_no': 'Room 405',
                'qty_issue': 5,
                'qty_return': 2,
                'status': 'PENDING',
                'shift_date': _todayStamp(),
                'shift_period': _currentShift(),
              },
            ]),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'PUT' && request.url.path == '/admin/inventory') {
          final payload = jsonDecode(request.body) as Map<String, dynamic>;
          inventory = payload['total_inventory'] as int;
          return http.Response(
            jsonEncode({'total_inventory': inventory}),
            200,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/auth/me/password') {
          expect(request.headers['authorization'], 'Bearer admin-session');
          expect(
            jsonDecode(request.body),
            {
              'current_password': 'strong-password',
              'new_password': 'new-strong-password',
            },
          );
          return http.Response('{"message":"password changed"}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );
    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'admin');
    await tester.enterText(_field('Password'), 'strong-password');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();
    expect(find.text('Admin').first, findsOneWidget);
    expect(find.byTooltip('Manage key stock'), findsOneWidget);
    await tester.tap(find.byTooltip('Manage staff roster'));
    await tester.pumpAndSettle();
    expect(find.text('Manage Staff Roster'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('Jonayed'),
      ),
      findsOneWidget,
    );
    await tester.enterText(
      find.byKey(const ValueKey('roster:add-name')),
      'Night Supervisor',
    );
    await tester.enterText(
      find.byKey(const ValueKey('roster:add-hours')),
      '22:00 - 07:00',
    );
    await tester.tap(find.text('Add'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byType(AlertDialog).last,
        matching: find.text('Night Supervisor'),
      ),
      findsOneWidget,
    );
    await tester.tap(find.byType(Switch).first);
    await tester.pumpAndSettle();
    expect(
      roster.firstWhere((member) => member['name'] == 'Azizul')['is_active'],
      isFalse,
    );
    await tester.tap(find.widgetWithText(FilledButton, 'Close'));
    await tester.pumpAndSettle();
    expect(
        roster.any((member) => member['name'] == 'Night Supervisor'), isTrue);

    await tester.tap(find.byTooltip('Manage key stock'));
    await tester.pumpAndSettle();
    final inventoryField = find.byKey(const ValueKey('inventory-limit-field'));
    await tester.enterText(inventoryField, '2');
    await tester.tap(find.text('Save stock limit'));
    await tester.pumpAndSettle();
    expect(find.text('At least 3 keys are checked out.'), findsOneWidget);

    await tester.enterText(inventoryField, '80');
    await tester.tap(find.text('Save stock limit'));
    await tester.pumpAndSettle();
    expect(find.text('Key stock limit updated.'), findsOneWidget);
    expect(inventory, 80);
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Handover Issued'));
    await tester.pumpAndSettle();
    expect(find.textContaining('Scope:'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Change password'));
    await tester.pumpAndSettle();
    await tester.enterText(
      find.byKey(const ValueKey('change-password:current')),
      'strong-password',
    );
    await tester.enterText(
      find.byKey(const ValueKey('change-password:new')),
      'new-strong-password',
    );
    await tester.enterText(
      find.byKey(const ValueKey('change-password:confirm')),
      'new-strong-password',
    );
    await tester.tap(find.text('Change password'));
    await tester.pumpAndSettle();
    expect(find.text('Your password has been updated.'), findsOneWidget);
  });

  testWidgets(
      'return dialog uses the fixed staff roster, table numbering starts at one, and dark table colors stay readable',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'app_theme_mode': 'dark'});
    final logs = [
      _logJson(id: 41, room: 'Room 401', staff: 'Original Staff'),
      _logJson(id: 42, room: 'Room 402', staff: 'Original Staff'),
    ];
    Map<String, dynamic>? updatedPayload;
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode(_sessionJson(role: 'reception')),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response(jsonEncode(logs.reversed.toList()), 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response('{"shift_period":null}', 200);
        }
        if (request.method == 'PUT' && request.url.path == '/logs/42') {
          updatedPayload = jsonDecode(request.body) as Map<String, dynamic>;
          logs.last.addAll(updatedPayload!);
          return http.Response('{"message":"updated"}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    final table = tester.widget<DataTable>(find.byType(DataTable));
    expect(
      table.rows.map((row) => (row.cells.first.child as Text).data),
      ['1', '2'],
    );
    final tableCard = find.ancestor(
      of: find.byType(DataTable),
      matching: find.byType(Card),
    );
    expect(
      tester.getSize(find.byType(DataTable)).width,
      lessThanOrEqualTo(tester.getSize(tableCard.first).width),
    );
    final darkTableTheme =
        Theme.of(tester.element(find.byType(DataTable))).dataTableTheme;
    expect(darkTableTheme.headingTextStyle?.color, RamadaColors.goldLight);
    expect(darkTableTheme.dataTextStyle?.color, const Color(0xFFF1F1F1));

    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('staff-performance-donut')), findsOneWidget);
    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();

    final returnButton = find.widgetWithText(ElevatedButton, 'Return').first;
    await tester.ensureVisible(returnButton);
    await tester.pumpAndSettle();
    await tester.tap(returnButton);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('return:staff-name')), findsOneWidget);
    expect(find.byType(DropdownButtonFormField<String>), findsOneWidget);
    await tester.tap(find.text('Confirm Return'));
    await tester.pumpAndSettle();
    expect(find.text('Select a staff member.'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('return:staff-name')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Azizul (15:00 - 00:00)').last);
    await tester.pumpAndSettle();
    await tester.tap(find.text('Confirm Return'));
    await tester.pumpAndSettle();
    expect(updatedPayload?['received_by'], 'Azizul');
    expect(updatedPayload?['qty_return'], 3);
    expect(find.text('Returned'), findsOneWidget);
  });

  testWidgets('staff inventory refreshes after an admin-side stock update',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    var inventory = 70;
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode(_sessionJson(role: 'reception')),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response(jsonEncode({'total_inventory': inventory}), 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response('{"shift_period":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('inventory-metric-Total Keys')),
        matching: find.text('70'),
      ),
      findsOneWidget,
    );
    expect(find.byTooltip('Manage key stock'), findsNothing);

    inventory = 85;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(
      find.descendant(
        of: find.byKey(const ValueKey('inventory-metric-Total Keys')),
        matching: find.text('85'),
      ),
      findsOneWidget,
    );
  });

  testWidgets('front desk metrics include explicitly missing active keys',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final issuedAt = DateTime.now().subtract(const Duration(hours: 2));
    final returnedAt = issuedAt.add(const Duration(hours: 1));
    final activeLogs = [
      {
        ..._logJson(id: 51, room: 'Room 501', staff: 'Front Desk'),
        'issued_date': issuedAt.toIso8601String(),
        'qty_issue': 3,
        'qty_return': 1,
        'returned_time': returnedAt.toIso8601String(),
        'received_by': 'Front Desk',
        'status': 'MISSING',
        'is_missing': true,
        'missing_qty': 1,
      },
      {
        ..._logJson(id: 52, room: 'Room 502', staff: 'Front Desk'),
        'qty_issue': 3,
        'qty_return': 1,
      },
    ];
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode(_sessionJson(role: 'reception')),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response(jsonEncode(activeLogs), 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response('{"shift_period":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();

    for (final (label, count) in [
      ('Total Keys', '70'),
      ('Handover Issued', '3'),
      ('Return from Guest', '2'),
      ('Missing', '1'),
      ('Available at Desk', '66'),
    ]) {
      expect(
        find.descendant(
          of: find.byKey(ValueKey('inventory-metric-$label')),
          matching: find.text(count),
        ),
        findsOneWidget,
      );
    }

    await tester.tap(find.text('Key log').first);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('key-log-view-toggle')));
    await tester.pumpAndSettle();
    expect(find.text('Key issued'), findsWidgets);
    expect(find.text('Key returned'), findsNWidgets(2));
    expect(find.text('Key marked missing'), findsOneWidget);
    expect(find.textContaining('Received by Front Desk'), findsOneWidget);
    expect(
      find.text(DateFormat('d MMM yyyy · HH:mm').format(returnedAt)),
      findsOneWidget,
    );
  });

  testWidgets('staff can select a duty shift and manage logs with audit',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({'app_theme_mode': 'dark'});
    final activeShift = _currentShift();
    final logs = [
      {
        ..._logJson(id: 61, room: 'Room 601', staff: 'Jonayed'),
        'check_out_date': DateTime.now()
            .subtract(const Duration(days: 1))
            .toIso8601String()
            .substring(0, 10),
        'shift_period': activeShift,
      },
    ];
    String? assignedShift;
    var shiftEndpointMissing = false;
    final requests = <http.Request>[];
    final service = ApiService(
      client: MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
            jsonEncode(_sessionJson(role: 'reception')),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response(jsonEncode(logs), 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response(
            jsonEncode({
              'shift_date': request.url.queryParameters['shift_date'],
              'shift_period': assignedShift,
            }),
            200,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/staff/shift-assignment') {
          if (shiftEndpointMissing) {
            return http.Response('Not found', 404);
          }
          assignedShift = (jsonDecode(request.body)
              as Map<String, dynamic>)['shift_period'] as String;
          return http.Response(
            jsonEncode({
              'shift_date': (jsonDecode(request.body)
                  as Map<String, dynamic>)['shift_date'],
              'shift_period': assignedShift,
            }),
            200,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/logs/61/correction') {
          final correction = jsonDecode(request.body) as Map<String, dynamic>;
          logs.single.addAll(correction);
          return http.Response('{"message":"corrected and audited"}', 200);
        }
        if (request.method == 'DELETE' && request.url.path == '/logs/61') {
          logs.clear();
          return http.Response('{"message":"deleted and audited"}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'rehan');
    await tester.enterText(_field('Password'), 'frontdesk123');
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();

    expect(find.text('Operations overview'), findsOneWidget);
    expect(find.text('Export PDF/Excel'), findsOneWidget);
    expect(find.textContaining('Available ·'), findsOneWidget);
    await tester.tap(find.text('Export PDF/Excel'));
    await tester.pumpAndSettle();
    expect(find.text('Download PDF'), findsOneWidget);
    expect(find.text('Download Excel workbook'), findsOneWidget);
    await tester.tapAt(const Offset(12, 100));
    await tester.pumpAndSettle();
    expect(find.text('KEY INVENTORY'), findsOneWidget);
    expect(find.text('RAMADA BY WYNDHAM'), findsOneWidget);
    expect(find.byType(NavigationRail), findsOneWidget);
    await tester.tap(find.text('Key log').first);
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key-log-search-field')), findsOneWidget);
    final navbarBottom =
        tester.getBottomLeft(find.byType(PreferredSize).first).dy;
    final pageContentTop =
        tester.getTopLeft(find.byType(SingleChildScrollView).first).dy;
    expect(pageContentTop, closeTo(navbarBottom, 1));
    final keyOperationsTop = tester.getTopLeft(find.text('Key Operations')).dy;
    final keyLogSearchTop = tester
        .getTopLeft(find.byKey(const ValueKey('key-log-search-field')))
        .dy;
    expect(keyOperationsTop, lessThan(80));
    expect(keyLogSearchTop - keyOperationsTop, lessThan(65));
    expect(
      tester.getTopLeft(find.byKey(const ValueKey('key-log-filter-ALL'))).dy -
          keyLogSearchTop,
      lessThan(75),
    );
    expect(find.text('Long-Stay'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('key-log-view-toggle')));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key-log-timeline')), findsOneWidget);
    expect(find.text('Key issued'), findsOneWidget);
    expect(find.text('Room 601'), findsOneWidget);
    expect(find.textContaining('Jonayed on duty'), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('key-log-view-toggle')));
    await tester.pumpAndSettle();
    expect(find.byType(DataTable), findsOneWidget);
    expect(find.byKey(const ValueKey('key-log-filter-ALL')), findsOneWidget);
    expect(
        find.byKey(const ValueKey('key-log-filter-PENDING')), findsOneWidget);
    await tester.tap(find.byKey(const ValueKey('key-log-filter-RETURNED')));
    await tester.pumpAndSettle();
    expect(
      tester
          .widget<ChoiceChip>(
            find.byKey(const ValueKey('key-log-filter-RETURNED')),
          )
          .selected,
      isTrue,
    );
    await tester.tap(find.byKey(const ValueKey('key-log-filter-ALL')));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(DataTable))).brightness,
      Brightness.dark,
    );
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).selectedIndex,
      1,
    );
    expect(find.text('Reports'), findsNothing);
    expect(find.text('Admin tools'), findsNothing);
    expect(find.byKey(const ValueKey('reports:download-latest')), findsNothing);
    await tester.tap(find.byTooltip('Light theme'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(Card).first)).cardTheme.color,
      Colors.white,
    );
    await tester.tap(find.byTooltip('Dark theme'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Search Room'));
    await tester.pumpAndSettle();
    expect(find.byKey(const ValueKey('key-log-search-field')), findsOneWidget);
    expect(
        tester
            .widget<TextField>(
              find.byKey(const ValueKey('key-log-search-field')),
            )
            .focusNode
            ?.hasFocus,
        isTrue);
    await tester.enterText(
      find.byKey(const ValueKey('key-log-search-field')),
      'Room 601',
    );
    await tester.pumpAndSettle();
    expect(find.text('1 entries'), findsOneWidget);
    await tester.enterText(
      find.byKey(const ValueKey('key-log-search-field')),
      '',
    );
    await tester.pumpAndSettle();
    await tester.tap(find.text('Overview'));
    await tester.pumpAndSettle();
    tester.view.physicalSize = const Size(1440, 1000);
    await tester.pumpAndSettle();
    expect(
      tester.widget<NavigationRail>(find.byType(NavigationRail)).extended,
      isTrue,
    );
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(390, 844);
    await tester.pumpAndSettle();
    expect(find.byType(NavigationRail), findsNothing);
    expect(find.byType(NavigationBar), findsOneWidget);
    expect(tester.takeException(), isNull);
    tester.view.physicalSize = const Size(1280, 1000);
    await tester.pumpAndSettle();

    final shiftDropdown = find.byKey(const ValueKey('dashboard:duty-shift'));
    final otherShift = activeShift == 'Morning (08:00 - 17:00)'
        ? 'Afternoon (15:00 - 00:00)'
        : 'Morning (08:00 - 17:00)';
    await tester.ensureVisible(shiftDropdown);
    await tester.pumpAndSettle();
    await tester.tap(shiftDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(otherShift).last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(shiftDropdown).value,
      otherShift,
    );
    expect(assignedShift, otherShift);
    expect(
      requests.any(
        (request) =>
            request.method == 'PUT' &&
            request.url.path == '/staff/shift-assignment' &&
            jsonDecode(request.body)['shift_period'] == otherShift,
      ),
      isTrue,
    );

    await tester.tap(shiftDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(activeShift).last);
    await tester.pumpAndSettle();
    shiftEndpointMissing = true;
    await tester.tap(shiftDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(otherShift).last);
    await tester.pumpAndSettle();
    expect(
      tester.widget<DropdownButton<String>>(shiftDropdown).value,
      otherShift,
    );
    final preferences = await SharedPreferences.getInstance();
    expect(
      preferences.getString(
        'duty_shift_2_${DateFormat('yyyy-MM-dd').format(DateTime.now())}',
      ),
      otherShift,
    );
    expect(find.textContaining('404'), findsNothing);
    await tester.tap(shiftDropdown);
    await tester.pumpAndSettle();
    await tester.tap(find.text(activeShift).last);
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('View staff roster'));
    await tester.pumpAndSettle();
    expect(find.text('Staff Roster'), findsOneWidget);
    expect(find.text('Jonayed'), findsWidgets);
    expect(find.byType(Switch), findsNothing);
    expect(find.byTooltip('Edit staff member'), findsNothing);
    expect(find.byTooltip('Remove staff member'), findsNothing);
    expect(find.byKey(const ValueKey('roster:add-name')), findsNothing);
    await tester.tap(find.widgetWithText(FilledButton, 'Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    await tester.dragFrom(const Offset(200, 500), const Offset(0, -300));
    await tester.pumpAndSettle();
    final correctButton = find.byTooltip('Correct log (audited)');
    await tester.ensureVisible(correctButton);
    await tester.tap(correctButton);
    await tester.pumpAndSettle();
    final roomField = find.byWidgetPredicate(
      (widget) =>
          widget is TextField &&
          widget.decoration?.labelText == 'Room / Access',
    );
    await tester.ensureVisible(roomField);
    await tester.enterText(roomField, 'Room 602');
    await tester.tap(find.text('Save Correction'));
    await tester.pumpAndSettle();
    expect(logs.single['room_no'], 'Room 602');
    expect(
      requests.any(
        (request) =>
            request.method == 'PUT' &&
            request.url.path == '/logs/61/correction',
      ),
      isTrue,
    );

    final deleteButton = find.byTooltip('Delete log (audited)');
    await tester.ensureVisible(deleteButton);
    await tester.tap(deleteButton);
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(FilledButton, 'Delete'));
    await tester.pumpAndSettle();
    expect(logs, isEmpty);
    expect(find.text('Room 602'), findsNothing);
    expect(
      requests.any(
        (request) =>
            request.method == 'DELETE' && request.url.path == '/logs/61',
      ),
      isTrue,
    );
  });

  testWidgets('responsive login shows scrollable privacy and terms dialogs',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(390, 844);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final service = ApiService(
      client: MockClient((_) async => http.Response('Not found', 404)),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(find.text('Welcome Back'), findsOneWidget);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Terms & Conditions'), findsOneWidget);
    expect(find.text('Powered by R & L Studio'), findsOneWidget);

    await tester.ensureVisible(find.text('Privacy Policy'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Privacy Policy'));
    await tester.pumpAndSettle();
    expect(find.text('Hotel operational data'), findsOneWidget);
    expect(find.text('Data security and retention'), findsOneWidget);
    expect(
      find.descendant(
        of: find.byType(Dialog),
        matching: find.byType(SingleChildScrollView),
      ),
      findsOneWidget,
    );
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();

    await tester.tap(find.text('Terms & Conditions'));
    await tester.pumpAndSettle();
    expect(find.text('Permitted use'), findsOneWidget);
    expect(find.text('Restrictions and ownership'), findsOneWidget);
    await tester.tap(find.text('Close'));
    await tester.pumpAndSettle();
  });

  testWidgets('premium login layout fits desktop, tablet and mobile widths',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final service = ApiService(
      client: MockClient((_) async => http.Response('Not found', 404)),
    );

    for (final (width, height) in [
      (1920.0, 1080.0),
      (1440.0, 900.0),
      (1280.0, 800.0),
      (1024.0, 768.0),
      (768.0, 1024.0),
      (480.0, 900.0),
      (390.0, 844.0),
      (375.0, 812.0),
    ]) {
      tester.view.physicalSize = Size(width, height);
      await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
      await tester.pumpAndSettle();
      expect(find.text('Welcome Back'), findsOneWidget);
      expect(find.byKey(const ValueKey('auth:Username')), findsOneWidget);
      expect(find.byKey(const ValueKey('auth:Password')), findsOneWidget);
      expect(tester.takeException(), isNull, reason: 'Viewport $width×$height');
    }
    final passwordInput = find.descendant(
      of: find.byKey(const ValueKey('auth:Password')),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(passwordInput).obscureText, isTrue);
    await tester.tap(find.byTooltip('Show password'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<EditableText>(passwordInput).obscureText,
      isFalse,
    );
    final usernameInput = find.descendant(
      of: _field('Username'),
      matching: find.byType(EditableText),
    );
    expect(
      tester.widget<EditableText>(usernameInput).style.color,
      const Color(0xFF0D1D3A),
    );
    final usernameDecorator = tester.widget<InputDecorator>(
      find.descendant(
        of: _field('Username'),
        matching: find.byType(InputDecorator),
      ),
    );
    expect(
      usernameDecorator.decoration.labelStyle?.color,
      const Color(0xFF475569),
    );
    expect(
      usernameDecorator.decoration.hintStyle?.color,
      const Color(0xFF526174),
    );
    expect(
      usernameDecorator.decoration.errorStyle?.color,
      const Color(0xFF9D1C33),
    );
    final createAccount = tester.widget<TextButton>(
      find.widgetWithText(TextButton, 'New staff member? Create account'),
    );
    expect(
      createAccount.style?.foregroundColor?.resolve({}),
      const Color(0xFF7A1426),
    );
  });

  testWidgets('desktop login footer keeps brand left and links right',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1440, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({});
    final service = ApiService(
      client: MockClient((_) async => http.Response('Not found', 404)),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();

    final brand = find.byKey(const ValueKey('login-footer-brand'));
    final links = find.byKey(const ValueKey('login-footer-links'));
    final brandRect = tester.getRect(brand);
    final linksRect = tester.getRect(links);
    expect(brandRect.left, closeTo(48, 1));
    expect(linksRect.left, greaterThan(brandRect.right));
    expect(linksRect.right, closeTo(1440 - 48, 1));

    final footerRow = tester.widget<Row>(
      find.ancestor(of: brand, matching: find.byType(Row)).first,
    );
    expect(footerRow.mainAxisAlignment, MainAxisAlignment.spaceBetween);
    expect(find.text('Privacy Policy'), findsOneWidget);
    expect(find.text('Terms & Conditions'), findsOneWidget);
    expect(find.text('Powered by R & L Studio'), findsOneWidget);
  });

  testWidgets('login shows backend warm-up status without blocking the form',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    final healthResponse = Completer<http.Response>();
    final service = ApiService(
      client: MockClient((request) async {
        expect(request.method, 'GET');
        expect(request.url.path, '/health');
        return healthResponse.future;
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pump();
    expect(find.text('Connecting to sign-in service…'), findsOneWidget);
    expect(
      tester
          .widget<Text>(find.text('Connecting to sign-in service…'))
          .style
          ?.color,
      const Color(0xFF475569),
    );
    expect(find.byKey(const ValueKey('auth:Username')), findsOneWidget);
    expect(find.byKey(const ValueKey('auth:Password')), findsOneWidget);

    healthResponse.complete(http.Response('Service starting', 503));
    await tester.pumpAndSettle();
    expect(find.text('Connecting to sign-in service…'), findsNothing);
    expect(
      find.text('Service may be starting. Sign-in retries automatically.'),
      findsOneWidget,
    );
    expect(
      tester
          .widget<Text>(
            find.text(
                'Service may be starting. Sign-in retries automatically.'),
          )
          .style
          ?.color,
      const Color(0xFF475569),
    );
  });

  testWidgets('remember username stores no password', (tester) async {
    SharedPreferences.setMockInitialValues({});
    final service = ApiService(
      client: MockClient((request) async {
        expect(request.url.path, '/auth/login');
        return http.Response(jsonEncode(_sessionJson(role: 'reception')), 200);
      }),
    );

    await tester.pumpWidget(
      MaterialApp(
        home: AuthScreen(
          apiService: service,
          onAuthenticated: (_) async {},
          onToggleTheme: (_) {},
          isDark: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    await tester.enterText(_field('Username'), 'frontdesk');
    await tester.enterText(_field('Password'), 'shift-password');
    final passwordInput = find.descendant(
      of: _field('Password'),
      matching: find.byType(EditableText),
    );
    expect(tester.widget<EditableText>(passwordInput).obscureText, isTrue);

    await tester.tap(find.byKey(const ValueKey('auth:remember-username')));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Login'));
    await tester.pumpAndSettle();

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('remember_username'), isTrue);
    expect(preferences.getString('remembered_username'), 'frontdesk');
    expect(
      preferences.getKeys().where(
            (key) => key.toLowerCase().contains('password'),
          ),
      isEmpty,
    );
  });

  testWidgets('disabling remember username clears the saved username',
      (tester) async {
    SharedPreferences.setMockInitialValues({
      'remember_username': true,
      'remembered_username': 'frontdesk',
    });
    final service = ApiService(
        client: MockClient((_) async => http.Response('Not found', 404)));

    await tester.pumpWidget(
      MaterialApp(
        home: AuthScreen(
          apiService: service,
          onAuthenticated: (_) async {},
          onToggleTheme: (_) {},
          isDark: false,
        ),
      ),
    );
    await tester.pumpAndSettle();
    expect(find.text('frontdesk'), findsOneWidget);

    await tester.tap(find.byKey(const ValueKey('auth:remember-username')));
    await tester.pumpAndSettle();

    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getBool('remember_username'), isFalse);
    expect(preferences.getString('remembered_username'), isNull);
  });

  testWidgets('idle authenticated session logs out after ten minutes',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'auth_access_token': 'admin-session',
      'app_theme_mode': 'dark',
    });
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return http.Response(jsonEncode(_userJson(role: 'admin')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        if (request.method == 'POST' && request.url.path == '/auth/logout') {
          return http.Response('{"message":"logged out"}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(find.text('Admin'), findsOneWidget);

    await tester.pump(const Duration(minutes: 9));
    await tester.tap(find.byTooltip('Light theme'));
    await tester.pumpAndSettle();
    expect(
      tester.widget<Text>(find.text('Operations overview')).style?.color,
      RamadaColors.charcoalDark,
    );
    expect(
      tester
          .widget<Text>(find.text('Hotel key inventory and shift activity'))
          .style
          ?.color,
      const Color(0xFF526174),
    );
    final totalKeyMetric = find.descendant(
      of: find.byKey(const ValueKey('inventory-metric-Total Keys')),
      matching: find.text('70'),
    );
    expect(
      tester.widget<Text>(totalKeyMetric).style?.color,
      const Color(0xFF1F2937),
    );
    expect(find.byKey(const ValueKey('inventory-distribution-donut')),
        findsOneWidget);
    await tester.tap(find.text('Key log'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.byType(DataTable))).brightness,
      Brightness.light,
    );
    expect(
      tester.widget<Text>(find.text('Key Operations')).style?.color,
      RamadaColors.charcoalDark,
    );
    final lightTheme = Theme.of(tester.element(find.byType(DataTable)));
    expect(
      lightTheme.dataTableTheme.headingTextStyle?.color,
      RamadaColors.burgundyDark,
    );
    expect(
      lightTheme.dataTableTheme.dataTextStyle?.color,
      const Color(0xFF1F2937),
    );
    expect(
      lightTheme.textTheme.headlineSmall?.color,
      const Color(0xFF1F2937),
    );
    final searchField = tester.widget<TextField>(
      find.byWidgetPredicate(
        (widget) =>
            widget is TextField &&
            widget.decoration?.hintText == 'Search room, guest or staff',
      ),
    );
    expect(searchField.decoration?.hintStyle?.color, const Color(0xFF64748B));
    await tester.pump(const Duration(minutes: 9, seconds: 59));
    await tester.pump();
    expect(find.text('Admin'), findsOneWidget);

    await tester.pump(const Duration(seconds: 1));
    await tester.pumpAndSettle();

    expect(
        find.text(
            'Signed out after 10 minutes of inactivity. Please sign in again.'),
        findsOneWidget);
    final preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('auth_access_token'), isNull);
  });

  testWidgets('daily reports download only after explicit request',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'auth_access_token': 'admin-session',
    });
    var reportRequests = 0;
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return http.Response(jsonEncode(_userJson(role: 'admin')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          reportRequests++;
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(reportRequests, 0);

    await tester.tap(find.text('Reports').last);
    await tester.pumpAndSettle();
    await tester.tap(find.byKey(const ValueKey('reports:download-latest')));
    await tester.pumpAndSettle();

    expect(reportRequests, 1);
    expect(find.text('No daily report is available yet.'), findsOneWidget);
  });

  testWidgets('Admin session sees Admin tools and no Reception framing',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'auth_access_token': 'admin-session',
    });
    var reportRequests = 0;
    final service = ApiService(
      client: MockClient((request) async {
        expect(request.headers['authorization'], 'Bearer admin-session');
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return http.Response(jsonEncode(_userJson(role: 'admin')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response('[]', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          reportRequests++;
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/admin/users') {
          return http.Response(
            jsonEncode([
              {
                'id': 1,
                'username': 'admin',
                'display_name': 'Hotel Admin',
                'role': 'admin',
                'created_at': '2026-12-04T10:00:00Z',
                'is_active': true,
              },
              {
                'id': 2,
                'username': 'frontdesk',
                'display_name': 'Front Desk',
                'role': 'reception',
                'created_at': '2026-12-04T10:00:00Z',
                'is_active': true,
              },
            ]),
            200,
          );
        }
        if (request.method == 'GET' &&
            request.url.path == '/admin/staff-shift-assignments') {
          return http.Response(
            jsonEncode([
              {
                'user_id': 2,
                'username': 'frontdesk',
                'display_name': 'Front Desk',
                'shift_date': request.url.queryParameters['shift_date'],
                'shift_period': 'Morning (08:00 - 17:00)',
                'updated_at': '2026-12-04T10:00:00Z',
              },
            ]),
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/admin/log-audit') {
          return http.Response(
            jsonEncode([
              {
                'id': 3,
                'log_id': 24,
                'actor_id': 1,
                'actor_username': 'admin',
                'actor_role': 'admin',
                'action': 'CORRECT',
                'before_json': '{"room_no":"Room 2"}',
                'after_json': '{"room_no":"Room 3"}',
                'created_at': '2026-12-04T10:00:00Z',
              },
            ]),
            200,
          );
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    expect(find.text('Admin tools'), findsOneWidget);
    expect(find.textContaining('Front desk key inventory'), findsNothing);
    expect(reportRequests, 0);

    await tester.tap(find.text('Admin tools'));
    await tester.pumpAndSettle();
    expect(find.text('User and role management'), findsOneWidget);
    expect(find.text('Staff shift assignments'), findsOneWidget);
    expect(find.text('System settings'), findsOneWidget);
    expect(find.text('Recent audit activity'), findsOneWidget);
    expect(find.text('Hotel Admin'), findsOneWidget);
    expect(find.textContaining('Key log #24'), findsOneWidget);

    await tester.tap(find.text('Reports').first);
    await tester.pumpAndSettle();
    expect(
        find.byKey(const ValueKey('reports:download-latest')), findsOneWidget);
    expect(reportRequests, 0);
  });

  testWidgets('theme follows the system until a saved manual choice is made',
      (tester) async {
    SharedPreferences.setMockInitialValues({});
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);

    ApiService createService() => ApiService(
          client:
              MockClient((_) async => http.Response('{"status":"ok"}', 200)),
        );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: createService()));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Welcome Back'))).brightness,
      Brightness.dark,
    );
    expect(find.byTooltip('Light theme'), findsOneWidget);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Welcome Back'))).brightness,
      Brightness.light,
    );
    expect(find.byTooltip('Dark theme'), findsOneWidget);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.pumpAndSettle();

    await tester.tap(find.byTooltip('Light theme'));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Welcome Back'))).brightness,
      Brightness.light,
    );
    var preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('app_theme_mode'), 'light');

    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(RamadaKeyLogApp(apiService: createService()));
    await tester.pumpAndSettle();
    expect(
      Theme.of(tester.element(find.text('Welcome Back'))).brightness,
      Brightness.light,
    );

    await tester.tap(find.byTooltip('Dark theme'));
    await tester.pumpAndSettle();
    preferences = await SharedPreferences.getInstance();
    expect(preferences.getString('app_theme_mode'), 'dark');
    expect(
      Theme.of(tester.element(find.text('Welcome Back'))).brightness,
      Brightness.dark,
    );
  });

  testWidgets('offline dialog retries and refreshes dashboard when reconnected',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'auth_access_token': 'reception-session',
    });

    var networkAvailable = true;
    var logReads = 0;
    final service = ApiService(
      client: MockClient((request) async {
        if (!networkAvailable) {
          throw http.ClientException('Network unreachable');
        }
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return http.Response(jsonEncode(_userJson(role: 'reception')), 200);
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          logReads++;
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/staff/shift-assignment') {
          return http.Response('{"shift_period":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/health') {
          return http.Response('{"status":"ok"}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pumpAndSettle();
    final logReadsBeforeDisconnect = logReads;

    networkAvailable = false;
    await tester.pump(const Duration(seconds: 5));
    await tester.pumpAndSettle();
    expect(find.text('No Internet'), findsOneWidget);
    expect(find.text('Retry now'), findsOneWidget);

    networkAvailable = true;
    await tester.tap(find.text('Retry now'));
    await tester.pumpAndSettle();
    expect(find.text('No Internet'), findsNothing);
    expect(logReads, greaterThan(logReadsBeforeDisconnect));
  });

  testWidgets('startup shows branded progress while restoring session',
      (tester) async {
    _disableAnimationsForTest(tester);
    tester.view.physicalSize = const Size(1280, 1000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.resetPhysicalSize);
    addTearDown(tester.view.resetDevicePixelRatio);
    SharedPreferences.setMockInitialValues({
      'auth_access_token': 'admin-session',
    });
    final currentUserResponse = Completer<http.Response>();
    final service = ApiService(
      client: MockClient((request) async {
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return currentUserResponse.future;
        }
        if (request.method == 'GET' && request.url.path == '/staff-roster') {
          return http.Response(_activeRosterJson(), 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response('[]', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/reports/daily/latest') {
          return http.Response('{"report":null}', 200);
        }
        if (request.method == 'POST' &&
            request.url.path == '/logs/carry-forward') {
          return http.Response('{"carried_count":0}', 200);
        }
        return http.Response('Not found', 404);
      }),
    );

    await tester.pumpWidget(RamadaKeyLogApp(apiService: service));
    await tester.pump();
    expect(find.text('RAMADA KEYS'), findsOneWidget);
    expect(find.text('Restoring your secure session...'), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsOneWidget);
    expect(find.byType(LinearProgressIndicator), findsOneWidget);

    currentUserResponse.complete(
      http.Response(jsonEncode(_userJson(role: 'admin')), 200),
    );
    await tester.pumpAndSettle();
    expect(find.text('Admin'), findsOneWidget);
  });
}

String _todayStamp() {
  final now = DateTime.now();
  return '${now.year.toString().padLeft(4, '0')}-'
      '${now.month.toString().padLeft(2, '0')}-'
      '${now.day.toString().padLeft(2, '0')}';
}

String _activeRosterJson() => jsonEncode([
      {'id': 1, 'name': 'Jonayed', 'hours': '08:00 - 17:00', 'is_active': true},
      {'id': 2, 'name': 'Azizul', 'hours': '15:00 - 00:00', 'is_active': true},
      {'id': 3, 'name': 'Wahaj', 'hours': '12:00 - 21:00', 'is_active': true},
      {'id': 4, 'name': 'Hanseef', 'hours': '00:00 - 09:00', 'is_active': true},
      {
        'id': 5,
        'name': 'Supervisor Hania',
        'hours': '08:00 - 17:00',
        'is_active': true,
      },
      {
        'id': 6,
        'name': 'Manager Mehbuba',
        'hours': '08:00 - 17:00',
        'is_active': true,
      },
    ]);

String _currentShift() {
  final hour = DateTime.now().hour;
  if (hour < 9) return 'Night (00:00 - 09:00)';
  if (hour < 15) return 'Morning (08:00 - 17:00)';
  if (hour < 18) return 'Afternoon (15:00 - 00:00)';
  return 'Swing/Evening (18:00 - 03:00)';
}

void _disableAnimationsForTest(WidgetTester tester) {
  final platformDispatcher = tester.binding.platformDispatcher;
  platformDispatcher.accessibilityFeaturesTestValue =
      const FakeAccessibilityFeatures(disableAnimations: true);
  addTearDown(platformDispatcher.clearAccessibilityFeaturesTestValue);
}

Finder _field(String label) => find.byKey(ValueKey('auth:$label'));

Map<String, dynamic> _userJson({required String role}) => {
      'id': role == 'admin' ? 1 : 2,
      'username': role == 'admin' ? 'admin' : 'rehan',
      'display_name': role == 'admin' ? 'Ramada Administrator' : 'Rehan Ahmed',
      'role': role,
    };

Map<String, dynamic> _sessionJson({required String role}) => {
      'access_token': '$role-session',
      'token_type': 'bearer',
      'expires_at': '2026-11-26T20:00:00Z',
      'user': _userJson(role: role),
    };

Map<String, dynamic> _logJson({
  required int id,
  required String room,
  required String staff,
}) =>
    {
      'id': id,
      'issued_date': DateTime.now().toIso8601String(),
      'staff_name': staff,
      'room_no': room,
      'qty_issue': 3,
      'qty_return': 0,
      'status': 'PENDING',
      'shift_date': _todayStamp(),
      'shift_period': _currentShift(),
    };
