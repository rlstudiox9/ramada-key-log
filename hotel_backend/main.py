import asyncio
import csv
import hmac
import hashlib
import io
import json
import logging
import os
import re
import secrets
import sqlite3
import time
from contextlib import asynccontextmanager
from contextlib import contextmanager
from datetime import date, datetime, timedelta, timezone
from pathlib import Path
from typing import AsyncIterator, Dict, Iterator, Literal, Optional
from zoneinfo import ZoneInfo

import psycopg
from fastapi import FastAPI, Header, HTTPException, Request
from fastapi.middleware.cors import CORSMiddleware
from pydantic import BaseModel, Field
from psycopg.rows import dict_row
from starlette.responses import FileResponse

logger = logging.getLogger(__name__)
DOHA_TIMEZONE = ZoneInfo("Asia/Qatar")
MAINTENANCE_INTERVAL_SECONDS = 60
ARCHIVE_AFTER_DAYS = 7
DEFAULT_RETENTION_DAYS = 30
MAX_RETENTION_DAYS = 36500


def _configured_retention_days(value: Optional[str]) -> int:
    if value is not None:
        try:
            retention_days = int(value)
        except ValueError:
            retention_days = 0
        if 1 <= retention_days <= MAX_RETENTION_DAYS:
            return retention_days
        logger.warning(
            "KEY_LOG_RETENTION_DAYS must be between 1 and %s; using the %s-day default",
            MAX_RETENTION_DAYS,
            DEFAULT_RETENTION_DAYS,
        )
    return DEFAULT_RETENTION_DAYS


RETENTION_DAYS = _configured_retention_days(os.getenv("KEY_LOG_RETENTION_DAYS"))
LOG_COLUMNS = (
    "id, issued_date, check_out_date, staff_name, room_no, qty_issue, "
    "qty_return, status, returned_time, received_by, remarks, "
    "guest_or_holder_name, shift_date, shift_period, category, is_missing, "
    "missing_qty, is_carried_forward, original_shift_date, carried_from_id"
)


@asynccontextmanager
async def lifespan(_: FastAPI) -> AsyncIterator[None]:
    task = asyncio.create_task(_maintenance_loop())
    try:
        yield
    finally:
        task.cancel()
        try:
            await task
        except asyncio.CancelledError:
            pass


app = FastAPI(title="Ramada Hotel Key Log API", lifespan=lifespan)
WEB_BUILD_DIR = Path(
    os.getenv(
        "FLUTTER_WEB_BUILD_DIR",
        str(Path(__file__).parent.parent / "flutter_hotel_log" / "build" / "web"),
    )
)
API_PATH_PREFIXES = (
    "api",
    "docs",
    "health",
    "auth",
    "inventory",
    "admin",
    "logs",
    "reports",
    "staff",
    "staff-roster",
    "openapi.json",
    "redoc",
)

app.add_middleware(
    CORSMiddleware,
    allow_origins=["*"],
    allow_credentials=False,
    allow_methods=["*"],
    allow_headers=["*"],
)

@app.get("/health")
def health_check():
    return {"status": "ok"}


def _database_file() -> Optional[Path]:
    if os.getenv("DATABASE_URL", "").strip():
        return None
    configured_path = os.getenv("HOTEL_KEYS_DB", "").strip()
    if os.getenv("RENDER_SERVICE_ID") and not configured_path:
        raise RuntimeError(
            "DATABASE_URL must configure Postgres, or HOTEL_KEYS_DB must point "
            "to a Render persistent disk; refusing to start with an ephemeral database"
        )
    return (
        Path(configured_path)
        if configured_path
        else Path(__file__).with_name("hotel_keys.db")
    )


DB_FILE = _database_file()
ADMIN_TOKEN_TTL_SECONDS = 8 * 60 * 60
AUTH_SESSION_TTL_DAYS = 30
ADMIN_LOGIN_WINDOW_SECONDS = 15 * 60
ADMIN_LOGIN_MAX_ATTEMPTS = 5
PASSWORD_HASH_ITERATIONS = 310_000
admin_tokens: Dict[str, float] = {}
admin_login_attempts: Dict[str, list[float]] = {}
auth_login_attempts: Dict[str, list[float]] = {}


def _doha_now() -> datetime:
    return datetime.now(DOHA_TIMEZONE)


def _parse_issued_datetime(value: str) -> datetime:
    try:
        parsed = datetime.fromisoformat(value.replace("Z", "+00:00"))
    except ValueError:
        for date_format in ("%d-%b-%Y %I:%M %p", "%Y-%m-%d %I:%M %p"):
            try:
                parsed = datetime.strptime(value, date_format)
                break
            except ValueError:
                continue
        else:
            raise ValueError(f"Unsupported issued date/time: {value!r}")
    if parsed.tzinfo is None:
        return parsed.replace(tzinfo=DOHA_TIMEZONE)
    return parsed.astimezone(DOHA_TIMEZONE)


def _log_overdue_at(row: sqlite3.Row | dict) -> datetime:
    issued_at = _parse_issued_datetime(row["issued_date"])
    overdue_at = issued_at + timedelta(hours=24)
    check_out_date = row["check_out_date"]
    if check_out_date:
        check_out = date.fromisoformat(check_out_date)
        after_checkout = datetime.combine(
            check_out + timedelta(days=1), datetime.min.time(), DOHA_TIMEZONE
        )
        overdue_at = max(overdue_at, after_checkout)
    return overdue_at


def _mark_overdue_logs_as_missing(now: Optional[datetime] = None) -> int:
    current_time = now.astimezone(DOHA_TIMEZONE) if now else _doha_now()
    marked_count = 0
    with _database() as connection:
        carried_parent_ids = {
            row["carried_from_id"]
            for row in connection.execute(
                """
                SELECT carried_from_id FROM key_logs
                WHERE carried_from_id IS NOT NULL
                UNION
                SELECT carried_from_id FROM key_logs_archive
                WHERE carried_from_id IS NOT NULL
                """
            )
        }
        for table in ("key_logs", "key_logs_archive"):
            candidates = connection.execute(
                f"""
                SELECT id, issued_date, check_out_date, qty_issue, qty_return
                FROM {table}
                WHERE status = 'PENDING'
                  AND is_missing = 0
                  AND qty_issue > qty_return
                """
            ).fetchall()
            for row in candidates:
                if str(row["id"]) in carried_parent_ids:
                    continue
                try:
                    overdue_at = _log_overdue_at(row)
                except (ValueError, TypeError, AttributeError) as error:
                    logger.warning(
                        "Could not determine overdue time for key log %s: %s",
                        row["id"],
                        error,
                    )
                    continue
                if current_time < overdue_at:
                    continue
                missing_qty = row["qty_issue"] - row["qty_return"]
                connection.execute(
                    f"""
                    UPDATE {table}
                    SET status = 'MISSING', is_missing = 1, missing_qty = ?
                    WHERE id = ?
                    """,
                    (missing_qty, row["id"]),
                )
                marked_count += 1
    return marked_count


class _PostgresConnection:
    def __init__(self, connection):
        self._connection = connection

    @staticmethod
    def _query_and_params(query, params):
        ignore_conflicts = bool(
            re.search(r"\bINSERT\s+OR\s+IGNORE\s+INTO\b", query, re.IGNORECASE)
        )
        query = re.sub(
            r"\bINSERT\s+OR\s+IGNORE\s+INTO\b",
            "INSERT INTO",
            query,
            flags=re.IGNORECASE,
        )
        query = re.sub(r"\s+COLLATE\s+NOCASE\b", "", query, flags=re.IGNORECASE)
        query = query.replace("?", "%s")
        if ignore_conflicts:
            query = query.rstrip().rstrip(";") + " ON CONFLICT DO NOTHING"
        if isinstance(params, (tuple, list)):
            params = tuple(
                int(value) if isinstance(value, bool) else value for value in params
            )
        return query, params

    def execute(self, query, params=()):
        if query.strip().upper() == "BEGIN IMMEDIATE":
            self._connection.execute("BEGIN")
            return self._connection.execute(
                "SELECT pg_advisory_xact_lock(731955104)"
            )
        query, params = self._query_and_params(query, params)
        return self._connection.execute(query, params)

    def executemany(self, query, parameters):
        query, _ = self._query_and_params(query, ())
        converted_parameters = [
            tuple(int(value) if isinstance(value, bool) else value for value in row)
            for row in parameters
        ]
        return self._connection.cursor().executemany(query, converted_parameters)

    def commit(self):
        self._connection.commit()

    def rollback(self):
        self._connection.rollback()

    def close(self):
        self._connection.close()


@contextmanager
def _database() -> Iterator[sqlite3.Connection | _PostgresConnection]:
    database_url = os.getenv("DATABASE_URL", "").strip()
    if database_url:
        raw_connection = psycopg.connect(
            database_url,
            connect_timeout=10,
            row_factory=dict_row,
        )
        connection = _PostgresConnection(raw_connection)
    else:
        if DB_FILE is None:
            raise RuntimeError("Set DATABASE_URL or HOTEL_KEYS_DB before starting")
        raw_connection = sqlite3.connect(DB_FILE, timeout=10)
        raw_connection.row_factory = sqlite3.Row
        connection = raw_connection
    try:
        if isinstance(connection, sqlite3.Connection):
            connection.execute("PRAGMA busy_timeout = 10000")
        yield connection
        connection.commit()
    except Exception:
        connection.rollback()
        raise
    finally:
        connection.close()


def init_db() -> None:
    if os.getenv("DATABASE_URL", "").strip():
        schema_path = Path(__file__).resolve().parent.parent / "supabase_schema.sql"
        schema = schema_path.read_text(encoding="utf-8")
        with _database() as connection:
            for statement in schema.split(";"):
                if statement.strip():
                    connection.execute(statement)
        return
    with _database() as connection:
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS key_logs (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                issued_date TEXT,
                check_out_date TEXT,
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
        columns = {
            row["name"]
            for row in connection.execute("PRAGMA table_info(key_logs)").fetchall()
        }
        new_columns = {
            "check_out_date": "TEXT",
            "guest_or_holder_name": "TEXT NOT NULL DEFAULT ''",
            "shift_date": "TEXT NOT NULL DEFAULT ''",
            "shift_period": "TEXT NOT NULL DEFAULT ''",
            "category": "TEXT NOT NULL DEFAULT 'Guest Key Card'",
            "is_missing": "INTEGER NOT NULL DEFAULT 0",
            "missing_qty": "INTEGER NOT NULL DEFAULT 0",
            "is_carried_forward": "INTEGER NOT NULL DEFAULT 0",
            "original_shift_date": "TEXT",
            "carried_from_id": "TEXT",
        }
        for column, definition in new_columns.items():
            if column not in columns:
                connection.execute(
                    f"ALTER TABLE key_logs ADD COLUMN {column} {definition}"
                )
        connection.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_key_logs_shift_history
            ON key_logs (shift_date, shift_period, id)
            """
        )
        connection.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_key_logs_carried_from
            ON key_logs (carried_from_id)
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS key_logs_archive AS
            SELECT * FROM key_logs WHERE 0
            """
        )
        archive_columns = {
            row["name"]
            for row in connection.execute(
                "PRAGMA table_info(key_logs_archive)"
            ).fetchall()
        }
        if "archived_at" not in archive_columns:
            connection.execute(
                "ALTER TABLE key_logs_archive "
                "ADD COLUMN archived_at TEXT NOT NULL DEFAULT ''"
            )
        if "check_out_date" not in archive_columns:
            connection.execute(
                "ALTER TABLE key_logs_archive ADD COLUMN check_out_date TEXT"
            )
        connection.execute(
            """
            CREATE UNIQUE INDEX IF NOT EXISTS idx_key_logs_archive_id
            ON key_logs_archive (id)
            """
        )
        connection.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_key_logs_archive_shift
            ON key_logs_archive (shift_date, shift_period, id)
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS daily_reports (
                report_date TEXT PRIMARY KEY,
                generated_at TEXT NOT NULL,
                csv_content TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS maintenance_state (
                state_key TEXT PRIMARY KEY,
                state_value TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS key_log_audit (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                log_id INTEGER NOT NULL,
                actor_id INTEGER NOT NULL,
                actor_username TEXT NOT NULL,
                actor_role TEXT NOT NULL,
                action TEXT NOT NULL CHECK (action IN ('CORRECT', 'DELETE')),
                before_json TEXT NOT NULL,
                after_json TEXT,
                created_at TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            CREATE INDEX IF NOT EXISTS idx_key_log_audit_log_id
            ON key_log_audit (log_id, id)
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS users (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                username TEXT NOT NULL UNIQUE COLLATE NOCASE,
                display_name TEXT NOT NULL,
                password_hash TEXT NOT NULL,
                role TEXT NOT NULL CHECK (role IN ('reception', 'admin')),
                created_at TEXT NOT NULL,
                is_active INTEGER NOT NULL DEFAULT 1
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS auth_sessions (
                token_hash TEXT PRIMARY KEY,
                user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                created_at TEXT NOT NULL,
                expires_at TEXT NOT NULL,
                revoked_at TEXT
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS staff_shift_assignments (
                user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                shift_date TEXT NOT NULL,
                shift_period TEXT NOT NULL,
                updated_at TEXT NOT NULL,
                PRIMARY KEY (user_id, shift_date)
            )
            """
        )
        assignment_table = connection.execute(
            """
            SELECT sql FROM sqlite_master
            WHERE type = 'table' AND name = 'staff_shift_assignments'
            """
        ).fetchone()
        if assignment_table and "shift_period IN" in (assignment_table["sql"] or ""):
            connection.execute(
                """
                CREATE TABLE staff_shift_assignments_new (
                    user_id INTEGER NOT NULL REFERENCES users(id) ON DELETE CASCADE,
                    shift_date TEXT NOT NULL,
                    shift_period TEXT NOT NULL,
                    updated_at TEXT NOT NULL,
                    PRIMARY KEY (user_id, shift_date)
                )
                """
            )
            connection.execute(
                """
                INSERT INTO staff_shift_assignments_new (
                    user_id, shift_date, shift_period, updated_at
                )
                SELECT user_id, shift_date,
                    CASE shift_period
                        WHEN 'Morning (07:00 - 15:00)'
                            THEN 'Morning (08:00 - 17:00)'
                        WHEN 'Afternoon (15:00 - 23:00)'
                            THEN 'Afternoon (15:00 - 00:00)'
                        WHEN 'Night (23:00 - 07:00)'
                            THEN 'Night (00:00 - 09:00)'
                        ELSE shift_period
                    END,
                    updated_at
                FROM staff_shift_assignments
                """
            )
            connection.execute("DROP TABLE staff_shift_assignments")
            connection.execute(
                """
                ALTER TABLE staff_shift_assignments_new
                RENAME TO staff_shift_assignments
                """
            )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS password_reset_requests (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                user_id INTEGER REFERENCES users(id) ON DELETE SET NULL,
                requested_username TEXT NOT NULL,
                created_at TEXT NOT NULL,
                resolved_at TEXT
            )
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS app_settings (
                setting_key TEXT PRIMARY KEY,
                setting_value TEXT NOT NULL
            )
            """
        )
        connection.execute(
            """
            INSERT OR IGNORE INTO app_settings (setting_key, setting_value)
            VALUES ('total_inventory', '70')
            """
        )
        connection.execute(
            """
            CREATE TABLE IF NOT EXISTS staff_roster (
                id INTEGER PRIMARY KEY AUTOINCREMENT,
                name TEXT NOT NULL COLLATE NOCASE UNIQUE,
                hours TEXT NOT NULL,
                is_active INTEGER NOT NULL DEFAULT 1
                    CHECK (is_active IN (0, 1))
            )
            """
        )
        connection.executemany(
            """
            INSERT OR IGNORE INTO staff_roster (name, hours)
            VALUES (?, ?)
            """,
            [
                ("Jonayed", "08:00 - 17:00"),
                ("Azizul", "15:00 - 00:00"),
                ("Wahaj", "12:00 - 21:00"),
                ("Hanseef", "00:00 - 09:00"),
                ("Supervisor Hania", "08:00 - 17:00"),
                ("Manager Mehbuba", "08:00 - 17:00"),
            ],
        )


init_db()


def _daily_csv(report_date: str) -> str:
    headers = [
        "S.No",
        "Shift Date",
        "Shift",
        "Issued Date/Time",
        "Check-out Date",
        "Issuing Staff",
        "Room/Access",
        "Guest/Holder",
        "Qty Issued",
        "Qty Returned",
        "Missing",
        "Missing Qty",
        "Returned Date/Time",
        "Key Received By",
        "Remarks",
        "Carried Forward",
        "Original Shift Date",
        "Category",
    ]
    with _database() as connection:
        rows = connection.execute(
            f"""
            SELECT {LOG_COLUMNS} FROM key_logs WHERE shift_date = ?
            UNION ALL
            SELECT {LOG_COLUMNS} FROM key_logs_archive WHERE shift_date = ?
            ORDER BY shift_period, id
            """,
            (report_date, report_date),
        ).fetchall()

    output = io.StringIO(newline="")
    writer = csv.writer(output, lineterminator="\r\n")
    writer.writerow(headers)
    for index, row in enumerate(rows, start=1):
        writer.writerow(
            [
                index,
                row["shift_date"],
                row["shift_period"],
                row["issued_date"],
                row["check_out_date"],
                row["staff_name"],
                row["room_no"],
                row["guest_or_holder_name"],
                row["qty_issue"],
                row["qty_return"],
                bool(row["is_missing"]),
                row["missing_qty"],
                row["returned_time"],
                row["received_by"],
                row["remarks"],
                bool(row["is_carried_forward"]),
                row["original_shift_date"] or "",
                row["category"],
            ]
        )
    return output.getvalue()


def _generate_due_daily_reports(today: date) -> int:
    yesterday = today - timedelta(days=1)
    with _database() as connection:
        latest = connection.execute(
            "SELECT MAX(report_date) AS report_date FROM daily_reports"
        ).fetchone()["report_date"]

    if latest is None:
        report_dates = [yesterday]
    else:
        latest_date = date.fromisoformat(latest)
        report_dates = []
        next_date = latest_date + timedelta(days=1)
        while next_date <= yesterday:
            report_dates.append(next_date)
            next_date += timedelta(days=1)

    generated = 0
    for report_day in report_dates:
        report_date = report_day.isoformat()
        content = _daily_csv(report_date)
        with _database() as connection:
            cursor = connection.execute(
                """
                INSERT OR IGNORE INTO daily_reports
                    (report_date, generated_at, csv_content)
                VALUES (?, ?, ?)
                """,
                (report_date, _doha_now().isoformat(), content),
            )
            generated += cursor.rowcount
    return generated


def _run_weekly_archive(today: date) -> int:
    week_key = today.strftime("%G-W%V")
    archive_cutoff = (today - timedelta(days=ARCHIVE_AFTER_DAYS)).isoformat()
    retention_cutoff = (today - timedelta(days=RETENTION_DAYS)).isoformat()
    with _database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        previous_week = connection.execute(
            "SELECT state_value FROM maintenance_state "
            "WHERE state_key = 'last_archive_week'"
        ).fetchone()
        if previous_week is not None and previous_week["state_value"] == week_key:
            return 0

        candidates = connection.execute(
            f"""
            SELECT source.*
            FROM key_logs AS source
            WHERE source.shift_date != ''
              AND source.shift_date < ?
              AND (
                    source.status IN ('RETURNED', 'MISSING', 'LOST')
                    OR EXISTS (
                        SELECT 1 FROM key_logs AS child
                        WHERE child.carried_from_id = CAST(source.id AS TEXT)
                    )
              )
            ORDER BY source.id
            """,
            (archive_cutoff,),
        ).fetchall()
        archived_at = _doha_now().isoformat()
        archive_placeholder_count = len(LOG_COLUMNS.split(", ")) + 1
        for row in candidates:
            connection.execute(
                f"""
                INSERT OR IGNORE INTO key_logs_archive
                    ({LOG_COLUMNS}, archived_at)
                VALUES ({', '.join('?' for _ in range(archive_placeholder_count))})
                """,
                tuple(row[column] for column in LOG_COLUMNS.split(", "))
                + (archived_at,),
            )
        archived_ids = [row["id"] for row in candidates]
        if archived_ids:
            connection.executemany(
                "DELETE FROM key_logs WHERE id = ?",
                [(log_id,) for log_id in archived_ids],
            )

        connection.execute(
            "DELETE FROM key_logs_archive WHERE shift_date != '' AND shift_date < ?",
            (retention_cutoff,),
        )
        connection.execute(
            "DELETE FROM daily_reports WHERE report_date < ?", (retention_cutoff,)
        )
        connection.execute(
            "DELETE FROM key_log_audit WHERE created_at < ?", (retention_cutoff,)
        )
        connection.execute(
            """
            INSERT INTO maintenance_state (state_key, state_value)
            VALUES ('last_archive_week', ?)
            ON CONFLICT(state_key) DO UPDATE SET state_value = excluded.state_value
            """,
            (week_key,),
        )
    return len(candidates)


def _run_scheduled_maintenance(now: Optional[datetime] = None) -> None:
    current_time = now.astimezone(DOHA_TIMEZONE) if now else _doha_now()
    _mark_overdue_logs_as_missing(current_time)
    _generate_due_daily_reports(current_time.date())
    _run_weekly_archive(current_time.date())


async def _maintenance_loop() -> None:
    while True:
        try:
            await asyncio.to_thread(_run_scheduled_maintenance)
        except Exception:
            logger.exception("Scheduled report and archive maintenance failed")
        await asyncio.sleep(MAINTENANCE_INTERVAL_SECONDS)


class AdminLoginRequest(BaseModel):
    pin: str = Field(min_length=1, max_length=128)


class AuthCredentials(BaseModel):
    username: str = Field(min_length=1, max_length=64)
    password: str = Field(min_length=1, max_length=128)


class SignUpRequest(AuthCredentials):
    display_name: str = Field(min_length=1, max_length=100)


class PasswordResetRequest(BaseModel):
    username: str = Field(min_length=1, max_length=64)


class AdminPasswordReset(BaseModel):
    password: str = Field(min_length=8, max_length=128)


class OwnPasswordChange(BaseModel):
    current_password: str = Field(min_length=1, max_length=128)
    new_password: str = Field(min_length=8, max_length=128)


class InventoryLimitUpdate(BaseModel):
    total_inventory: int = Field(ge=0, le=1_000_000)


class KeyLogItem(BaseModel):
    issued_date: str
    check_out_date: Optional[str] = Field(default=None, pattern=r"^\d{4}-\d{2}-\d{2}$")
    staff_name: str
    room_no: str
    qty_issue: int = Field(ge=1)
    qty_return: int = Field(default=0, ge=0)
    status: Literal["PENDING", "RETURNED", "MISSING", "LOST"] = "PENDING"
    returned_time: Optional[str] = ""
    received_by: Optional[str] = ""
    remarks: Optional[str] = ""
    guest_or_holder_name: str = ""
    shift_date: str = ""
    shift_period: str = ""
    category: str = "Guest Key Card"
    is_missing: bool = False
    missing_qty: int = Field(default=0, ge=0)
    is_carried_forward: bool = False
    original_shift_date: Optional[str] = None
    carried_from_id: Optional[str] = None


class UpdateLogItem(BaseModel):
    qty_return: int = Field(ge=0)
    status: Literal["PENDING", "RETURNED", "MISSING", "LOST"]
    returned_time: str
    received_by: str
    remarks: Optional[str] = ""
    is_missing: bool = False
    missing_qty: int = Field(default=0, ge=0)


class StaffLogCorrection(BaseModel):
    staff_name: str = Field(min_length=1, max_length=100)
    room_no: str = Field(min_length=1, max_length=100)
    guest_or_holder_name: str = Field(default="", max_length=200)
    qty_issue: int = Field(ge=1)
    remarks: str = Field(default="", max_length=2000)


class CarryForwardRequest(BaseModel):
    shift_date: str = Field(pattern=r"^\d{4}-\d{2}-\d{2}$")
    shift_period: str = Field(min_length=1, max_length=64)
    issued_date: str = Field(min_length=1, max_length=64)
    staff_name: str = Field(min_length=1, max_length=100)


class StaffRosterCreate(BaseModel):
    name: str = Field(min_length=1, max_length=100)
    hours: str = Field(min_length=1, max_length=64)


class StaffRosterUpdate(StaffRosterCreate):
    is_active: bool


class StaffShiftAssignment(BaseModel):
    shift_date: str = Field(pattern=r"^\d{4}-\d{2}-\d{2}$")
    shift_period: str = Field(min_length=1, max_length=64)


class AdminUserUpdate(BaseModel):
    role: Literal["reception", "admin"]
    is_active: bool


_SHIFT_PERIOD_ALIASES = {
    "morning": "Morning (08:00 - 17:00)",
    "morning (08:00 - 17:00)": "Morning (08:00 - 17:00)",
    "morning (07:00 - 15:00)": "Morning (08:00 - 17:00)",
    "afternoon": "Afternoon (15:00 - 00:00)",
    "afternoon (15:00 - 00:00)": "Afternoon (15:00 - 00:00)",
    "afternoon (15:00 - 23:00)": "Afternoon (15:00 - 00:00)",
    "swing": "Swing/Evening (18:00 - 03:00)",
    "swing/evening": "Swing/Evening (18:00 - 03:00)",
    "swing/evening (18:00 - 03:00)": "Swing/Evening (18:00 - 03:00)",
    "night": "Night (00:00 - 09:00)",
    "night (00:00 - 09:00)": "Night (00:00 - 09:00)",
    "night (23:00 - 07:00)": "Night (00:00 - 09:00)",
}


def _normalize_shift_period(value: str) -> str:
    normalized = _SHIFT_PERIOD_ALIASES.get(value.strip().casefold())
    if normalized is None:
        raise HTTPException(status_code=422, detail="Invalid shift period")
    return normalized


def _shift_key(value: str) -> str:
    canonical = _SHIFT_PERIOD_ALIASES.get(value.strip().casefold(), value.strip())
    return canonical.split(" ", 1)[0]


def _admin_pin() -> Optional[str]:
    return os.getenv("RAMADA_ADMIN_PIN") or os.getenv("ADMIN_PIN")


def _utc_now() -> datetime:
    return datetime.now(timezone.utc).replace(microsecond=0)


def _utc_iso(value: datetime) -> str:
    return value.isoformat().replace("+00:00", "Z")


def _hash_password(password: str, salt: Optional[bytes] = None) -> str:
    salt = salt or secrets.token_bytes(16)
    derived = hashlib.pbkdf2_hmac(
        "sha256", password.encode("utf-8"), salt, PASSWORD_HASH_ITERATIONS
    )
    return (
        f"pbkdf2_sha256${PASSWORD_HASH_ITERATIONS}$"
        f"{salt.hex()}${derived.hex()}"
    )


def _verify_password(password: str, stored_hash: str) -> bool:
    try:
        algorithm, iterations_text, salt_hex, expected_hash = stored_hash.split("$")
        if algorithm != "pbkdf2_sha256":
            return False
        derived = hashlib.pbkdf2_hmac(
            "sha256",
            password.encode("utf-8"),
            bytes.fromhex(salt_hex),
            int(iterations_text),
        )
        return hmac.compare_digest(derived.hex(), expected_hash)
    except (ValueError, TypeError):
        return False


def _public_user(user: sqlite3.Row | dict) -> dict:
    return {
        "id": user["id"],
        "username": user["username"],
        "display_name": user["display_name"],
        "role": user["role"],
    }


def _create_auth_session(user: sqlite3.Row | dict) -> dict:
    token = secrets.token_urlsafe(48)
    now = _utc_now()
    expires_at = now + timedelta(days=AUTH_SESSION_TTL_DAYS)
    with _database() as connection:
        connection.execute(
            """
            INSERT INTO auth_sessions (token_hash, user_id, created_at, expires_at)
            VALUES (?, ?, ?, ?)
            """,
            (
                hashlib.sha256(token.encode("ascii")).hexdigest(),
                user["id"],
                _utc_iso(now),
                _utc_iso(expires_at),
            ),
        )
    return {
        "access_token": token,
        "token_type": "bearer",
        "expires_at": _utc_iso(expires_at),
        "user": _public_user(user),
    }


def _user_for_token(token: str) -> Optional[dict]:
    token_hash = hashlib.sha256(token.encode("utf-8")).hexdigest()
    with _database() as connection:
        user = connection.execute(
            """
            SELECT users.id, users.username, users.display_name, users.role
            FROM auth_sessions
            JOIN users ON users.id = auth_sessions.user_id
            WHERE auth_sessions.token_hash = ?
              AND auth_sessions.revoked_at IS NULL
              AND auth_sessions.expires_at > ?
              AND users.is_active = 1
            """,
            (token_hash, _utc_iso(_utc_now())),
        ).fetchone()
    return dict(user) if user is not None else None


def _request_user(authorization: Optional[str]) -> dict:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Authentication required")
    token = authorization.removeprefix("Bearer ").strip()
    user = _user_for_token(token)
    if user is None:
        raise HTTPException(status_code=401, detail="Session expired; sign in again")
    return user


def _current_reception_shift(connection, user: dict) -> tuple[str, str]:
    now = _doha_now()
    shift_date = now.date().isoformat()
    assignment = connection.execute(
        """
        SELECT shift_period FROM staff_shift_assignments
        WHERE user_id = ? AND shift_date = ?
        """,
        (user["id"], shift_date),
    ).fetchone()
    if assignment is not None:
        return shift_date, _normalize_shift_period(assignment["shift_period"])

    if now.hour < 9:
        shift_period = "Night (00:00 - 09:00)"
    elif now.hour < 15:
        shift_period = "Morning (08:00 - 17:00)"
    elif now.hour < 18:
        shift_period = "Afternoon (15:00 - 00:00)"
    else:
        shift_period = "Swing/Evening (18:00 - 03:00)"
    return shift_date, shift_period


def _require_reception_shift(
    connection,
    user: dict,
    shift_date: str,
    shift_period: str,
) -> None:
    if user.get("role") != "reception":
        return
    expected_date, expected_period = _current_reception_shift(connection, user)
    if (
        shift_date != expected_date
        or _normalize_shift_period(shift_period) != expected_period
    ):
        raise HTTPException(
            status_code=403,
            detail="Reception access is limited to your current shift",
        )


def _record_log_audit(
    connection: sqlite3.Connection | _PostgresConnection,
    *,
    log_id: int,
    actor: dict,
    action: str,
    before: dict,
    after: Optional[dict],
) -> None:
    connection.execute(
        """
        INSERT INTO key_log_audit (
            log_id, actor_id, actor_username, actor_role, action,
            before_json, after_json, created_at
        )
        VALUES (?, ?, ?, ?, ?, ?, ?, ?)
        """,
        (
            log_id,
            actor["id"],
            actor["username"],
            actor["role"],
            action,
            json.dumps(before, ensure_ascii=False, sort_keys=True),
            json.dumps(after, ensure_ascii=False, sort_keys=True)
            if after is not None
            else None,
            _utc_iso(_utc_now()),
        ),
    )


def _auth_rate_key(request: Request, username: str) -> str:
    client_ip = request.client.host if request.client else "unknown"
    return f"{client_ip}:{username.lower()}"


def _auth_rate_limited(request: Request, username: str) -> bool:
    key = _auth_rate_key(request, username)
    now = time.monotonic()
    attempts = [
        attempt
        for attempt in auth_login_attempts.get(key, [])
        if now - attempt < ADMIN_LOGIN_WINDOW_SECONDS
    ]
    auth_login_attempts[key] = attempts
    return len(attempts) >= ADMIN_LOGIN_MAX_ATTEMPTS


def _record_auth_failure(request: Request, username: str) -> None:
    key = _auth_rate_key(request, username)
    auth_login_attempts.setdefault(key, []).append(time.monotonic())


def _seed_admin_account() -> None:
    password = os.getenv("RAMADA_ADMIN_PASSWORD") or _admin_pin()
    if not password:
        return
    username = (
        os.getenv("RAMADA_ADMIN_USERNAME", "admin").strip().lower() or "admin"
    )
    if not re.fullmatch(r"[a-z0-9._-]{3,64}", username):
        raise RuntimeError("RAMADA_ADMIN_USERNAME must be 3-64 valid username characters")
    now = _utc_iso(_utc_now())
    with _database() as connection:
        account = connection.execute(
            "SELECT id FROM users WHERE username = ? COLLATE NOCASE", (username,)
        ).fetchone()
        if account is None:
            connection.execute(
                """
                INSERT INTO users
                    (username, display_name, password_hash, role, created_at)
                VALUES (?, 'Ramada Administrator', ?, 'admin', ?)
                """,
                (username, _hash_password(password), now),
            )
        else:
            connection.execute(
                """
                UPDATE users
                SET display_name = 'Ramada Administrator',
                    password_hash = ?, role = 'admin', is_active = 1
                WHERE id = ?
                """,
                (_hash_password(password), account["id"]),
            )


def _require_admin(authorization: Optional[str]) -> Optional[dict]:
    if not authorization or not authorization.startswith("Bearer "):
        raise HTTPException(status_code=401, detail="Admin authentication required")
    token = authorization.removeprefix("Bearer ").strip()
    user = _user_for_token(token)
    if user is not None:
        if user["role"] != "admin":
            raise HTTPException(status_code=403, detail="Admin role required")
        return user
    expires_at = admin_tokens.get(token)
    if expires_at is None or expires_at <= time.monotonic():
        admin_tokens.pop(token, None)
        raise HTTPException(status_code=401, detail="Admin session expired")
    return None


def _normalize_admin_item(item: KeyLogItem) -> KeyLogItem:
    values = item.model_dump()
    is_missing = item.is_missing or item.status in {"MISSING", "LOST"}
    if item.qty_return > item.qty_issue:
        raise HTTPException(
            status_code=422, detail="Returned quantity cannot exceed issued quantity"
        )
    missing_qty = item.missing_qty
    if is_missing:
        if item.qty_return == item.qty_issue:
            raise HTTPException(
                status_code=422,
                detail="A fully returned entry cannot also be missing",
            )
        missing_qty = missing_qty or item.qty_issue - item.qty_return
        if missing_qty > item.qty_issue - item.qty_return:
            raise HTTPException(
                status_code=422,
                detail="Missing quantity cannot exceed unreturned quantity",
            )
    else:
        missing_qty = 0
        if item.status == "RETURNED" and item.qty_return != item.qty_issue:
            raise HTTPException(
                status_code=422,
                detail="A returned entry must have all issued keys returned",
            )
        if item.status == "PENDING" and item.qty_return == item.qty_issue:
            raise HTTPException(
                status_code=422,
                detail="A fully returned entry cannot remain pending",
            )
    values["is_missing"] = is_missing
    values["missing_qty"] = missing_qty
    values["status"] = "MISSING" if is_missing else item.status
    return KeyLogItem(**values)


_seed_admin_account()


@app.post("/auth/signup", status_code=201)
def sign_up(item: SignUpRequest):
    username = item.username.strip().lower()
    display_name = item.display_name.strip()
    if not re.fullmatch(r"[a-z0-9._-]{3,64}", username):
        raise HTTPException(
            status_code=422,
            detail="Username must be 3-64 letters, numbers, dots, underscores or hyphens",
        )
    if len(display_name) < 2:
        raise HTTPException(status_code=422, detail="Enter your full display name")
    if len(item.password) < 8:
        raise HTTPException(
            status_code=422, detail="Password must be at least 8 characters"
        )
    try:
        with _database() as connection:
            connection.execute(
                """
                INSERT INTO users
                    (username, display_name, password_hash, role, created_at)
                VALUES (?, ?, ?, 'reception', ?)
                """,
                (username, display_name, _hash_password(item.password), _utc_iso(_utc_now())),
            )
            user = connection.execute(
                "SELECT * FROM users WHERE username = ?", (username,)
            ).fetchone()
    except (sqlite3.IntegrityError, psycopg.IntegrityError) as error:
        raise HTTPException(status_code=409, detail="Username is already registered") from error
    return _create_auth_session(user)


@app.post("/auth/login")
def sign_in(item: AuthCredentials, request: Request):
    username = item.username.strip().lower()
    if _auth_rate_limited(request, username):
        raise HTTPException(
            status_code=429,
            detail="Too many sign-in attempts; try again in 15 minutes",
        )
    with _database() as connection:
        user = connection.execute(
            "SELECT * FROM users WHERE username = ? COLLATE NOCASE AND is_active = 1",
            (username,),
        ).fetchone()
    if user is None or not _verify_password(item.password, user["password_hash"]):
        _record_auth_failure(request, username)
        raise HTTPException(status_code=401, detail="Incorrect username or password")
    auth_login_attempts.pop(_auth_rate_key(request, username), None)
    return _create_auth_session(user)


@app.get("/auth/me")
def get_current_user(authorization: Optional[str] = Header(default=None)):
    user = _request_user(authorization)
    return {
        "id": user["id"],
        "username": user["username"],
        "display_name": user["display_name"],
        "role": user["role"],
    }


@app.put("/auth/me/password")
def change_own_password(
    item: OwnPasswordChange,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    with _database() as connection:
        account = connection.execute(
            "SELECT password_hash FROM users WHERE id = ? AND is_active = 1",
            (user["id"],),
        ).fetchone()
        if account is None or not _verify_password(
            item.current_password, account["password_hash"]
        ):
            raise HTTPException(status_code=400, detail="Current password is incorrect")
        connection.execute(
            "UPDATE users SET password_hash = ? WHERE id = ?",
            (_hash_password(item.new_password), user["id"]),
        )
    return {"message": "Password changed successfully"}


@app.post("/auth/logout")
def sign_out(authorization: Optional[str] = Header(default=None)):
    _request_user(authorization)
    token = authorization.removeprefix("Bearer ").strip()
    with _database() as connection:
        connection.execute(
            "UPDATE auth_sessions SET revoked_at = ? WHERE token_hash = ?",
            (
                _utc_iso(_utc_now()),
                hashlib.sha256(token.encode("utf-8")).hexdigest(),
            ),
        )
    return {"message": "Signed out"}


@app.post("/auth/forgot-password")
def forgot_password(item: PasswordResetRequest):
    username = item.username.strip().lower()
    with _database() as connection:
        user = connection.execute(
            "SELECT id FROM users WHERE username = ? COLLATE NOCASE", (username,)
        ).fetchone()
        if user is not None:
            connection.execute(
                """
                INSERT INTO password_reset_requests
                    (user_id, requested_username, created_at)
                VALUES (?, ?, ?)
                """,
                (user["id"], username, _utc_iso(_utc_now())),
            )
    return {
        "message": "If that account exists, a password reset request has been sent to an administrator."
    }


@app.get("/auth/admin/password-reset-requests")
def list_password_reset_requests(
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        rows = connection.execute(
            """
            SELECT id, user_id, requested_username, created_at
            FROM password_reset_requests
            WHERE resolved_at IS NULL
            ORDER BY id ASC
            """
        ).fetchall()
    return [dict(row) for row in rows]


@app.put("/auth/admin/users/{user_id}/password")
def admin_reset_user_password(
    user_id: int,
    item: AdminPasswordReset,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        cursor = connection.execute(
            "UPDATE users SET password_hash = ? WHERE id = ? AND role = 'reception'",
            (_hash_password(item.password), user_id),
        )
        if cursor.rowcount == 0:
            raise HTTPException(status_code=404, detail="Reception user not found")
        connection.execute(
            """
            UPDATE password_reset_requests
            SET resolved_at = ?
            WHERE user_id = ? AND resolved_at IS NULL
            """,
            (_utc_iso(_utc_now()), user_id),
        )
        connection.execute(
            """
            UPDATE auth_sessions SET revoked_at = ?
            WHERE user_id = ? AND revoked_at IS NULL
            """,
            (_utc_iso(_utc_now()), user_id),
        )
    return {"message": "Password reset successfully"}


@app.get("/admin/users")
def get_admin_users(authorization: Optional[str] = Header(default=None)):
    _require_admin(authorization)
    with _database() as connection:
        rows = connection.execute(
            """
            SELECT id, username, display_name, role, created_at, is_active
            FROM users
            ORDER BY lower(display_name), lower(username)
            """
        ).fetchall()
    return [
        {**dict(row), "is_active": bool(row["is_active"])}
        for row in rows
    ]


@app.put("/admin/users/{user_id}")
def update_admin_user(
    user_id: int,
    item: AdminUserUpdate,
    authorization: Optional[str] = Header(default=None),
):
    actor = _require_admin(authorization)
    if actor is not None and actor["id"] == user_id:
        if item.role != "admin" or not item.is_active:
            raise HTTPException(
                status_code=409,
                detail="You cannot demote or deactivate your own account",
            )

    with _database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        target = connection.execute(
            "SELECT id, role, is_active FROM users WHERE id = ?", (user_id,)
        ).fetchone()
        if target is None:
            raise HTTPException(status_code=404, detail="User not found")
        if (
            target["role"] == "admin"
            and target["is_active"]
            and (item.role != "admin" or not item.is_active)
        ):
            active_admins = connection.execute(
                """
                SELECT COUNT(*) AS count FROM users
                WHERE role = 'admin' AND is_active = 1
                """
            ).fetchone()["count"]
            if active_admins <= 1:
                raise HTTPException(
                    status_code=409,
                    detail="At least one active admin account must remain",
                )
        connection.execute(
            "UPDATE users SET role = ?, is_active = ? WHERE id = ?",
            (item.role, item.is_active, user_id),
        )
        if target["role"] != item.role or not item.is_active:
            connection.execute(
                """
                UPDATE auth_sessions SET revoked_at = ?
                WHERE user_id = ? AND revoked_at IS NULL
                """,
                (_utc_iso(_utc_now()), user_id),
            )
        row = connection.execute(
            """
            SELECT id, username, display_name, role, created_at, is_active
            FROM users WHERE id = ?
            """,
            (user_id,),
        ).fetchone()
    return {**dict(row), "is_active": bool(row["is_active"])}


@app.get("/inventory")
def get_inventory(authorization: Optional[str] = Header(default=None)):
    _request_user(authorization)
    with _database() as connection:
        setting = connection.execute(
            "SELECT setting_value FROM app_settings WHERE setting_key = ?",
            ("total_inventory",),
        ).fetchone()
    if setting is None:
        raise HTTPException(status_code=500, detail="Inventory setting is unavailable")
    return {"total_inventory": int(setting["setting_value"])}


def _minimum_inventory_in_use(
    connection: sqlite3.Connection | _PostgresConnection,
) -> int:
    rows = connection.execute(
        """
        SELECT id, qty_issue, qty_return, carried_from_id FROM key_logs
        UNION ALL
        SELECT id, qty_issue, qty_return, carried_from_id FROM key_logs_archive
        """
    ).fetchall()
    carried_entry_ids = {
        str(row["carried_from_id"])
        for row in rows
        if row["carried_from_id"] is not None
    }
    return sum(
        max(0, int(row["qty_issue"] or 0) - int(row["qty_return"] or 0))
        for row in rows
        if str(row["id"]) not in carried_entry_ids
    )


@app.put("/admin/inventory")
def update_inventory(
    item: InventoryLimitUpdate,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        minimum_inventory = _minimum_inventory_in_use(connection)
        if item.total_inventory < minimum_inventory:
            raise HTTPException(
                status_code=422,
                detail=(
                    "Total key stock cannot be lower than "
                    f"{minimum_inventory} keys currently checked out"
                ),
            )
        connection.execute(
            """
            UPDATE app_settings
            SET setting_value = ?
            WHERE setting_key = 'total_inventory'
            """,
            (str(item.total_inventory),),
        )
    return {"total_inventory": item.total_inventory}


@app.post("/admin/login")
def admin_login(item: AdminLoginRequest, request: Request):
    configured_pin = _admin_pin()
    if configured_pin is None:
        raise HTTPException(
            status_code=503, detail="Admin access is not configured on the server"
        )
    client_ip = request.client.host if request.client else "unknown"
    now = time.monotonic()
    attempts = [
        attempt
        for attempt in admin_login_attempts.get(client_ip, [])
        if now - attempt < ADMIN_LOGIN_WINDOW_SECONDS
    ]
    if len(attempts) >= ADMIN_LOGIN_MAX_ATTEMPTS:
        admin_login_attempts[client_ip] = attempts
        raise HTTPException(
            status_code=429,
            detail="Too many failed admin login attempts; try again in 15 minutes",
        )
    if not hmac.compare_digest(item.pin, configured_pin):
        attempts.append(now)
        admin_login_attempts[client_ip] = attempts
        raise HTTPException(status_code=401, detail="Invalid admin PIN")

    admin_login_attempts.pop(client_ip, None)
    token = secrets.token_urlsafe(32)
    admin_tokens[token] = time.monotonic() + ADMIN_TOKEN_TTL_SECONDS
    return {"access_token": token, "token_type": "bearer"}


@app.post("/admin/logout")
def admin_logout(authorization: Optional[str] = Header(default=None)):
    _require_admin(authorization)
    token = authorization.removeprefix("Bearer ").strip()
    admin_tokens.pop(token, None)
    return {"message": "Admin session ended"}


@app.get("/logs")
def get_logs(authorization: Optional[str] = Header(default=None)):
    user = _request_user(authorization)
    _mark_overdue_logs_as_missing()
    with _database() as connection:
        if user["role"] == "admin":
            rows = connection.execute(
                f"""
                SELECT {LOG_COLUMNS} FROM key_logs
                UNION ALL
                SELECT {LOG_COLUMNS} FROM key_logs_archive
                ORDER BY id DESC
                """
            ).fetchall()
        else:
            shift_date, shift_period = _current_reception_shift(connection, user)
            rows = connection.execute(
                f"""
                SELECT {LOG_COLUMNS} FROM key_logs
                WHERE shift_date = ? AND shift_period = ?
                ORDER BY id DESC
                """,
                (shift_date, shift_period),
            ).fetchall()
        return [dict(row) for row in rows]


@app.get("/reports/daily/latest")
def get_latest_daily_report(
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        row = connection.execute(
            """
            SELECT report_date, generated_at, csv_content
            FROM daily_reports
            ORDER BY report_date DESC
            LIMIT 1
            """
        ).fetchone()
    if row is None:
        return {"report": None}
    return {"report": dict(row)}


def _staff_roster_item(row: sqlite3.Row | dict) -> dict:
    return {
        "id": int(row["id"]),
        "name": row["name"],
        "hours": row["hours"],
        "is_active": bool(row["is_active"]),
    }


@app.get("/staff-roster")
def get_staff_roster(
    include_inactive: bool = False,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    if include_inactive and user["role"] != "admin":
        raise HTTPException(status_code=403, detail="Admin role required")
    with _database() as connection:
        rows = connection.execute(
            """
            SELECT id, name, hours, is_active
            FROM staff_roster
            """
        ).fetchall()
    members = [_staff_roster_item(row) for row in rows]
    visible_members = [
        member for member in members if include_inactive or member["is_active"]
    ]
    return sorted(visible_members, key=lambda member: member["name"].casefold())


@app.get("/staff/shift-assignment")
def get_staff_shift_assignment(
    shift_date: str,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    try:
        date.fromisoformat(shift_date)
    except ValueError as error:
        raise HTTPException(status_code=422, detail="Invalid shift date") from error
    if (
        user["role"] == "reception"
        and shift_date != _doha_now().date().isoformat()
    ):
        raise HTTPException(
            status_code=403,
            detail="Reception can only access the current shift assignment",
        )
    with _database() as connection:
        row = connection.execute(
            """
            SELECT shift_period FROM staff_shift_assignments
            WHERE user_id = ? AND shift_date = ?
            """,
            (user["id"], shift_date),
        ).fetchone()
    return {
        "shift_date": shift_date,
        "shift_period": row["shift_period"] if row is not None else None,
    }


@app.put("/staff/shift-assignment")
def set_staff_shift_assignment(
    item: StaffShiftAssignment,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    try:
        date.fromisoformat(item.shift_date)
    except ValueError as error:
        raise HTTPException(status_code=422, detail="Invalid shift date") from error
    if (
        user["role"] == "reception"
        and item.shift_date != _doha_now().date().isoformat()
    ):
        raise HTTPException(
            status_code=403,
            detail="Reception can only update the current shift assignment",
        )
    shift_period = _normalize_shift_period(item.shift_period)
    with _database() as connection:
        connection.execute(
            """
            INSERT INTO staff_shift_assignments (
                user_id, shift_date, shift_period, updated_at
            )
            VALUES (?, ?, ?, ?)
            ON CONFLICT(user_id, shift_date) DO UPDATE SET
                shift_period = excluded.shift_period,
                updated_at = excluded.updated_at
            """,
            (user["id"], item.shift_date, shift_period, _utc_iso(_utc_now())),
        )
    return {
        "shift_date": item.shift_date,
        "shift_period": shift_period,
    }


@app.get("/admin/staff-shift-assignments")
def get_admin_staff_shift_assignments(
    shift_date: str,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    try:
        date.fromisoformat(shift_date)
    except ValueError as error:
        raise HTTPException(status_code=422, detail="Invalid shift date") from error
    with _database() as connection:
        rows = connection.execute(
            """
            SELECT users.id AS user_id, users.username, users.display_name,
                   staff_shift_assignments.shift_date,
                   staff_shift_assignments.shift_period,
                   staff_shift_assignments.updated_at
            FROM users
            LEFT JOIN staff_shift_assignments
              ON staff_shift_assignments.user_id = users.id
             AND staff_shift_assignments.shift_date = ?
            WHERE users.role = 'reception' AND users.is_active = 1
            ORDER BY lower(users.display_name), lower(users.username)
            """,
            (shift_date,),
        ).fetchall()
    return [
        {
            **dict(row),
            "shift_date": shift_date,
        }
        for row in rows
    ]


@app.put("/admin/staff-shift-assignments/{user_id}")
def set_admin_staff_shift_assignment(
    user_id: int,
    item: StaffShiftAssignment,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    try:
        date.fromisoformat(item.shift_date)
    except ValueError as error:
        raise HTTPException(status_code=422, detail="Invalid shift date") from error
    shift_period = _normalize_shift_period(item.shift_period)
    with _database() as connection:
        user = connection.execute(
            """
            SELECT id FROM users
            WHERE id = ? AND role = 'reception' AND is_active = 1
            """,
            (user_id,),
        ).fetchone()
        if user is None:
            raise HTTPException(status_code=404, detail="Active Reception user not found")
        connection.execute(
            """
            INSERT INTO staff_shift_assignments (
                user_id, shift_date, shift_period, updated_at
            )
            VALUES (?, ?, ?, ?)
            ON CONFLICT(user_id, shift_date) DO UPDATE SET
                shift_period = excluded.shift_period,
                updated_at = excluded.updated_at
            """,
            (user_id, item.shift_date, shift_period, _utc_iso(_utc_now())),
        )
    return {
        "user_id": user_id,
        "shift_date": item.shift_date,
        "shift_period": shift_period,
    }


@app.post("/admin/staff-roster", status_code=201)
def add_staff_roster_member(
    item: StaffRosterCreate,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    name = item.name.strip()
    hours = item.hours.strip()
    if not name or not hours:
        raise HTTPException(status_code=422, detail="Name and shift hours are required")
    try:
        with _database() as connection:
            cursor = connection.execute(
                "INSERT INTO staff_roster (name, hours) VALUES (?, ?) RETURNING id",
                (name, hours),
            )
            row = connection.execute(
                "SELECT id, name, hours, is_active FROM staff_roster WHERE id = ?",
                (cursor.fetchone()["id"],),
            ).fetchone()
    except (sqlite3.IntegrityError, psycopg.IntegrityError) as error:
        raise HTTPException(
            status_code=409, detail="A staff member with that name already exists"
        ) from error
    return _staff_roster_item(row)


@app.put("/admin/staff-roster/{staff_id}")
def update_staff_roster_member(
    staff_id: int,
    item: StaffRosterUpdate,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    name = item.name.strip()
    hours = item.hours.strip()
    if not name or not hours:
        raise HTTPException(status_code=422, detail="Name and shift hours are required")
    try:
        with _database() as connection:
            cursor = connection.execute(
                """
                UPDATE staff_roster
                SET name = ?, hours = ?, is_active = ?
                WHERE id = ?
                """,
                (name, hours, item.is_active, staff_id),
            )
            if cursor.rowcount == 0:
                raise HTTPException(status_code=404, detail="Staff member not found")
            row = connection.execute(
                "SELECT id, name, hours, is_active FROM staff_roster WHERE id = ?",
                (staff_id,),
            ).fetchone()
    except (sqlite3.IntegrityError, psycopg.IntegrityError) as error:
        raise HTTPException(
            status_code=409, detail="A staff member with that name already exists"
        ) from error
    return _staff_roster_item(row)


@app.delete("/admin/staff-roster/{staff_id}")
def delete_staff_roster_member(
    staff_id: int,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        cursor = connection.execute(
            "DELETE FROM staff_roster WHERE id = ?", (staff_id,)
        )
        if cursor.rowcount == 0:
            raise HTTPException(status_code=404, detail="Staff member not found")
    return {"message": "Staff member removed"}


@app.post("/logs/carry-forward")
def carry_forward_logs(
    item: CarryForwardRequest,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    try:
        datetime.strptime(item.shift_date, "%Y-%m-%d")
    except ValueError as error:
        raise HTTPException(status_code=422, detail="Invalid shift date") from error
    if not item.staff_name.strip():
        raise HTTPException(status_code=422, detail="Staff name is required")
    shift_period = _normalize_shift_period(item.shift_period)

    with _database() as connection:
        _require_reception_shift(
            connection, user, item.shift_date, shift_period
        )
    _mark_overdue_logs_as_missing()
    shift_order = {
        "Morning": {"Night"},
        "Afternoon": {"Morning", "Night"},
        "Swing/Evening": {"Morning", "Afternoon", "Night"},
        "Night": {"Morning", "Afternoon", "Swing/Evening"},
    }
    target_shift = _shift_key(shift_period)
    with _database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        possible_sources = connection.execute(
            """
            SELECT source.*
            FROM key_logs AS source
            WHERE source.qty_issue > source.qty_return
              AND source.is_missing = 0
              AND source.status = 'PENDING'
              AND source.shift_date <= ?
              AND NOT EXISTS (
                    SELECT 1
                    FROM key_logs AS child
                    WHERE child.carried_from_id = CAST(source.id AS TEXT)
              )
            ORDER BY source.id
            """,
            (item.shift_date,),
        ).fetchall()
        candidates = [
            source
            for source in possible_sources
            if source["shift_date"] < item.shift_date
            or _shift_key(source["shift_period"])
            in shift_order[target_shift]
        ]

        for source in candidates:
            remaining = int(source["qty_issue"]) - int(source["qty_return"])
            connection.execute(
                """
                INSERT INTO key_logs (
                    issued_date, check_out_date, staff_name, room_no,
                    qty_issue, qty_return,
                    status, returned_time, received_by, remarks,
                    guest_or_holder_name, shift_date, shift_period, category,
                    is_missing, missing_qty, is_carried_forward,
                    original_shift_date, carried_from_id
                )
                VALUES (?, ?, ?, ?, ?, 0, 'PENDING', '', '', ?, ?, ?, ?, ?, 0, 0, 1, ?, ?)
                """,
                (
                    source["issued_date"],
                    source["check_out_date"],
                    item.staff_name.strip(),
                    source["room_no"],
                    remaining,
                    f"Carried forward from {source['shift_period']}: "
                    f"{source['remarks'] or ''}".rstrip(),
                    source["guest_or_holder_name"],
                    item.shift_date,
                    shift_period,
                    source["category"],
                    source["original_shift_date"] or source["shift_date"],
                    str(source["id"]),
                ),
            )

    return {"carried_count": len(candidates)}


@app.post("/logs")
def add_log(
    item: KeyLogItem,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    if item.check_out_date:
        try:
            date.fromisoformat(item.check_out_date)
        except ValueError as error:
            raise HTTPException(
                status_code=422, detail="Invalid check-out date"
            ) from error
    if item.qty_return > item.qty_issue:
        raise HTTPException(
            status_code=422, detail="Returned quantity cannot exceed issued quantity"
        )
    if item.is_carried_forward or item.carried_from_id is not None:
        raise HTTPException(
            status_code=403,
            detail="Carry-forward records are created automatically by the server",
        )
    if item.status != "PENDING" or item.is_missing or item.missing_qty > 0:
        raise HTTPException(
            status_code=403,
            detail="New issuance records must start as pending; use admin edit for corrections",
        )
    with _database() as connection:
        _require_reception_shift(
            connection, user, item.shift_date, item.shift_period
        )
    columns = (
        "issued_date, check_out_date, staff_name, room_no, qty_issue, qty_return, "
        "status, "
        "returned_time, received_by, remarks, guest_or_holder_name, shift_date, "
        "shift_period, category, is_missing, missing_qty, is_carried_forward, "
        "original_shift_date, carried_from_id"
    )
    values = item.model_dump()
    with _database() as connection:
        cursor = connection.execute(
            f"INSERT INTO key_logs ({columns}) VALUES "
            "(?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING id",
            (
                values["issued_date"],
                values["check_out_date"],
                values["staff_name"],
                values["room_no"],
                values["qty_issue"],
                values["qty_return"],
                values["status"],
                values["returned_time"],
                values["received_by"],
                values["remarks"],
                values["guest_or_holder_name"],
                values["shift_date"],
                values["shift_period"],
                values["category"],
                values["is_missing"],
                values["missing_qty"],
                values["is_carried_forward"],
                values["original_shift_date"],
                values["carried_from_id"],
            ),
        )
        log_id = cursor.fetchone()["id"]
    return {"id": log_id, **values}


@app.put("/logs/{log_id}")
def update_log(
    log_id: int,
    item: UpdateLogItem,
    authorization: Optional[str] = Header(default=None),
):
    user = _request_user(authorization)
    if item.is_missing or item.status in {"MISSING", "LOST"}:
        raise HTTPException(
            status_code=403,
            detail="Marking a key missing requires an authenticated admin edit",
        )
    with _database() as connection:
        existing = connection.execute(
            """
            SELECT qty_issue, qty_return, shift_date, shift_period
            FROM key_logs WHERE id = ?
            """,
            (log_id,),
        ).fetchone()
        table = "key_logs"
        if existing is None and user["role"] == "admin":
            existing = connection.execute(
                """
                SELECT qty_issue, qty_return, shift_date, shift_period
                FROM key_logs_archive WHERE id = ?
                """,
                (log_id,),
            ).fetchone()
            table = "key_logs_archive"
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
        _require_reception_shift(
            connection,
            user,
            existing["shift_date"],
            existing["shift_period"],
        )
        if item.qty_return < existing["qty_return"]:
            raise HTTPException(
                status_code=422, detail="Returned quantity cannot be decreased"
            )
        if item.qty_return > existing["qty_issue"]:
            raise HTTPException(
                status_code=422,
                detail="Returned quantity cannot exceed issued quantity",
            )
        if item.status == "RETURNED" and item.qty_return != existing["qty_issue"]:
            raise HTTPException(
                status_code=422,
                detail="A returned entry must have all issued keys returned",
            )
        status = "RETURNED" if item.qty_return == existing["qty_issue"] else "PENDING"
        cursor = connection.execute(
            f"""
            UPDATE {table}
            SET qty_return = ?, status = ?, returned_time = ?, received_by = ?,
                remarks = ?, is_missing = 0, missing_qty = 0
            WHERE id = ?
            """,
            (
                item.qty_return,
                status,
                item.returned_time,
                item.received_by,
                item.remarks,
                log_id,
            ),
        )
        if cursor.rowcount == 0:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
    return {"message": f"Log {log_id} updated successfully!"}


@app.put("/logs/{log_id}/correction")
def staff_correct_log(
    log_id: int,
    item: StaffLogCorrection,
    authorization: Optional[str] = Header(default=None),
):
    actor = _request_user(authorization)
    if not item.staff_name.strip() or not item.room_no.strip():
        raise HTTPException(
            status_code=422, detail="Staff name and room/access are required"
        )
    with _database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        table = "key_logs"
        existing = connection.execute(
            "SELECT * FROM key_logs WHERE id = ?", (log_id,)
        ).fetchone()
        if existing is None and actor["role"] == "admin":
            table = "key_logs_archive"
            existing = connection.execute(
                "SELECT * FROM key_logs_archive WHERE id = ?", (log_id,)
            ).fetchone()
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
        _require_reception_shift(
            connection,
            actor,
            existing["shift_date"],
            existing["shift_period"],
        )
        before = dict(existing)
        if existing["is_carried_forward"] or existing["carried_from_id"] is not None:
            raise HTTPException(
                status_code=409,
                detail="Automatically carried-forward entries cannot be corrected",
            )
        child = connection.execute(
            """
            SELECT 1 FROM key_logs WHERE carried_from_id = ?
            UNION ALL
            SELECT 1 FROM key_logs_archive WHERE carried_from_id = ?
            LIMIT 1
            """,
            (str(log_id), str(log_id)),
        ).fetchone()
        if child is not None:
            raise HTTPException(
                status_code=409,
                detail="An entry with shift carry-forward history cannot be corrected",
            )
        if item.qty_issue < existing["qty_return"]:
            raise HTTPException(
                status_code=422,
                detail="Issued quantity cannot be lower than the quantity already returned",
            )
        inventory_setting = connection.execute(
            "SELECT setting_value FROM app_settings WHERE setting_key = 'total_inventory'"
        ).fetchone()
        if inventory_setting is None:
            raise HTTPException(status_code=500, detail="Inventory setting is unavailable")
        current_outstanding = max(
            0, int(existing["qty_issue"]) - int(existing["qty_return"])
        )
        corrected_outstanding = item.qty_issue - int(existing["qty_return"])
        minimum_inventory = _minimum_inventory_in_use(connection)
        if (
            minimum_inventory - current_outstanding + corrected_outstanding
            > int(inventory_setting["setting_value"])
        ):
            raise HTTPException(
                status_code=422,
                detail="Correction would exceed the available key inventory",
            )

        status = "RETURNED" if item.qty_issue == existing["qty_return"] else "PENDING"
        connection.execute(
            f"""
            UPDATE {table}
            SET staff_name = ?, room_no = ?, guest_or_holder_name = ?,
                qty_issue = ?, status = ?, remarks = ?, is_missing = 0,
                missing_qty = 0
            WHERE id = ?
            """,
            (
                item.staff_name.strip(),
                item.room_no.strip(),
                item.guest_or_holder_name.strip(),
                item.qty_issue,
                status,
                item.remarks.strip(),
                log_id,
            ),
        )
        after = dict(
            connection.execute(
                f"SELECT * FROM {table} WHERE id = ?", (log_id,)
            ).fetchone()
        )
        _record_log_audit(
            connection,
            log_id=log_id,
            actor=actor,
            action="CORRECT",
            before=before,
            after=after,
        )
    return {"message": f"Log {log_id} corrected successfully"}


@app.delete("/logs/{log_id}")
def staff_delete_log(
    log_id: int,
    authorization: Optional[str] = Header(default=None),
):
    actor = _request_user(authorization)
    with _database() as connection:
        connection.execute("BEGIN IMMEDIATE")
        table = "key_logs"
        existing = connection.execute(
            "SELECT * FROM key_logs WHERE id = ?", (log_id,)
        ).fetchone()
        if existing is None and actor["role"] == "admin":
            table = "key_logs_archive"
            existing = connection.execute(
                "SELECT * FROM key_logs_archive WHERE id = ?", (log_id,)
            ).fetchone()
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
        _require_reception_shift(
            connection,
            actor,
            existing["shift_date"],
            existing["shift_period"],
        )
        before = dict(existing)
        if existing["is_carried_forward"] or existing["carried_from_id"] is not None:
            raise HTTPException(
                status_code=409,
                detail="Automatically carried-forward entries cannot be deleted",
            )
        child = connection.execute(
            """
            SELECT 1 FROM key_logs WHERE carried_from_id = ?
            UNION ALL
            SELECT 1 FROM key_logs_archive WHERE carried_from_id = ?
            LIMIT 1
            """,
            (str(log_id), str(log_id)),
        ).fetchone()
        if child is not None:
            raise HTTPException(
                status_code=409,
                detail="An entry with shift carry-forward history cannot be deleted",
            )
        connection.execute(f"DELETE FROM {table} WHERE id = ?", (log_id,))
        _record_log_audit(
            connection,
            log_id=log_id,
            actor=actor,
            action="DELETE",
            before=before,
            after=None,
        )
    return {"message": f"Log {log_id} deleted and recorded in the audit log"}


@app.put("/admin/logs/{log_id}")
def admin_update_log(
    log_id: int,
    item: KeyLogItem,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    check_out_was_provided = "check_out_date" in item.model_fields_set
    if item.check_out_date:
        try:
            date.fromisoformat(item.check_out_date)
        except ValueError as error:
            raise HTTPException(
                status_code=422, detail="Invalid check-out date"
            ) from error
    item = _normalize_admin_item(item)
    values = item.model_dump()
    with _database() as connection:
        table = "key_logs"
        existing = connection.execute(
            "SELECT check_out_date FROM key_logs WHERE id = ?", (log_id,)
        ).fetchone()
        if existing is None:
            table = "key_logs_archive"
            existing = connection.execute(
                "SELECT check_out_date FROM key_logs_archive WHERE id = ?",
                (log_id,),
            ).fetchone()
        if existing is None:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
        if not check_out_was_provided:
            values["check_out_date"] = existing["check_out_date"]
        cursor = connection.execute(
            f"""
            UPDATE {table}
            SET issued_date = ?, check_out_date = ?, staff_name = ?, room_no = ?,
                qty_issue = ?,
                qty_return = ?, status = ?, returned_time = ?, received_by = ?,
                remarks = ?, guest_or_holder_name = ?, shift_date = ?,
                shift_period = ?, category = ?, is_missing = ?, missing_qty = ?,
                is_carried_forward = ?, original_shift_date = ?, carried_from_id = ?
            WHERE id = ?
            """,
            (
                values["issued_date"],
                values["check_out_date"],
                values["staff_name"],
                values["room_no"],
                values["qty_issue"],
                values["qty_return"],
                values["status"],
                values["returned_time"],
                values["received_by"],
                values["remarks"],
                values["guest_or_holder_name"],
                values["shift_date"],
                values["shift_period"],
                values["category"],
                values["is_missing"],
                values["missing_qty"],
                values["is_carried_forward"],
                values["original_shift_date"],
                values["carried_from_id"],
                log_id,
            ),
        )
    return {"message": f"Admin updated entry {log_id} successfully!"}


@app.delete("/admin/logs/{log_id}")
def delete_log(log_id: int, authorization: Optional[str] = Header(default=None)):
    _require_admin(authorization)
    with _database() as connection:
        cursor = connection.execute("DELETE FROM key_logs WHERE id = ?", (log_id,))
        if cursor.rowcount == 0:
            cursor = connection.execute(
                "DELETE FROM key_logs_archive WHERE id = ?", (log_id,)
            )
        if cursor.rowcount == 0:
            raise HTTPException(status_code=404, detail=f"Log {log_id} not found")
    return {"message": f"Admin deleted entry {log_id} successfully!"}


@app.get("/admin/log-audit")
def get_log_audit(
    log_id: Optional[int] = None,
    authorization: Optional[str] = Header(default=None),
):
    _require_admin(authorization)
    with _database() as connection:
        if log_id is None:
            rows = connection.execute(
                "SELECT * FROM key_log_audit ORDER BY id DESC LIMIT 500"
            ).fetchall()
        else:
            rows = connection.execute(
                """
                SELECT * FROM key_log_audit
                WHERE log_id = ?
                ORDER BY id DESC
                """,
                (log_id,),
            ).fetchall()
    return [dict(row) for row in rows]


@app.api_route(
    "/{frontend_path:path}",
    methods=["GET", "HEAD"],
    include_in_schema=False,
)
async def serve_frontend(frontend_path: str, request: Request):
    if any(
        frontend_path == prefix or frontend_path.startswith(f"{prefix}/")
        for prefix in API_PATH_PREFIXES
    ):
        raise HTTPException(status_code=404, detail="Not Found")

    build_dir = WEB_BUILD_DIR.resolve()
    index_file = build_dir / "index.html"
    if not index_file.is_file():
        raise HTTPException(status_code=404, detail="Frontend build not found")

    try:
        requested_file = (build_dir / frontend_path).resolve()
        requested_file.relative_to(build_dir)
    except ValueError:
        raise HTTPException(status_code=404, detail="Not Found") from None

    if requested_file.is_file():
        return FileResponse(requested_file)

    if Path(frontend_path).suffix or "text/html" not in request.headers.get(
        "accept", ""
    ):
        raise HTTPException(status_code=404, detail="Not Found")

    return FileResponse(index_file)
