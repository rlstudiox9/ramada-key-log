import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:ramada_key_log/models/key_issuance.dart';
import 'package:ramada_key_log/services/api_service.dart';

void main() {
  group('ApiService', () {
    test('uses the live Render backend by default', () async {
      late http.Request capturedRequest;
      final service = ApiService(
        client: MockClient((request) async {
          capturedRequest = request;
          return http.Response(
            '{"access_token":"session","user":{"id":1,"username":"staff","display_name":"Staff","role":"reception"}}',
            200,
          );
        }),
      );

      await service.login(username: 'staff', password: 'password');

      expect(capturedRequest.url.origin, 'https://keylog-9eaq.onrender.com');
      expect(capturedRequest.url.path, '/auth/login');
    });

    test('wakes the backend with a public health request', () async {
      late http.Request capturedRequest;
      final service = ApiService(
        client: MockClient((request) async {
          capturedRequest = request;
          return http.Response('{"status":"ok"}', 200);
        }),
      );

      expect(await service.wakeBackend(), isTrue);
      expect(capturedRequest.method, 'GET');
      expect(capturedRequest.url.path, '/health');
      expect(capturedRequest.headers.containsKey('authorization'), isFalse);
    });

    test('reports network loss and recovery from HTTP requests', () async {
      var isAvailable = false;
      final connectivityChanges = <bool>[];
      final service = ApiService(
        client: MockClient((_) async {
          if (!isAvailable) throw http.ClientException('Network unavailable');
          return http.Response('{"status":"ok"}', 200);
        }),
      )..onConnectivityChanged = connectivityChanges.add;

      expect(await service.wakeBackend(), isFalse);
      expect(connectivityChanges, [false]);

      isAvailable = true;
      expect(await service.wakeBackend(), isTrue);
      expect(connectivityChanges, [false, true]);
    });

    test('retries transient login failures for Admin and Reception', () async {
      for (final role in ['admin', 'reception']) {
        var attempts = 0;
        final service = ApiService(
          client: MockClient((request) async {
            attempts++;
            if (attempts == 1) throw TimeoutException('cold start');
            return http.Response(
              jsonEncode({
                'access_token': '$role-session',
                'user': {
                  'id': role == 'admin' ? 1 : 2,
                  'username': role,
                  'display_name': role,
                  'role': role,
                },
              }),
              200,
            );
          }),
        );

        final session = await service.login(
          username: role,
          password: 'valid-password',
        );

        expect(session.user.role, role);
        expect(attempts, 2);
      }
    });

    test('retries transient gateway responses during login', () async {
      var attempts = 0;
      final service = ApiService(
        client: MockClient((_) async {
          attempts++;
          if (attempts == 1) {
            return http.Response('Service waking up', 503);
          }
          return http.Response(
            '{"access_token":"reception-session","user":{"id":2,"username":"staff","display_name":"Staff","role":"reception"}}',
            200,
          );
        }),
      );

      final session = await service.login(
        username: 'staff',
        password: 'valid-password',
      );

      expect(session.user.role, 'reception');
      expect(attempts, 2);
    });

    test('retries transient failures while loading key logs', () async {
      var attempts = 0;
      late http.Request capturedRequest;
      final service = ApiService(
        baseUri: Uri.parse('https://api.example.test'),
        client: MockClient((request) async {
          capturedRequest = request;
          attempts++;
          if (attempts == 1) {
            return http.Response('Service waking up', 503);
          }
          return http.Response('[]', 200);
        }),
      )..accessToken = 'session-token';

      expect(await service.getLogs(), isEmpty);
      expect(attempts, 2);
      expect(capturedRequest.url.path, '/logs');
      expect(capturedRequest.headers['authorization'], 'Bearer session-token');
    });

    test('does not retry rejected credentials', () async {
      var attempts = 0;
      final service = ApiService(
        client: MockClient((_) async {
          attempts++;
          return http.Response(
            '{"detail":"Incorrect username or password"}',
            401,
          );
        }),
      );

      await expectLater(
        service.login(username: 'staff', password: 'wrong-password'),
        throwsA(isA<ApiException>()),
      );
      expect(attempts, 1);
    });

    test('loads and manages authenticated dynamic staff roster', () async {
      final requests = <http.Request>[];
      final service = ApiService(
        client: MockClient((request) async {
          requests.add(request);
          if (request.method == 'GET' && request.url.path == '/staff-roster') {
            return http.Response(
              '[{"id":1,"name":"Jonayed","hours":"08:00 - 17:00","is_active":true}]',
              200,
            );
          }
          if (request.method == 'POST' &&
              request.url.path == '/admin/staff-roster') {
            return http.Response(
              '{"id":7,"name":"New Staff","hours":"09:00 - 18:00","is_active":true}',
              201,
            );
          }
          if (request.method == 'PUT' &&
              request.url.path == '/admin/staff-roster/7') {
            return http.Response(
              '{"id":7,"name":"New Staff","hours":"09:00 - 18:00","is_active":false}',
              200,
            );
          }
          if (request.method == 'DELETE' &&
              request.url.path == '/admin/staff-roster/7') {
            return http.Response('{"message":"Staff member removed"}', 200);
          }
          return http.Response('Not found', 404);
        }),
      );

      final roster = await service.getStaffRoster(token: 'staff-token');
      expect(roster.single.name, 'Jonayed');
      expect(roster.single.isActive, isTrue);
      final added = await service.addStaffRosterMember(
        name: 'New Staff',
        hours: '09:00 - 18:00',
        token: 'admin-token',
      );
      final inactive = await service.updateStaffRosterMember(
        member: added,
        name: added.name,
        hours: added.hours,
        isActive: false,
        token: 'admin-token',
      );
      expect(inactive.isActive, isFalse);
      await service.deleteStaffRosterMember(
        staffId: inactive.id,
        token: 'admin-token',
      );

      expect(requests.first.headers['authorization'], 'Bearer staff-token');
      expect(
        jsonDecode(requests[1].body),
        {'name': 'New Staff', 'hours': '09:00 - 18:00'},
      );
      expect(
        jsonDecode(requests[2].body),
        {
          'name': 'New Staff',
          'hours': '09:00 - 18:00',
          'is_active': false,
        },
      );
      expect(requests.last.method, 'DELETE');
    });

    test('loads and saves the authenticated staff shift assignment', () async {
      final requests = <http.Request>[];
      final service = ApiService(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response(
            '{"shift_date":"2026-10-28","shift_period":"Night (00:00 - 09:00)"}',
            200,
          );
        }),
      );

      final assignment = await service.getStaffShiftAssignment(
        shiftDate: '2026-10-28',
        token: 'staff-token',
      );
      await service.setStaffShiftAssignment(
        shiftDate: '2026-10-28',
        shiftPeriod: 'Night (00:00 - 09:00)',
        token: 'staff-token',
      );

      expect(assignment, 'Night (00:00 - 09:00)');
      expect(requests[0].method, 'GET');
      expect(requests[0].url.path, '/staff/shift-assignment');
      expect(requests[0].url.queryParameters, {'shift_date': '2026-10-28'});
      expect(requests[0].headers['authorization'], 'Bearer staff-token');
      expect(requests[1].method, 'PUT');
      expect(requests[1].url.path, '/staff/shift-assignment');
      expect(requests[1].headers['authorization'], 'Bearer staff-token');
      expect(
        jsonDecode(requests[1].body),
        {
          'shift_date': '2026-10-28',
          'shift_period': 'Night (00:00 - 09:00)',
        },
      );
    });

    test('treats a missing shift endpoint as a local fallback', () async {
      final service = ApiService(
        client: MockClient((request) async => http.Response('Not found', 404)),
      );

      expect(
        await service.getStaffShiftAssignment(
          shiftDate: '2026-10-28',
          token: 'staff-token',
        ),
        isNull,
      );
      expect(
        await service.setStaffShiftAssignment(
          shiftDate: '2026-10-28',
          shiftPeriod: 'Night (00:00 - 09:00)',
          token: 'staff-token',
        ),
        isFalse,
      );
    });

    test('requests idempotent shift carry-forward with authenticated data',
        () async {
      late http.Request capturedRequest;
      final service = ApiService(
        client: MockClient((request) async {
          capturedRequest = request;
          return http.Response('{"carried_count":2}', 200);
        }),
      );

      final carriedCount = await service.carryForwardLogs(
        shiftDate: '2026-10-28',
        shiftPeriod: 'Morning (08:00 - 17:00)',
        issuedDateTime: '28-Oct-2026 07:00 AM',
        staffName: 'Rehan Ahmed',
        token: 'session-token',
      );

      expect(carriedCount, 2);
      expect(capturedRequest.method, 'POST');
      expect(capturedRequest.url.path, '/logs/carry-forward');
      expect(capturedRequest.headers['authorization'], 'Bearer session-token');
      expect(
        jsonDecode(capturedRequest.body),
        {
          'shift_date': '2026-10-28',
          'shift_period': 'Morning (08:00 - 17:00)',
          'issued_date': '28-Oct-2026 07:00 AM',
          'staff_name': 'Rehan Ahmed',
        },
      );
    });

    test('loads the latest authenticated scheduled daily report', () async {
      late http.Request capturedRequest;
      final service = ApiService(
        client: MockClient((request) async {
          capturedRequest = request;
          return http.Response(
            jsonEncode({
              'report': {
                'report_date': '2026-10-27',
                'generated_at': '2026-10-28T00:00:00+03:00',
                'csv_content': 'Shift Date,Room\r\n2026-10-27,Room 101\r\n',
              },
            }),
            200,
          );
        }),
      )..accessToken = 'session-token';

      final report = await service.getLatestDailyReport();

      expect(report?.reportDate, '2026-10-27');
      expect(report?.csvContent, contains('Room 101'));
      expect(capturedRequest.url.path, '/reports/daily/latest');
      expect(capturedRequest.headers['authorization'], isNotEmpty);
    });

    test('treats a missing daily report endpoint as no report available',
        () async {
      late http.Request capturedRequest;
      final service = ApiService(
        client: MockClient((request) async {
          capturedRequest = request;
          return http.Response('{"detail":"Not Found"}', 404);
        }),
        baseUri: Uri.parse('https://hotel.example'),
      )..accessToken = 'session-token';

      expect(await service.getLatestDailyReport(), isNull);
      expect(capturedRequest.url.toString(),
          'https://hotel.example/reports/daily/latest');
      expect(capturedRequest.headers['authorization'], isNotEmpty);
    });

    test('staff correction and delete use audited log endpoints', () async {
      final requests = <http.Request>[];
      final service = ApiService(
        client: MockClient((request) async {
          requests.add(request);
          return http.Response('{"message":"ok"}', 200);
        }),
      )..accessToken = 'staff-session';
      final item = KeyIssuanceItem(
        id: '18',
        sNo: 1,
        shiftDate: '2026-10-28',
        shiftPeriod: 'Morning (08:00 - 17:00)',
        issuedDateTime: '28-Oct-2026 08:00 AM',
        issuingStaff: 'Jonayed',
        roomOrAccess: 'Room 405',
        guestOrHolderName: 'Guest A',
        qtyIssued: 2,
        remarks: 'Corrected',
      );

      await service.correctLog(item, accessToken: 'staff-session');
      await service.deleteLog('18', accessToken: 'staff-session');

      expect(requests[0].method, 'PUT');
      expect(requests[0].url.path, '/logs/18/correction');
      expect(requests[0].headers['authorization'], 'Bearer staff-session');
      expect(
        jsonDecode(requests[0].body),
        {
          'staff_name': 'Jonayed',
          'room_no': 'Room 405',
          'guest_or_holder_name': 'Guest A',
          'qty_issue': 2,
          'remarks': 'Corrected',
        },
      );
      expect(requests[1].method, 'DELETE');
      expect(requests[1].url.path, '/logs/18');
      expect(requests[1].headers['authorization'], 'Bearer staff-session');
    });

    test('handles sign-up, login, restored sessions and password requests',
        () async {
      final requests = <http.Request>[];
      final client = MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST' && request.url.path == '/auth/signup') {
          return http.Response(
            '{"access_token":"frontdesk-token","expires_at":"2026-11-26T20:00:00Z","user":{"id":2,"username":"rehan","display_name":"Rehan Ahmed","role":"reception"}}',
            201,
          );
        }
        if (request.method == 'POST' && request.url.path == '/auth/login') {
          return http.Response(
            '{"access_token":"frontdesk-token","expires_at":"2026-11-26T20:00:00Z","user":{"id":2,"username":"rehan","display_name":"Rehan Ahmed","role":"reception"}}',
            200,
          );
        }
        if (request.method == 'GET' && request.url.path == '/auth/me') {
          return http.Response(
            '{"id":2,"username":"rehan","display_name":"Rehan Ahmed","role":"reception"}',
            200,
          );
        }
        if (request.method == 'POST' &&
            request.url.path == '/auth/forgot-password') {
          return http.Response('{"message":"request received"}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/inventory') {
          expect(request.headers['authorization'], 'Bearer frontdesk-token');
          return http.Response('{"total_inventory":70}', 200);
        }
        if (request.method == 'PUT' && request.url.path == '/admin/inventory') {
          expect(request.headers['authorization'], 'Bearer admin-token');
          expect(
            jsonDecode(request.body),
            {'total_inventory': 80},
          );
          return http.Response('{"total_inventory":80}', 200);
        }
        if (request.method == 'PUT' &&
            request.url.path == '/auth/me/password') {
          expect(request.headers['authorization'], 'Bearer frontdesk-token');
          expect(
            jsonDecode(request.body),
            {
              'current_password': 'frontdesk123',
              'new_password': 'new-frontdesk-password',
            },
          );
          return http.Response('{"message":"password changed"}', 200);
        }
        if (request.method == 'GET' &&
            request.url.path == '/auth/admin/password-reset-requests') {
          return http.Response(
            '[{"id":7,"user_id":2,"requested_username":"rehan","created_at":"2026-10-27T18:00:00Z"}]',
            200,
          );
        }
        if (request.method == 'PUT' &&
            request.url.path == '/auth/admin/users/2/password') {
          return http.Response('{"message":"password reset"}', 200);
        }
        if (request.method == 'POST' && request.url.path == '/auth/logout') {
          return http.Response('{"message":"signed out"}', 200);
        }
        return http.Response('Not found', 404);
      });
      final service = ApiService(client: client);

      final signup = await service.signUp(
        username: 'rehan',
        displayName: 'Rehan Ahmed',
        password: 'frontdesk123',
      );
      expect(signup.user.role, 'reception');
      expect(
        (jsonDecode(requests.first.body) as Map<String, dynamic>)
            .containsKey('role'),
        isFalse,
      );

      final login = await service.login(
        username: 'rehan',
        password: 'frontdesk123',
      );
      expect(login.user.isAdmin, isFalse);
      expect((await service.getCurrentUser(token: login.accessToken)).username,
          'rehan');
      await service.requestPasswordReset(username: 'rehan');
      await service.changeOwnPassword(
        currentPassword: 'frontdesk123',
        newPassword: 'new-frontdesk-password',
        token: login.accessToken,
      );
      expect(await service.getInventoryLimit(token: login.accessToken), 70);
      await service.updateInventoryLimit(
        totalInventory: 80,
        token: 'admin-token',
      );
      final requestsForAdmin = await service.getPasswordResetRequests(
        token: 'admin-token',
      );
      expect(requestsForAdmin.single.userId, 2);
      expect(requestsForAdmin.single.username, 'rehan');
      await service.resetReceptionPassword(
        userId: 2,
        password: 'new-password',
        token: 'admin-token',
      );
      await service.logout(token: login.accessToken);

      expect(
        requests
            .firstWhere((request) => request.url.path == '/auth/me')
            .headers['authorization'],
        'Bearer frontdesk-token',
      );
      expect(
        requests
            .firstWhere((request) =>
                request.url.path == '/auth/admin/password-reset-requests')
            .headers['authorization'],
        'Bearer admin-token',
      );
    });

    test('creates, reads, updates and deletes persisted key logs', () async {
      final requests = <http.Request>[];
      final stored = <String, dynamic>{
        'id': 42,
        'issued_date': '27-Oct-2026 08:15 AM',
        'check_out_date': '2026-10-30',
        'staff_name': 'Front Desk',
        'room_no': 'Room 405',
        'qty_issue': 2,
        'qty_return': 0,
        'status': 'PENDING',
        'returned_time': '',
        'received_by': '',
        'remarks': 'Arrival',
        'guest_or_holder_name': 'Guest One',
        'shift_date': '2026-10-27',
        'shift_period': 'Morning (08:00 - 17:00)',
        'category': 'Guest Key Card',
        'is_missing': false,
        'missing_qty': 0,
        'is_carried_forward': false,
        'original_shift_date': null,
        'carried_from_id': null,
      };
      final client = MockClient((request) async {
        requests.add(request);
        if (request.method == 'POST' && request.url.path == '/admin/login') {
          return http.Response('{"access_token":"test-token"}', 200);
        }
        if (request.method == 'POST' && request.url.path == '/admin/logout') {
          return http.Response('{"message":"logged out"}', 200);
        }
        if (request.method == 'GET' && request.url.path == '/logs') {
          return http.Response(jsonEncode([stored]), 200);
        }
        if (request.method == 'POST' && request.url.path == '/logs') {
          return http.Response(jsonEncode(stored), 200);
        }
        if (request.method == 'PUT' && request.url.path == '/logs/42') {
          return http.Response('{"message":"updated"}', 200);
        }
        if (request.method == 'PUT' && request.url.path == '/admin/logs/42') {
          return http.Response('{"message":"admin updated"}', 200);
        }
        if (request.method == 'DELETE' &&
            request.url.path == '/admin/logs/42') {
          return http.Response('{"message":"deleted"}', 200);
        }
        return http.Response('Not found', 404);
      });
      final service = ApiService(
        client: client,
        baseUri: Uri.parse('http://localhost:8000'),
      );
      final item = KeyIssuanceItem(
        id: '42',
        sNo: 1,
        shiftDate: '2026-10-27',
        shiftPeriod: 'Morning (08:00 - 17:00)',
        issuedDateTime: '27-Oct-2026 08:15 AM',
        checkOutDate: '2026-10-30',
        issuingStaff: 'Front Desk',
        roomOrAccess: 'Room 405',
        guestOrHolderName: 'Guest One',
        qtyIssued: 2,
        remarks: 'Arrival',
      );

      final created = await service.createLog(item);
      expect(created.id, '42');
      expect(created.guestOrHolderName, 'Guest One');
      expect(created.checkOutDate, '2026-10-30');
      expect(created.shiftDate, '2026-10-27');

      final logs = await service.getLogs();
      expect(logs, hasLength(1));
      expect(logs.single.roomOrAccess, 'Room 405');

      final returned = KeyIssuanceItem.fromMap(item.toMap())
        ..qtyReturned = 2
        ..returnedDateTime = '27-Oct-2026 11:30 AM'
        ..keyReceivedBy = 'Front Desk';
      await service.updateLog(returned);
      final token = await service.adminLogin('1981');
      await service.adminUpdateLog(
        returned,
        accessToken: token,
      );
      await service.adminDeleteLog('42', accessToken: token);
      await service.adminLogout(accessToken: token);

      final createRequest = requests.firstWhere(
        (request) => request.method == 'POST' && request.url.path == '/logs',
      );
      final createPayload =
          jsonDecode(createRequest.body) as Map<String, dynamic>;
      expect(createPayload['room_no'], 'Room 405');
      expect(createPayload['qty_issue'], 2);
      expect(createPayload['check_out_date'], '2026-10-30');

      final updateRequest = requests.firstWhere(
        (request) => request.method == 'PUT' && request.url.path == '/logs/42',
      );
      final updatePayload =
          jsonDecode(updateRequest.body) as Map<String, dynamic>;
      expect(updatePayload['qty_return'], 2);
      expect(updatePayload['status'], 'RETURNED');
      expect(updatePayload['received_by'], 'Front Desk');

      final adminUpdateRequest = requests.firstWhere(
        (request) =>
            request.method == 'PUT' && request.url.path == '/admin/logs/42',
      );
      expect(
        adminUpdateRequest.headers['authorization'],
        'Bearer test-token',
      );
      final adminDeleteRequest = requests.firstWhere(
        (request) =>
            request.method == 'DELETE' && request.url.path == '/admin/logs/42',
      );
      expect(
        adminDeleteRequest.headers['authorization'],
        'Bearer test-token',
      );
    });

    test('reports API response errors with their detail', () async {
      final service = ApiService(
        client: MockClient((_) async =>
            http.Response('{"detail":"Database unavailable"}', 503)),
      );

      await expectLater(
        service.getLogs(),
        throwsA(
          isA<ApiException>()
              .having((error) => error.statusCode, 'statusCode', 503)
              .having(
                  (error) => error.message, 'message', 'Database unavailable'),
        ),
      );
    });

    test('returns a friendly error when login cannot reach the backend',
        () async {
      final service = ApiService(
        client: MockClient((_) async {
          throw const SocketException('Connection refused');
        }),
      );

      await expectLater(
        service.login(username: 'rehan', password: 'password123'),
        throwsA(
          isA<ApiException>()
              .having((error) => error.statusCode, 'statusCode', 0)
              .having(
                (error) => error.message,
                'message',
                'Could not reach the sign-in service. Check your connection or start the local backend server.',
              ),
        ),
      );
    });

    test('returns a friendly error when sign-up times out', () async {
      final service = ApiService(
        client: MockClient((_) async {
          throw TimeoutException('Request timed out');
        }),
      );

      await expectLater(
        service.signUp(
          username: 'rehan',
          displayName: 'Rehan Ahmed',
          password: 'password123',
        ),
        throwsA(
          isA<ApiException>().having(
            (error) => error.message,
            'message',
            'Could not reach the sign-in service. Check your connection or start the local backend server.',
          ),
        ),
      );
    });
  });
}
