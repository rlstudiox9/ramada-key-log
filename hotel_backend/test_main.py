import asyncio
import os
import sqlite3
import tempfile
import unittest
from datetime import date, datetime
from pathlib import Path
from unittest.mock import patch

from pydantic import ValidationError

_test_database = tempfile.TemporaryDirectory()
os.environ["HOTEL_KEYS_DB"] = str(Path(_test_database.name) / "tests.db")

import main


class DatabaseConfigurationTests(unittest.TestCase):
    def test_retention_defaults_and_accepts_a_positive_environment_value(self):
        self.assertEqual(main._configured_retention_days(None), 30)
        self.assertEqual(main._configured_retention_days("15"), 15)

    def test_invalid_retention_value_logs_and_uses_default(self):
        with self.assertLogs(main.logger, level="WARNING"):
            self.assertEqual(main._configured_retention_days("0"), 30)

    def test_render_requires_an_explicit_persistent_database_path(self):
        with patch.dict(os.environ, {"RENDER_SERVICE_ID": "srv-test"}, clear=True):
            with self.assertRaisesRegex(RuntimeError, "HOTEL_KEYS_DB"):
                main._database_file()

    def test_render_uses_the_configured_persistent_database_path(self):
        with patch.dict(
            os.environ,
            {
                "RENDER_SERVICE_ID": "srv-test",
                "HOTEL_KEYS_DB": "/var/data/hotel_keys.db",
            },
            clear=True,
        ):
            self.assertEqual(main._database_file(), Path("/var/data/hotel_keys.db"))

    def test_local_database_path_keeps_the_development_default(self):
        with patch.dict(os.environ, {}, clear=True):
            self.assertEqual(
                main._database_file(),
                Path(main.__file__).with_name("hotel_keys.db"),
            )

    def test_render_accepts_database_url_without_a_persistent_disk(self):
        with patch.dict(
            os.environ,
            {
                "RENDER_SERVICE_ID": "srv-test",
                "DATABASE_URL": "postgresql://user:password@db.example.test/app",
            },
            clear=True,
        ):
            self.assertIsNone(main._database_file())

    def test_postgres_adapter_translates_legacy_sql_and_boolean_values(self):
        query, parameters = main._PostgresConnection._query_and_params(
            "INSERT OR IGNORE INTO app_settings "
            "(setting_key, setting_value) VALUES (?, ?)",
            ("enabled", True),
        )

        self.assertEqual(
            query,
            "INSERT INTO app_settings (setting_key, setting_value) "
            "VALUES (%s, %s) ON CONFLICT DO NOTHING",
        )
        self.assertEqual(parameters, ("enabled", 1))

        query, _ = main._PostgresConnection._query_and_params(
            "SELECT id FROM users WHERE username = ? COLLATE NOCASE",
            ("admin",),
        )
        self.assertEqual(query, "SELECT id FROM users WHERE username = %s")


class HealthCheckTests(unittest.TestCase):
    def test_health_endpoint_is_public_and_lightweight(self):
        self.assertEqual(main.health_check(), {"status": "ok"})

    def test_asgi_health_api_docs_and_flutter_routes_return_success(self):
        async def request(path):
            messages = []

            async def receive():
                return {"type": "http.request", "body": b"", "more_body": False}

            async def send(message):
                messages.append(message)

            scope = {
                "type": "http",
                "asgi": {"version": "3.0", "spec_version": "2.3"},
                "http_version": "1.1",
                "method": "GET",
                "scheme": "http",
                "path": path,
                "raw_path": path.encode(),
                "query_string": b"",
                "root_path": "",
                "headers": [
                    (b"host", b"testserver"),
                    (b"accept", b"text/html"),
                ],
                "client": ("testclient", 50000),
                "server": ("testserver", 80),
                "state": {},
            }
            await main.app(scope, receive, send)
            return next(
                message["status"]
                for message in messages
                if message["type"] == "http.response.start"
            )

        for path in ("/health", "/docs", "/openapi.json", "/dashboard/keys"):
            with self.subTest(path=path):
                self.assertEqual(asyncio.run(request(path)), 200)


class ScheduledMaintenanceFailureTests(unittest.TestCase):
    def test_database_failure_is_logged_without_stopping_the_maintenance_loop(self):
        async def verify_loop():
            with patch.object(
                main,
                "_run_scheduled_maintenance",
                side_effect=sqlite3.OperationalError("missing table"),
            ), patch.object(main, "MAINTENANCE_INTERVAL_SECONDS", 3600):
                task = asyncio.create_task(main._maintenance_loop())
                await asyncio.sleep(0.05)
                self.assertFalse(task.done())
                task.cancel()
                with self.assertRaises(asyncio.CancelledError):
                    await task

        with self.assertLogs(main.logger, level="ERROR") as captured:
            asyncio.run(verify_loop())
        self.assertIn(
            "Scheduled report and archive maintenance failed",
            "\n".join(captured.output),
        )


class FrontendFallbackTests(unittest.TestCase):
    def _request(self, path):
        return main.Request(
            {
                "type": "http",
                "http_version": "1.1",
                "method": "GET",
                "scheme": "http",
                "path": f"/{path}",
                "query_string": b"",
                "headers": [(b"accept", b"text/html")],
                "server": ("testserver", 80),
                "client": ("testclient", 50000),
            }
        )

    def test_frontend_routes_serve_index_and_static_files(self):
        with tempfile.TemporaryDirectory() as directory:
            build_dir = Path(directory)
            index_file = build_dir / "index.html"
            index_file.write_text("<html>Ramada</html>", encoding="utf-8")
            asset_file = build_dir / "flutter_bootstrap.js"
            asset_file.write_text("bootstrap();", encoding="utf-8")

            with patch.object(main, "WEB_BUILD_DIR", build_dir):
                root_page = asyncio.run(
                    main.serve_frontend("", self._request(""))
                )
                page = asyncio.run(
                    main.serve_frontend(
                        "dashboard/keys", self._request("dashboard/keys")
                    )
                )
                asset = asyncio.run(
                    main.serve_frontend(
                        "flutter_bootstrap.js",
                        self._request("flutter_bootstrap.js"),
                    )
                )

            self.assertEqual(Path(root_page.path), index_file.resolve())
            self.assertEqual(Path(page.path), index_file.resolve())
            self.assertEqual(Path(asset.path), asset_file.resolve())

    def test_frontend_fallback_does_not_capture_api_paths(self):
        with tempfile.TemporaryDirectory() as directory:
            Path(directory, "index.html").write_text(
                "<html>Ramada</html>", encoding="utf-8"
            )
            with patch.object(main, "WEB_BUILD_DIR", Path(directory)):
                for api_path in (
                    "reports/daily/unknown",
                    "api/unknown",
                    "docs/unknown",
                ):
                    with self.subTest(api_path=api_path):
                        with self.assertRaises(main.HTTPException) as error:
                            asyncio.run(
                                main.serve_frontend(
                                    api_path,
                                    self._request(api_path),
                                )
                            )

                        self.assertEqual(error.exception.status_code, 404)

    def test_daily_report_api_route_precedes_frontend_fallback(self):
        route_paths = [route.path for route in main.app.routes]
        self.assertLess(
            route_paths.index("/reports/daily/latest"),
            route_paths.index("/{frontend_path:path}"),
        )

    def test_api_documentation_routes_precede_frontend_fallback(self):
        route_paths = [route.path for route in main.app.routes]
        fallback_index = route_paths.index("/{frontend_path:path}")
        for route_path in ("/health", "/docs", "/openapi.json", "/redoc"):
            with self.subTest(route_path=route_path):
                self.assertLess(route_paths.index(route_path), fallback_index)


class CarryForwardTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()

    def tearDown(self):
        self.database.cleanup()

    def _insert_log(
        self,
        *,
        shift_date,
        shift_period,
        qty_issue=2,
        qty_return=0,
        room_no="Room 101",
        is_missing=0,
        status="PENDING",
        issued_date="issued",
        check_out_date=None,
    ):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO key_logs (
                    issued_date, check_out_date, staff_name, room_no, qty_issue, qty_return,
                    status, shift_date, shift_period, is_missing
                )
                VALUES (?, ?, 'Staff', ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    issued_date,
                    check_out_date,
                    room_no,
                    qty_issue,
                    qty_return,
                    status,
                    shift_date,
                    shift_period,
                    is_missing,
                ),
            )
            return cursor.lastrowid

    def _carry(self, shift_date, shift_period):
        item = main.CarryForwardRequest(
            shift_date=shift_date,
            shift_period=shift_period,
            issued_date="new shift",
            staff_name="New Shift Staff",
        )
        with patch.object(
            main, "_request_user", return_value={"id": 1, "role": "admin"}
        ):
            return main.carry_forward_logs(item, authorization="Bearer test")

    def test_accepts_all_frontend_shift_periods_for_carry_forward(self):
        periods = [
            "Morning (08:00 - 17:00)",
            "Afternoon (15:00 - 00:00)",
            "Swing/Evening (18:00 - 03:00)",
            "Night (00:00 - 09:00)",
        ]
        for period in periods:
            with self.subTest(period=period):
                self.assertEqual(
                    self._carry("2026-10-28", period),
                    {"carried_count": 0},
                )

    def test_carries_only_open_prior_keys_and_keeps_history_idempotently(self):
        previous_night = self._insert_log(
            shift_date="2026-10-27",
            shift_period="Night (23:00 - 07:00)",
            qty_issue=4,
            qty_return=1,
        )
        same_day_night = self._insert_log(
            shift_date="2026-10-28",
            shift_period="Night (23:00 - 07:00)",
            room_no="Room 102",
        )
        self._insert_log(
            shift_date="2026-10-28",
            shift_period="Afternoon (15:00 - 23:00)",
            room_no="Future Shift Room",
        )
        self._insert_log(
            shift_date="2026-10-27",
            shift_period="Morning (07:00 - 15:00)",
            room_no="Returned Room",
            qty_issue=1,
            qty_return=1,
            status="RETURNED",
        )
        self._insert_log(
            shift_date="2026-10-27",
            shift_period="Morning (07:00 - 15:00)",
            room_no="Missing Room",
            is_missing=1,
            status="MISSING",
        )

        self.assertEqual(self._carry("2026-10-28", "Morning (07:00 - 15:00)"), {
            "carried_count": 2
        })
        self.assertEqual(self._carry("2026-10-28", "Morning (07:00 - 15:00)"), {
            "carried_count": 0
        })

        with main._database() as connection:
            rows = connection.execute(
                "SELECT * FROM key_logs ORDER BY id"
            ).fetchall()
        self.assertEqual(len(rows), 7)
        carried = [row for row in rows if row["is_carried_forward"]]
        self.assertEqual(
            {row["carried_from_id"] for row in carried},
            {str(previous_night), str(same_day_night)},
        )
        prior_carry = next(
            row for row in carried if row["carried_from_id"] == str(previous_night)
        )
        self.assertEqual(prior_carry["qty_issue"], 3)
        self.assertEqual(prior_carry["shift_date"], "2026-10-28")
        self.assertEqual(prior_carry["shift_period"], "Morning (08:00 - 17:00)")
        self.assertEqual(prior_carry["original_shift_date"], "2026-10-27")

    def test_next_shift_carries_the_active_snapshot_not_its_historical_parent(self):
        old_id = self._insert_log(
            shift_date="2026-10-27",
            shift_period="Night (23:00 - 07:00)",
            qty_issue=3,
            qty_return=1,
        )
        self._carry("2026-10-28", "Morning (07:00 - 15:00)")
        self.assertEqual(
            self._carry("2026-10-28", "Afternoon (15:00 - 23:00)"),
            {"carried_count": 1},
        )

        with main._database() as connection:
            rows = connection.execute(
                "SELECT * FROM key_logs ORDER BY id"
            ).fetchall()
        self.assertEqual(len(rows), 3)
        self.assertEqual(rows[1]["carried_from_id"], str(old_id))
        self.assertEqual(rows[2]["carried_from_id"], str(rows[1]["id"]))
        self.assertEqual(rows[2]["qty_issue"], 2)

    def test_afternoon_catches_up_unreturned_keys_from_same_day_night_shift(self):
        night_id = self._insert_log(
            shift_date="2026-10-28",
            shift_period="Night (23:00 - 07:00)",
            room_no="Overnight Room",
        )

        self.assertEqual(
            self._carry("2026-10-28", "Afternoon (15:00 - 23:00)"),
            {"carried_count": 1},
        )

        with main._database() as connection:
            carried = connection.execute(
                "SELECT * FROM key_logs WHERE carried_from_id = ?",
                (str(night_id),),
            ).fetchone()
        self.assertIsNotNone(carried)
        self.assertEqual(carried["shift_period"], "Afternoon (15:00 - 00:00)")

    def test_unreturned_key_becomes_missing_after_24_hours(self):
        log_id = self._insert_log(
            shift_date="2026-10-27",
            shift_period="Morning (07:00 - 15:00)",
            issued_date="27-Oct-2026 08:15 AM",
        )

        marked = main._mark_overdue_logs_as_missing(
            datetime(2026, 10, 28, 8, 15, tzinfo=main.DOHA_TIMEZONE)
        )

        self.assertEqual(marked, 1)
        with main._database() as connection:
            row = connection.execute(
                "SELECT status, is_missing, missing_qty FROM key_logs WHERE id = ?",
                (log_id,),
            ).fetchone()
        self.assertEqual(
            (row["status"], row["is_missing"], row["missing_qty"]),
            ("MISSING", 1, 2),
        )

    def test_long_stay_key_stays_active_until_after_checkout_date(self):
        log_id = self._insert_log(
            shift_date="2026-10-28",
            shift_period="Morning (07:00 - 15:00)",
            issued_date="28-Oct-2026 08:00 AM",
            check_out_date="2026-10-30",
        )

        self.assertEqual(
            main._mark_overdue_logs_as_missing(
                datetime(2026, 10, 29, 12, 0, tzinfo=main.DOHA_TIMEZONE)
            ),
            0,
        )
        with main._database() as connection:
            active = connection.execute(
                "SELECT status, is_missing FROM key_logs WHERE id = ?",
                (log_id,),
            ).fetchone()
        self.assertEqual((active["status"], active["is_missing"]), ("PENDING", 0))

        self.assertEqual(
            main._mark_overdue_logs_as_missing(
                datetime(2026, 10, 31, 0, 0, tzinfo=main.DOHA_TIMEZONE)
            ),
            1,
        )
        with main._database() as connection:
            overdue = connection.execute(
                "SELECT status, is_missing FROM key_logs WHERE id = ?",
                (log_id,),
            ).fetchone()
        self.assertEqual((overdue["status"], overdue["is_missing"]), ("MISSING", 1))

    def test_issuance_persists_checkout_date_and_rejects_invalid_calendar_date(self):
        item = main.KeyLogItem(
            issued_date="28-Oct-2026 08:00 AM",
            check_out_date="2026-10-30",
            staff_name="Staff",
            room_no="Room 101",
            qty_issue=1,
        )
        with patch.object(main, "_request_user", return_value={"id": 1}):
            created = main.add_log(item, authorization="******")
        self.assertEqual(created["check_out_date"], "2026-10-30")
        with main._database() as connection:
            row = connection.execute(
                "SELECT check_out_date FROM key_logs WHERE id = ?",
                (created["id"],),
            ).fetchone()
        self.assertEqual(row["check_out_date"], "2026-10-30")

        invalid_item = main.KeyLogItem(
            issued_date="28-Oct-2026 08:00 AM",
            check_out_date="2026-02-31",
            staff_name="Staff",
            room_no="Room 102",
            qty_issue=1,
        )
        with patch.object(main, "_request_user", return_value={"id": 1}):
            with self.assertRaises(main.HTTPException) as error:
                main.add_log(invalid_item, authorization="******")
        self.assertEqual(error.exception.status_code, 422)

    def test_admin_edit_preserves_checkout_date_when_legacy_client_omits_it(self):
        log_id = self._insert_log(
            shift_date="2026-10-28",
            shift_period="Morning (07:00 - 15:00)",
            check_out_date="2026-10-30",
        )
        item = main.KeyLogItem(
            issued_date="28-Oct-2026 08:00 AM",
            staff_name="Staff",
            room_no="Room 101",
            qty_issue=2,
            shift_date="2026-10-28",
            shift_period="Morning (07:00 - 15:00)",
        )

        with patch.object(main, "_require_admin"):
            main.admin_update_log(log_id, item, authorization="******")
        with main._database() as connection:
            row = connection.execute(
                "SELECT check_out_date FROM key_logs WHERE id = ?",
                (log_id,),
            ).fetchone()
        self.assertEqual(row["check_out_date"], "2026-10-30")

    def test_existing_active_and_archive_tables_migrate_checkout_date(self):
        legacy_directory = tempfile.TemporaryDirectory()
        legacy_path = Path(legacy_directory.name) / "legacy.db"
        with sqlite3.connect(legacy_path) as connection:
            connection.execute(
                """
                CREATE TABLE key_logs (
                    id INTEGER PRIMARY KEY AUTOINCREMENT,
                    issued_date TEXT,
                    staff_name TEXT,
                    room_no TEXT,
                    qty_issue INTEGER,
                    qty_return INTEGER,
                    status TEXT,
                    returned_time TEXT,
                    received_by TEXT,
                    remarks TEXT,
                    guest_or_holder_name TEXT NOT NULL DEFAULT '',
                    shift_date TEXT NOT NULL DEFAULT '',
                    shift_period TEXT NOT NULL DEFAULT '',
                    category TEXT NOT NULL DEFAULT 'Guest Key Card',
                    is_missing INTEGER NOT NULL DEFAULT 0,
                    missing_qty INTEGER NOT NULL DEFAULT 0,
                    is_carried_forward INTEGER NOT NULL DEFAULT 0,
                    original_shift_date TEXT,
                    carried_from_id TEXT
                )
                """
            )
            connection.execute(
                "CREATE TABLE key_logs_archive AS "
                "SELECT * FROM key_logs WHERE 0"
            )
        connection.close()
        current_database = main.DB_FILE
        main.DB_FILE = legacy_path
        try:
            main.init_db()
            with main._database() as connection:
                active_columns = {
                    row["name"]
                    for row in connection.execute(
                        "PRAGMA table_info(key_logs)"
                    ).fetchall()
                }
                archive_columns = {
                    row["name"]
                    for row in connection.execute(
                        "PRAGMA table_info(key_logs_archive)"
                    ).fetchall()
                }
        finally:
            main.DB_FILE = current_database
            legacy_directory.cleanup()

        self.assertIn("check_out_date", active_columns)
        self.assertIn("check_out_date", archive_columns)

    def test_returned_key_is_not_marked_missing_and_carry_preserves_original_age(self):
        returned_id = self._insert_log(
            shift_date="2026-10-27",
            shift_period="Morning (07:00 - 15:00)",
            qty_issue=1,
            qty_return=1,
            status="RETURNED",
            issued_date="25-Oct-2026 08:00 AM",
        )
        active_id = self._insert_log(
            shift_date="2026-10-27",
            shift_period="Night (23:00 - 07:00)",
            issued_date="27-Oct-2026 11:30 PM",
            check_out_date="2026-10-30",
        )

        with patch.object(
            main,
            "_doha_now",
            return_value=datetime(2026, 10, 28, 7, 0, tzinfo=main.DOHA_TIMEZONE),
        ):
            self.assertEqual(
                self._carry("2026-10-28", "Morning (07:00 - 15:00)"),
                {"carried_count": 1},
            )
        with main._database() as connection:
            carried = connection.execute(
                "SELECT issued_date, check_out_date FROM key_logs "
                "WHERE carried_from_id = ?",
                (str(active_id),),
            ).fetchone()
            returned = connection.execute(
                "SELECT status FROM key_logs WHERE id = ?",
                (returned_id,),
            ).fetchone()
        self.assertEqual(carried["issued_date"], "27-Oct-2026 11:30 PM")
        self.assertEqual(carried["check_out_date"], "2026-10-30")
        self.assertEqual(returned["status"], "RETURNED")

    def test_staff_cannot_forge_server_managed_carry_forward_rows(self):
        item = main.KeyLogItem(
            issued_date="28-Oct-2026 08:00 AM",
            staff_name="Staff",
            room_no="Room 103",
            qty_issue=1,
            is_carried_forward=True,
            carried_from_id="42",
        )
        with patch.object(main, "_request_user", return_value={"id": 1}):
            with self.assertRaises(main.HTTPException) as error:
                main.add_log(item, authorization="Bearer test")
        self.assertEqual(error.exception.status_code, 403)


class StaffRosterTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()

    def tearDown(self):
        self.database.cleanup()

    def test_seeded_roster_is_persisted_and_active_by_default(self):
        with main._database() as connection:
            rows = connection.execute(
                "SELECT name, hours, is_active FROM staff_roster ORDER BY id"
            ).fetchall()
        self.assertEqual(
            [(row["name"], row["hours"], row["is_active"]) for row in rows],
            [
                ("Jonayed", "08:00 - 17:00", 1),
                ("Azizul", "15:00 - 00:00", 1),
                ("Wahaj", "12:00 - 21:00", 1),
                ("Hanseef", "00:00 - 09:00", 1),
                ("Supervisor Hania", "08:00 - 17:00", 1),
                ("Manager Mehbuba", "08:00 - 17:00", 1),
            ],
        )

    def test_admin_can_add_edit_deactivate_and_remove_staff(self):
        admin = {"id": 1, "role": "admin"}
        with patch.object(main, "_require_admin"):
            added = main.add_staff_roster_member(
                main.StaffRosterCreate(name=" New Staff ", hours="09:00 - 18:00"),
                authorization="Bearer admin",
            )
            member_id = added["id"]
            edited = main.update_staff_roster_member(
                member_id,
                main.StaffRosterUpdate(
                    name="New Staff",
                    hours="10:00 - 19:00",
                    is_active=False,
                ),
                authorization="Bearer admin",
            )
            self.assertEqual(
                edited,
                {
                    "id": member_id,
                    "name": "New Staff",
                    "hours": "10:00 - 19:00",
                    "is_active": False,
                },
            )
            with patch.object(main, "_request_user", return_value=admin):
                active_rows = main.get_staff_roster(
                    include_inactive=False, authorization="Bearer admin"
                )
                all_rows = main.get_staff_roster(
                    include_inactive=True, authorization="Bearer admin"
                )
                self.assertNotIn(member_id, {row["id"] for row in active_rows})
                self.assertIn(member_id, {row["id"] for row in all_rows})
            removed = main.delete_staff_roster_member(
                member_id, authorization="Bearer admin"
            )
        self.assertEqual(removed, {"message": "Staff member removed"})

    def test_roster_filter_accepts_postgres_boolean_rows(self):
        class FakeResult:
            def fetchall(self):
                return [
                    {"id": 1, "name": "zebra", "hours": "08:00 - 17:00", "is_active": True},
                    {"id": 2, "name": "Alpha", "hours": "09:00 - 18:00", "is_active": False},
                ]

        class FakeConnection:
            def __enter__(self):
                return self

            def __exit__(self, *_):
                return False

            def execute(self, query):
                self.query = query
                return FakeResult()

        connection = FakeConnection()
        with patch.object(main, "_database", return_value=connection):
            with patch.object(
                main, "_request_user", return_value={"id": 2, "role": "reception"}
            ):
                active = main.get_staff_roster(authorization="Bearer reception")
            with patch.object(
                main, "_request_user", return_value={"id": 1, "role": "admin"}
            ):
                all_members = main.get_staff_roster(
                    include_inactive=True, authorization="Bearer admin"
                )

        self.assertNotIn("is_active =", connection.query)
        self.assertEqual([member["id"] for member in active], [1])
        self.assertEqual([member["id"] for member in all_members], [2, 1])

    def test_reception_cannot_view_inactive_roster_entries(self):
        with patch.object(
            main, "_request_user", return_value={"id": 2, "role": "reception"}
        ):
            with self.assertRaises(main.HTTPException) as error:
                main.get_staff_roster(
                    include_inactive=True, authorization="Bearer reception"
                )
        self.assertEqual(error.exception.status_code, 403)

    def test_reception_cannot_mutate_staff_roster(self):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO users (
                    username, display_name, password_hash, role, created_at
                )
                VALUES ('frontdesk', 'Front Desk', 'unused', 'reception', ?)
                """,
                (main._utc_iso(main._utc_now()),),
            )
            user = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (cursor.lastrowid,),
            ).fetchone()
        token = main._create_auth_session(user)["access_token"]
        authorization = f"Bearer {token}"

        with self.assertRaises(main.HTTPException) as add_error:
            main.add_staff_roster_member(
                main.StaffRosterCreate(name="New Staff", hours="08:00 - 17:00"),
                authorization=authorization,
            )
        with self.assertRaises(main.HTTPException) as update_error:
            main.update_staff_roster_member(
                1,
                main.StaffRosterUpdate(
                    name="Jonayed",
                    hours="08:00 - 17:00",
                    is_active=False,
                ),
                authorization=authorization,
            )
        with self.assertRaises(main.HTTPException) as delete_error:
            main.delete_staff_roster_member(1, authorization=authorization)

        self.assertEqual(add_error.exception.status_code, 403)
        self.assertEqual(update_error.exception.status_code, 403)
        self.assertEqual(delete_error.exception.status_code, 403)


class StaffShiftAssignmentTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()

    def tearDown(self):
        self.database.cleanup()

    def _insert_user(self, username, role):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO users (
                    username, display_name, password_hash, role, created_at
                )
                VALUES (?, ?, 'unused', ?, ?)
                """,
                (username, username, role, main._utc_iso(main._utc_now())),
            )
            return cursor.lastrowid

    def _today(self):
        return main._doha_now().date().isoformat()

    def test_staff_shift_assignment_is_persisted_per_user_and_date(self):
        staff_id = self._insert_user("frontdesk", "reception")
        other_staff_id = self._insert_user("nightdesk", "reception")
        users = {
            "Bearer staff": {"id": staff_id, "role": "reception"},
            "Bearer other": {"id": other_staff_id, "role": "reception"},
        }
        shift_date = self._today()
        with patch.object(
            main, "_request_user", side_effect=lambda authorization: users[authorization]
        ):
            self.assertEqual(
                main.get_staff_shift_assignment(
                    shift_date=shift_date,
                    authorization="Bearer staff",
                )["shift_period"],
                None,
            )
            morning = main.StaffShiftAssignment(
                shift_date=shift_date,
                shift_period="Morning (07:00 - 15:00)",
            )
            self.assertEqual(
                main.set_staff_shift_assignment(morning, authorization="Bearer staff"),
                {
                    "shift_date": shift_date,
                    "shift_period": "Morning (08:00 - 17:00)",
                },
            )
            night = main.StaffShiftAssignment(
                shift_date=shift_date,
                shift_period="Night (23:00 - 07:00)",
            )
            main.set_staff_shift_assignment(night, authorization="Bearer staff")
            self.assertEqual(
                main.get_staff_shift_assignment(
                    shift_date=shift_date,
                    authorization="Bearer staff",
                )["shift_period"],
                "Night (00:00 - 09:00)",
            )
            self.assertIsNone(
                main.get_staff_shift_assignment(
                    shift_date=shift_date,
                    authorization="Bearer other",
                )["shift_period"]
            )

    def test_shift_assignment_requires_authentication_and_valid_shift(self):
        with self.assertRaises(main.HTTPException) as error:
            main.get_staff_shift_assignment(
                shift_date="2026-10-28",
                authorization=None,
            )
        self.assertEqual(error.exception.status_code, 401)
        with patch.object(
            main, "_request_user", return_value={"id": 1, "role": "reception"}
        ):
            with self.assertRaises(main.HTTPException) as invalid_shift:
                main.set_staff_shift_assignment(
                    main.StaffShiftAssignment(
                        shift_date=self._today(),
                        shift_period="All Shifts",
                    ),
                    authorization="Bearer staff",
                )
        self.assertEqual(invalid_shift.exception.status_code, 422)

    def test_all_frontend_periods_and_normalized_keys_are_saved(self):
        staff_id = self._insert_user("frontdesk", "reception")
        periods = [
            "Morning (08:00 - 17:00)",
            "Afternoon (15:00 - 00:00)",
            "Swing/Evening (18:00 - 03:00)",
            "Night (00:00 - 09:00)",
        ]
        with patch.object(
            main,
            "_request_user",
            return_value={"id": staff_id, "role": "reception"},
        ):
            for period in periods:
                with self.subTest(period=period):
                    result = main.set_staff_shift_assignment(
                        main.StaffShiftAssignment(
                            shift_date=self._today(),
                            shift_period=period,
                        ),
                        authorization="Bearer staff",
                    )
                    self.assertEqual(result["shift_period"], period)
            normalized = main.set_staff_shift_assignment(
                main.StaffShiftAssignment(
                    shift_date=self._today(),
                    shift_period="swing",
                ),
                authorization="Bearer staff",
            )
        self.assertEqual(normalized["shift_period"], periods[2])

    def test_migrates_existing_shift_period_constraint_and_values(self):
        staff_id = self._insert_user("frontdesk", "reception")
        with main._database() as connection:
            connection.execute("DROP TABLE staff_shift_assignments")
            connection.execute(
                """
                CREATE TABLE staff_shift_assignments (
                    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    shift_date TEXT NOT NULL,
                    shift_period TEXT NOT NULL CHECK (
                        shift_period IN (
                            'Morning (07:00 - 15:00)',
                            'Afternoon (15:00 - 23:00)',
                            'Night (23:00 - 07:00)'
                        )
                    ),
                    updated_at TEXT NOT NULL,
                    PRIMARY KEY (user_id, shift_date)
                )
                """
            )
            connection.execute(
                """
                INSERT INTO staff_shift_assignments
                    (user_id, shift_date, shift_period, updated_at)
                VALUES (?, '2026-10-28', 'Night (23:00 - 07:00)', 'saved')
                """,
                (staff_id,),
            )

        main.init_db()
        with main._database() as connection:
            row = connection.execute(
                "SELECT shift_period FROM staff_shift_assignments WHERE user_id = ?",
                (staff_id,),
            ).fetchone()
        self.assertEqual(row["shift_period"], "Night (00:00 - 09:00)")
        with patch.object(
            main,
            "_request_user",
            return_value={"id": staff_id, "role": "reception"},
        ):
            saved = main.set_staff_shift_assignment(
                main.StaffShiftAssignment(
                    shift_date=self._today(),
                    shift_period="Swing/Evening (18:00 - 03:00)",
                ),
                authorization="Bearer staff",
            )
        self.assertEqual(saved["shift_period"], "Swing/Evening (18:00 - 03:00)")

    def test_authenticated_reception_user_can_update_own_shift(self):
        self._insert_user("frontdesk", "reception")
        with main._database() as connection:
            user = connection.execute(
                """
                SELECT id, username, display_name, role
                FROM users WHERE username = 'frontdesk'
                """
            ).fetchone()
        token = main._create_auth_session(user)["access_token"]
        authorization = f"Bearer {token}"
        assignment = main.StaffShiftAssignment(
            shift_date=self._today(),
            shift_period="Afternoon (15:00 - 23:00)",
        )

        result = main.set_staff_shift_assignment(
            assignment,
            authorization=authorization,
        )
        restored = main.get_staff_shift_assignment(
            shift_date=self._today(),
            authorization=authorization,
        )

        self.assertEqual(result["shift_period"], "Afternoon (15:00 - 00:00)")
        self.assertEqual(restored["shift_period"], "Afternoon (15:00 - 00:00)")


class RoleBoundaryTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()
        self.shift_date = main._doha_now().date().isoformat()
        self.admin_id = self._insert_user("manager", "admin")
        self.reception_id = self._insert_user("frontdesk", "reception")
        with main._database() as connection:
            admin = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (self.admin_id,),
            ).fetchone()
            reception = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (self.reception_id,),
            ).fetchone()
            connection.execute(
                """
                INSERT INTO staff_shift_assignments
                    (user_id, shift_date, shift_period, updated_at)
                VALUES (?, ?, 'Morning (08:00 - 17:00)', ?)
                """,
                (self.reception_id, self.shift_date, main._utc_iso(main._utc_now())),
            )
        self.admin_token = main._create_auth_session(admin)["access_token"]
        self.reception_token = main._create_auth_session(reception)["access_token"]

    def tearDown(self):
        self.database.cleanup()

    def _insert_user(self, username, role):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO users (
                    username, display_name, password_hash, role, created_at
                )
                VALUES (?, ?, 'unused', ?, ?)
                """,
                (username, username.title(), role, main._utc_iso(main._utc_now())),
            )
            return cursor.lastrowid

    def _insert_log(self, shift_date, shift_period, archived=False):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO key_logs (
                    issued_date, staff_name, room_no, qty_issue, qty_return,
                    status, shift_date, shift_period
                )
                VALUES ('2026-12-04 10:00 AM', 'Front Desk', 'Room 100',
                        1, 1, 'RETURNED', ?, ?)
                RETURNING id
                """,
                (shift_date, shift_period),
            )
            log_id = cursor.fetchone()["id"]
            if archived:
                connection.execute(
                    """
                    INSERT INTO key_logs_archive (
                        id, issued_date, staff_name, room_no, qty_issue,
                        qty_return, status, returned_time, received_by, remarks,
                        guest_or_holder_name, shift_date, shift_period, category,
                        is_missing, missing_qty, is_carried_forward,
                        original_shift_date, carried_from_id, archived_at
                    )
                    SELECT id, issued_date, staff_name, room_no, qty_issue,
                           qty_return, status, returned_time, received_by, remarks,
                           guest_or_holder_name, shift_date, shift_period, category,
                           is_missing, missing_qty, is_carried_forward,
                           original_shift_date, carried_from_id, '2026-12-04'
                    FROM key_logs WHERE id = ?
                    """,
                    (log_id,),
                )
                connection.execute("DELETE FROM key_logs WHERE id = ?", (log_id,))
        return log_id

    def test_reception_logs_are_limited_to_assigned_current_shift(self):
        current_id = self._insert_log(
            self.shift_date, "Morning (08:00 - 17:00)"
        )
        self._insert_log(self.shift_date, "Night (00:00 - 09:00)")
        self._insert_log("2026-12-03", "Morning (08:00 - 17:00)")
        self._insert_log(
            self.shift_date, "Morning (08:00 - 17:00)", archived=True
        )

        reception_logs = main.get_logs(
            authorization=f"Bearer {self.reception_token}"
        )
        admin_logs = main.get_logs(authorization=f"Bearer {self.admin_token}")

        self.assertEqual([row["id"] for row in reception_logs], [current_id])
        self.assertEqual(len(admin_logs), 4)

    def test_reception_cannot_access_admin_reports_users_or_shifts(self):
        authorization = f"Bearer {self.reception_token}"
        with self.assertRaises(main.HTTPException) as report_error:
            main.get_latest_daily_report(authorization=authorization)
        with self.assertRaises(main.HTTPException) as users_error:
            main.get_admin_users(authorization=authorization)
        with self.assertRaises(main.HTTPException) as shifts_error:
            main.get_admin_staff_shift_assignments(
                shift_date=self.shift_date,
                authorization=authorization,
            )

        self.assertEqual(report_error.exception.status_code, 403)
        self.assertEqual(users_error.exception.status_code, 403)
        self.assertEqual(shifts_error.exception.status_code, 403)

    def test_admin_can_manage_users_and_revoke_changed_sessions(self):
        accounts = main.get_admin_users(
            authorization=f"Bearer {self.admin_token}"
        )
        self.assertEqual(len(accounts), 2)
        self.assertNotIn("password_hash", accounts[0])

        promoted = main.update_admin_user(
            self.reception_id,
            main.AdminUserUpdate(role="admin", is_active=True),
            authorization=f"Bearer {self.admin_token}",
        )
        self.assertEqual(promoted["role"], "admin")
        with self.assertRaises(main.HTTPException) as expired:
            main.get_current_user(
                authorization=f"Bearer {self.reception_token}"
            )
        self.assertEqual(expired.exception.status_code, 401)

    def test_admin_cannot_remove_the_last_active_admin(self):
        legacy_admin_token = "test-legacy-admin-token"
        main.admin_tokens[legacy_admin_token] = (
            main.time.monotonic() + main.ADMIN_TOKEN_TTL_SECONDS
        )
        with self.assertRaises(main.HTTPException) as error:
            main.update_admin_user(
                self.admin_id,
                main.AdminUserUpdate(role="reception", is_active=True),
                authorization=f"Bearer {legacy_admin_token}",
            )
        self.assertEqual(error.exception.status_code, 409)

    def test_admin_can_assign_reception_shifts_for_any_date(self):
        assignments = main.get_admin_staff_shift_assignments(
            shift_date="2027-01-01",
            authorization=f"Bearer {self.admin_token}",
        )
        self.assertEqual(len(assignments), 1)
        self.assertIsNone(assignments[0]["shift_period"])

        result = main.set_admin_staff_shift_assignment(
            self.reception_id,
            main.StaffShiftAssignment(
                shift_date="2027-01-01",
                shift_period="Night (00:00 - 09:00)",
            ),
            authorization=f"Bearer {self.admin_token}",
        )
        self.assertEqual(
            result,
            {
                "user_id": self.reception_id,
                "shift_date": "2027-01-01",
                "shift_period": "Night (00:00 - 09:00)",
            },
        )

    def test_reception_can_issue_only_for_its_assigned_current_shift(self):
        item = main.KeyLogItem(
            issued_date="04-Dec-2026 10:00 AM",
            staff_name="Front Desk",
            room_no="Room 204",
            qty_issue=1,
            shift_date=self.shift_date,
            shift_period="Morning (08:00 - 17:00)",
        )
        created = main.add_log(
            item,
            authorization=f"Bearer {self.reception_token}",
        )
        self.assertIsNotNone(created["id"])

        with self.assertRaises(main.HTTPException) as error:
            main.add_log(
                item.model_copy(update={"shift_period": "Night (00:00 - 09:00)"}),
                authorization=f"Bearer {self.reception_token}",
            )
        self.assertEqual(error.exception.status_code, 403)


class DailyReportAndArchiveTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()

    def tearDown(self):
        self.database.cleanup()

    def _insert_log(
        self,
        *,
        shift_date,
        shift_period="Morning (07:00 - 15:00)",
        status="PENDING",
        carried_from_id=None,
        qty_issue=2,
        qty_return=0,
        check_out_date=None,
    ):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO key_logs (
                    issued_date, check_out_date, staff_name, room_no, qty_issue, qty_return,
                    status, shift_date, shift_period, carried_from_id
                )
                VALUES (?, ?, 'Staff', 'Room 101', ?, ?, ?, ?, ?, ?)
                """,
                (
                    f"{shift_date} 08:00 AM",
                    check_out_date,
                    qty_issue,
                    qty_return,
                    status,
                    shift_date,
                    shift_period,
                    carried_from_id,
                ),
            )
            return cursor.lastrowid

    def test_daily_report_is_idempotent_and_requires_authentication(self):
        self._insert_log(
            shift_date="2026-10-27",
            status="RETURNED",
            qty_issue=2,
            qty_return=2,
        )
        self.assertEqual(
            main._generate_due_daily_reports(date(2026, 10, 28)),
            1,
        )
        self.assertEqual(
            main._generate_due_daily_reports(date(2026, 10, 28)),
            0,
        )

        with patch.object(
            main,
            "_require_admin",
            side_effect=main.HTTPException(status_code=401),
        ):
            with self.assertRaises(main.HTTPException) as error:
                main.get_latest_daily_report()
        self.assertEqual(error.exception.status_code, 401)

        with patch.object(main, "_require_admin"):
            report = main.get_latest_daily_report(authorization="******")["report"]
        self.assertEqual(report["report_date"], "2026-10-27")
        self.assertIn("Room 101", report["csv_content"])
        self.assertIn("Qty Returned", report["csv_content"])
        self.assertEqual(report["csv_content"].count("\r\n"), 2)

    def test_daily_report_includes_expected_check_out_date(self):
        self._insert_log(
            shift_date="2026-10-27",
            check_out_date="2026-10-30",
        )

        report_csv = main._daily_csv("2026-10-27")

        self.assertIn("Check-out Date", report_csv)
        self.assertIn("2026-10-30", report_csv)

    def test_weekly_archive_preserves_pending_keys_and_purges_after_retention(self):
        complete_id = self._insert_log(
            shift_date="2026-10-18",
            status="RETURNED",
            qty_issue=1,
            qty_return=1,
        )
        pending_id = self._insert_log(
            shift_date="2026-10-18",
            status="PENDING",
        )
        carried_parent_id = self._insert_log(
            shift_date="2026-10-18",
            status="PENDING",
        )
        carried_child_id = self._insert_log(
            shift_date="2026-10-19",
            status="PENDING",
            carried_from_id=str(carried_parent_id),
        )
        expired_id = self._insert_log(
            shift_date="2026-07-01",
            status="RETURNED",
            qty_issue=1,
            qty_return=1,
        )
        with main._database() as connection:
            connection.executemany(
                """
                INSERT INTO key_log_audit
                    (log_id, actor_id, actor_username, actor_role, action,
                     before_json, after_json, created_at)
                VALUES (?, 1, 'admin', 'admin', 'CORRECT', '{}', '{}', ?)
                """,
                [
                    (expired_id, "2026-09-27T23:59:59+03:00"),
                    (expired_id, "2026-09-28T00:00:00+03:00"),
                ],
            )
            connection.executemany(
                """
                INSERT INTO daily_reports (report_date, generated_at, csv_content)
                VALUES (?, '2026-10-28T00:00:00+03:00', 'report')
                """,
                [("2026-09-27",), ("2026-09-28",)],
            )

        self.assertEqual(main._run_weekly_archive(date(2026, 10, 28)), 3)
        with main._database() as connection:
            active_ids = {
                row["id"]
                for row in connection.execute("SELECT id FROM key_logs").fetchall()
            }
            archived_ids = {
                row["id"]
                for row in connection.execute(
                    "SELECT id FROM key_logs_archive"
                ).fetchall()
            }
            audit_dates = [
                row["created_at"]
                for row in connection.execute(
                    "SELECT created_at FROM key_log_audit ORDER BY created_at"
                ).fetchall()
            ]
            report_dates = [
                row["report_date"]
                for row in connection.execute(
                    "SELECT report_date FROM daily_reports ORDER BY report_date"
                ).fetchall()
            ]
        self.assertEqual(active_ids, {pending_id, carried_child_id})
        self.assertEqual(archived_ids, {complete_id, carried_parent_id})
        self.assertNotIn(expired_id, active_ids | archived_ids)
        self.assertEqual(audit_dates, ["2026-09-28T00:00:00+03:00"])
        self.assertEqual(report_dates, ["2026-09-28"])

        late_log_id = self._insert_log(
            shift_date="2026-10-18",
            status="RETURNED",
            qty_issue=1,
            qty_return=1,
        )
        self.assertEqual(main._run_weekly_archive(date(2026, 10, 29)), 0)
        self.assertEqual(main._run_weekly_archive(date(2026, 11, 2)), 1)

        with patch.object(
            main, "_request_user", return_value={"id": 1, "role": "admin"}
        ):
            logs = main.get_logs(authorization="******")
        self.assertEqual({row["id"] for row in logs}, active_ids | archived_ids | {late_log_id})


class StaffLogManagementTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()
        self.shift_date = "2026-10-28"
        self.shift_period = "Morning (08:00 - 17:00)"
        self.clock_patcher = patch.object(
            main,
            "_doha_now",
            return_value=datetime(2026, 10, 28, 10, tzinfo=main.DOHA_TIMEZONE),
        )
        self.clock_patcher.start()

    def tearDown(self):
        self.clock_patcher.stop()
        self.database.cleanup()

    def _insert_log(self, **overrides):
        values = {
            "shift_date": self.shift_date,
            "shift_period": self.shift_period,
            "status": "PENDING",
            "is_carried_forward": 0,
            "carried_from_id": None,
            "is_missing": 0,
            "qty_issue": 3,
            "qty_return": 0,
        }
        values.update(overrides)
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO key_logs (
                    issued_date, staff_name, room_no, qty_issue, qty_return,
                    status, shift_date, shift_period, is_carried_forward,
                    carried_from_id, is_missing
                )
                VALUES ('issued', 'Jonayed', 'Room 405', ?, ?, ?, ?, ?, ?, ?, ?)
                """,
                (
                    values["qty_issue"],
                    values["qty_return"],
                    values["status"],
                    values["shift_date"],
                    values["shift_period"],
                    values["is_carried_forward"],
                    values["carried_from_id"],
                    values["is_missing"],
                ),
            )
            return cursor.lastrowid

    def _staff(self):
        return {"id": 7, "username": "frontdesk", "role": "reception"}

    def test_staff_correction_records_before_and_after_audit_snapshots(self):
        log_id = self._insert_log()
        correction = main.StaffLogCorrection(
            staff_name="Azizul",
            room_no="Room 406",
            guest_or_holder_name="Guest A",
            qty_issue=4,
            remarks="Corrected room and quantity",
        )
        with patch.object(main, "_request_user", return_value=self._staff()):
            response = main.staff_correct_log(log_id, correction, authorization="Bearer staff")

        self.assertIn("corrected successfully", response["message"])
        with main._database() as connection:
            log = connection.execute(
                "SELECT * FROM key_logs WHERE id = ?", (log_id,)
            ).fetchone()
            audit = connection.execute(
                "SELECT * FROM key_log_audit WHERE log_id = ?", (log_id,)
            ).fetchone()
        self.assertEqual(log["room_no"], "Room 406")
        self.assertEqual(log["qty_issue"], 4)
        self.assertEqual(audit["actor_username"], "frontdesk")
        self.assertEqual(audit["actor_role"], "reception")
        self.assertEqual(audit["action"], "CORRECT")
        self.assertEqual(main.json.loads(audit["before_json"])["room_no"], "Room 405")
        self.assertEqual(main.json.loads(audit["after_json"])["room_no"], "Room 406")
        with patch.object(main, "_require_admin"):
            audit_rows = main.get_log_audit(
                log_id=log_id,
                authorization="Bearer admin",
            )
        self.assertEqual(len(audit_rows), 1)
        self.assertEqual(audit_rows[0]["action"], "CORRECT")

    def test_staff_delete_is_audited_and_carry_forward_sources_are_protected(self):
        log_id = self._insert_log()
        with patch.object(main, "_request_user", return_value=self._staff()):
            response = main.staff_delete_log(log_id, authorization="Bearer staff")
        self.assertIn("audit log", response["message"])
        with main._database() as connection:
            self.assertIsNone(
                connection.execute(
                    "SELECT 1 FROM key_logs WHERE id = ?", (log_id,)
                ).fetchone()
            )
            audit = connection.execute(
                "SELECT action, before_json, actor_username FROM key_log_audit "
                "WHERE log_id = ?",
                (log_id,),
            ).fetchone()
        self.assertEqual(audit["action"], "DELETE")
        self.assertEqual(audit["actor_username"], "frontdesk")
        self.assertIn("Room 405", audit["before_json"])

        carried_id = self._insert_log(
            is_carried_forward=1,
            carried_from_id="999",
        )
        with patch.object(main, "_request_user", return_value=self._staff()):
            with self.assertRaises(main.HTTPException) as correction_error:
                main.staff_correct_log(
                    carried_id,
                    main.StaffLogCorrection(
                        staff_name="Staff",
                        room_no="Room 1",
                        qty_issue=2,
                    ),
                    authorization="Bearer staff",
                )
            with self.assertRaises(main.HTTPException) as carried_delete_error:
                main.staff_delete_log(
                    carried_id,
                    authorization="Bearer staff",
                )
        self.assertEqual(correction_error.exception.status_code, 409)
        self.assertEqual(carried_delete_error.exception.status_code, 409)

        source_id = self._insert_log()
        self._insert_log(
            shift_date="2026-10-29",
            shift_period="Afternoon (15:00 - 23:00)",
            is_carried_forward=1,
            carried_from_id=str(source_id),
        )
        with patch.object(main, "_request_user", return_value=self._staff()):
            with self.assertRaises(main.HTTPException) as error:
                main.staff_delete_log(source_id, authorization="Bearer staff")
        self.assertEqual(error.exception.status_code, 409)

    def test_authenticated_reception_token_can_correct_and_delete_logs(self):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO users (
                    username, display_name, password_hash, role, created_at
                )
                VALUES ('frontdesk', 'Front Desk', 'unused', 'reception', ?)
                """,
                (main._utc_iso(main._utc_now()),),
            )
            user = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (cursor.lastrowid,),
            ).fetchone()
        token = main._create_auth_session(user)["access_token"]
        authorization = f"Bearer {token}"
        log_id = self._insert_log()

        corrected = main.staff_correct_log(
            log_id,
            main.StaffLogCorrection(
                staff_name="Front Desk",
                room_no="Room 406",
                qty_issue=3,
            ),
            authorization=authorization,
        )
        deleted = main.staff_delete_log(log_id, authorization=authorization)

        self.assertIn("corrected successfully", corrected["message"])
        self.assertIn("audit log", deleted["message"])
        with main._database() as connection:
            actions = connection.execute(
                "SELECT action, actor_role FROM key_log_audit "
                "WHERE log_id = ? ORDER BY id",
                (log_id,),
            ).fetchall()
        self.assertEqual(
            [(row["action"], row["actor_role"]) for row in actions],
            [("CORRECT", "reception"), ("DELETE", "reception")],
        )

    def test_staff_can_correct_missing_logs_but_cannot_reduce_below_returns(self):
        missing_id = self._insert_log(status="MISSING", is_missing=1)
        returned_id = self._insert_log(qty_issue=3, qty_return=2)
        with patch.object(main, "_request_user", return_value=self._staff()):
            corrected = main.staff_correct_log(
                missing_id,
                main.StaffLogCorrection(
                    staff_name="Staff",
                    room_no="Room 1",
                    qty_issue=3,
                ),
                authorization="Bearer staff",
            )
            with self.assertRaises(main.HTTPException) as quantity_error:
                main.staff_correct_log(
                    returned_id,
                    main.StaffLogCorrection(
                        staff_name="Staff",
                        room_no="Room 1",
                        qty_issue=1,
                    ),
                    authorization="Bearer staff",
                )
        self.assertIn("corrected successfully", corrected["message"])
        self.assertEqual(quantity_error.exception.status_code, 422)
        with main._database() as connection:
            corrected_log = connection.execute(
                "SELECT status, is_missing FROM key_logs WHERE id = ?",
                (missing_id,),
            ).fetchone()
        self.assertEqual(corrected_log["status"], "PENDING")
        self.assertEqual(corrected_log["is_missing"], 0)

    def test_staff_correction_cannot_exceed_configured_inventory(self):
        log_id = self._insert_log(qty_issue=3, qty_return=0)
        with main._database() as connection:
            connection.execute(
                "UPDATE app_settings SET setting_value = '3' "
                "WHERE setting_key = 'total_inventory'"
            )
        with patch.object(main, "_request_user", return_value=self._staff()):
            with self.assertRaises(main.HTTPException) as error:
                main.staff_correct_log(
                    log_id,
                    main.StaffLogCorrection(
                        staff_name="Staff",
                        room_no="Room 1",
                        qty_issue=4,
                    ),
                    authorization="Bearer staff",
                )
        self.assertEqual(error.exception.status_code, 422)


class PasswordResetWorkflowTests(unittest.TestCase):
    def setUp(self):
        self.database = tempfile.TemporaryDirectory()
        main.DB_FILE = Path(self.database.name) / "hotel_keys.db"
        main.init_db()
        self.reception_id = self._insert_user(
            "frontdesk", "reception", "old-password"
        )
        self.admin_id = self._insert_user("manager", "admin", "admin-password")
        with main._database() as connection:
            reception = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (self.reception_id,),
            ).fetchone()
            admin = connection.execute(
                "SELECT id, username, display_name, role FROM users WHERE id = ?",
                (self.admin_id,),
            ).fetchone()
        self.reception_token = main._create_auth_session(reception)[
            "access_token"
        ]
        self.admin_token = main._create_auth_session(admin)["access_token"]

    def tearDown(self):
        self.database.cleanup()

    def _insert_user(self, username, role, password):
        with main._database() as connection:
            cursor = connection.execute(
                """
                INSERT INTO users (
                    username, display_name, password_hash, role, created_at
                )
                VALUES (?, ?, ?, ?, ?)
                """,
                (
                    username,
                    username.title(),
                    main._hash_password(password),
                    role,
                    main._utc_iso(main._utc_now()),
                ),
            )
            return cursor.lastrowid

    def _authorization(self, token):
        return f"Bearer {token}"

    def test_promoting_existing_account_grants_admin_role_to_its_session(self):
        with main._database() as connection:
            connection.execute(
                "UPDATE users SET role = 'admin' WHERE id = ?",
                (self.reception_id,),
            )

        user = main.get_current_user(
            authorization=self._authorization(self.reception_token)
        )
        self.assertEqual(user["role"], "admin")
        main._require_admin(self._authorization(self.reception_token))

    def test_requests_are_persisted_and_visible_only_to_admins(self):
        existing_response = main.forgot_password(
            main.PasswordResetRequest(username=" FRONTDESK ")
        )
        unknown_response = main.forgot_password(
            main.PasswordResetRequest(username="not-a-user")
        )
        self.assertEqual(existing_response, unknown_response)

        requests = main.list_password_reset_requests(
            authorization=self._authorization(self.admin_token)
        )
        self.assertEqual(len(requests), 1)
        self.assertEqual(requests[0]["user_id"], self.reception_id)
        self.assertEqual(requests[0]["requested_username"], "frontdesk")
        self.assertIn("created_at", requests[0])
        with main._database() as connection:
            row = connection.execute(
                "SELECT resolved_at FROM password_reset_requests WHERE id = ?",
                (requests[0]["id"],),
            ).fetchone()
        self.assertIsNone(row["resolved_at"])

        with self.assertRaises(main.HTTPException) as error:
            main.list_password_reset_requests(
                authorization=self._authorization(self.reception_token)
            )
        self.assertEqual(error.exception.status_code, 403)

    def test_admin_reset_hashes_password_resolves_request_and_revokes_sessions(self):
        main.forgot_password(
            main.PasswordResetRequest(username="frontdesk")
        )

        result = main.admin_reset_user_password(
            self.reception_id,
            main.AdminPasswordReset(password="new-secure-password"),
            authorization=self._authorization(self.admin_token),
        )

        self.assertEqual(result["message"], "Password reset successfully")
        with main._database() as connection:
            user = connection.execute(
                "SELECT password_hash FROM users WHERE id = ?",
                (self.reception_id,),
            ).fetchone()
            request = connection.execute(
                """
                SELECT resolved_at FROM password_reset_requests
                WHERE user_id = ?
                """,
                (self.reception_id,),
            ).fetchone()
        self.assertTrue(
            main._verify_password("new-secure-password", user["password_hash"])
        )
        self.assertNotEqual(user["password_hash"], "new-secure-password")
        self.assertIsNotNone(request["resolved_at"])
        self.assertIsNone(main._user_for_token(self.reception_token))

    def test_reception_user_cannot_reset_an_account_password(self):
        with self.assertRaises(main.HTTPException) as error:
            main.admin_reset_user_password(
                self.reception_id,
                main.AdminPasswordReset(password="new-secure-password"),
                authorization=self._authorization(self.reception_token),
            )
        self.assertEqual(error.exception.status_code, 403)


if __name__ == "__main__":
    unittest.main()
