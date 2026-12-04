# Ramada Hotel Key Log

Flutter browser app for front-desk key issuance, returns, shift handover, and
inventory tracking. Navigate between a dashboard with inventory and staff
performance, focused key operations with searchable issuance and return actions,
and reports with historical activity and shift automation data. The deep-slate
dark theme uses subtle card borders and Ramada burgundy and gold accents. The
dashboard compares all-time issued key totals by staff in an interactive
hoverable donut chart.

## Run in Chrome or Edge

Start the FastAPI backend before running the app. From the repository root:

```sh
python3 -m venv hotel_backend/.venv
. hotel_backend/.venv/bin/activate
pip install -r hotel_backend/requirements.txt
python3 -m uvicorn hotel_backend.main:app --reload --port 8000
```

Without `DATABASE_URL`, the local SQLite database is created as
`hotel_backend/hotel_keys.db` when the backend starts from `hotel_backend/`.

In another terminal, run these commands from `flutter_hotel_log/`:

```sh
flutter pub get
flutter run -d chrome
```

The app and API are served from `https://keylog-9eaq.onrender.com`. To use a
different backend address (for example, a local development server), pass
`--dart-define=API_BASE_URL=http://localhost:8000` to `flutter run`.
The backend must allow browser requests from the Flutter app origin.

## Accounts and admin access

Set the administrator account credentials on the backend before its first
start. Use a unique password in any shared or production deployment:

```sh
export RAMADA_ADMIN_USERNAME='admin'
export RAMADA_ADMIN_PASSWORD='replace-with-a-strong-unique-password'
```

The backend provisions this Admin account in the configured database. `RAMADA_ADMIN_PIN` (or
`ADMIN_PIN`) remains a legacy password fallback only when
`RAMADA_ADMIN_PASSWORD` is not set; do not use the example PIN on a production
deployment. New accounts created from the app are always Reception / Front Desk
accounts; users cannot select or promote themselves to Admin.

To promote an existing account, run this username-targeted statement in the
Supabase SQL Editor and confirm it returns exactly the intended account:

```sql
UPDATE public.users
SET role = 'admin'
WHERE lower(username) = lower('existing_username')
RETURNING id, username, role, is_active;
```

The database permits only `reception` and `admin` roles. Sign out and back in
(or refresh the app) after the change so the frontend reloads the account's
current role. Do not expose this operation through public signup.

Successful sign-ins create random bearer sessions that persist in the configured database and
expire after 30 days. The browser stores the token locally, validates it with
the backend when the app starts, and revokes it on logout. Passwords are stored
as salted PBKDF2 hashes, and sign-in attempts are rate-limited. Forgot-password
requests do not disclose whether an account exists; an Admin reviews requests
and can set a new Reception password from the dashboard. Use HTTPS and restrict
network access to the backend for production deployments.

For Microsoft Edge, replace `chrome` with `edge` if Flutter lists Edge as an
available device. Web platform files are already checked into `web/`; if they
are removed, regenerate them with:

```sh
flutter create . --platforms web
```

`--web-renderer html` is not a supported Flutter 3.47 command-line option.
Flutter selects its supported web renderer automatically.

## Verify and build

```sh
flutter test
flutter analyze
flutter build web --release
```

The release build is written to `build/web/`.
The backend serves this build at its root by default, including the Flutter
entry page for path-based browser navigation. Build the web app before starting
FastAPI and deploy `flutter_hotel_log/build/web/` alongside the backend, or set
`FLUTTER_WEB_BUILD_DIR` to the deployed build directory. Existing API routes
take precedence over the HTML fallback.
Backend carry-forward and persistence tests can be run with
`cd hotel_backend && .venv/bin/python -m unittest -v test_main.py`.

## Browser storage and backups

Issuance records are loaded from and saved to the FastAPI `/logs` endpoints,
which persist them in Postgres when `DATABASE_URL` is configured and SQLite in
local development. Returns use `PUT /logs/{id}`. Staff corrections
and deletions use authenticated, audited `/logs/{id}/correction` and
`DELETE /logs/{id}` endpoints; full log edits remain Admin-only.
At sign-in and at each shift/day boundary, the backend automatically creates
an idempotent carry-forward record for every still-unreturned, non-missing key.
Issuances can include an expected guest check-out date. Unreturned keys without
a check-out date are marked missing after 24 hours; when a check-out date is
provided, they remain active through that date and become eligible for missing
status after it. Carry-forward records preserve the original issue time and
check-out date so shift changes cannot reset the overdue clock. Original shift
records remain unchanged, so date-wise and shift-wise history is retained in
the database while the active shift dashboard shows its own carried inventory.
Local development stores SQLite at `hotel_backend/hotel_keys.db` unless
`HOTEL_KEYS_DB` points elsewhere. The shared inventory count is stored in the
backend database; authenticated staff can view it, but only Admin accounts can
change it, and the backend prevents setting it below the number of keys still
checked out. The dashboard refreshes the shared inventory every five seconds so
stock changes made by an Admin appear in reception accounts without a page
reload.
Issue and return dialogs load staff from the backend roster. Admins can add,
edit, deactivate, reactivate, or remove members from Manage Staff Roster;
inactive members are excluded from issue and return dropdowns, while historical
logs remain unchanged. The last selected duty name is retained in browser
`localStorage` as a convenience. CSV, JSON, or text backups are available from
the Export / Share dialog.

For shared roster persistence across deployments and devices, configure the
backend's `DATABASE_URL` with the Supabase Postgres connection string and run
[`supabase_schema.sql`](../supabase_schema.sql) in the Supabase SQL editor. The
Flutter clients continue to read and manage the roster through authenticated
API endpoints, and no Supabase service-role key is needed.
The Flutter app does not connect directly to Supabase, so its project URL and
publishable/anon key are not used; do not add them as Flutter defines. The
backend's `DATABASE_URL` is a separate private Postgres connection string and
must remain in Render's environment settings.
Authenticated front-desk staff can correct issue details or delete log entries.
The backend records before/after snapshots with the authenticated actor in
`key_log_audit`; administrators can review these records through
`GET /admin/log-audit`. Carry-forward rows and sources with dependent shift
history remain protected. Staff corrections cannot change returned quantities
or mark keys missing/lost. Staff may select Morning, Afternoon, or Night from
the dashboard; each user's assignment is saved by the backend for the current
date and restored on sign-in and at the automatic shift boundary. Staff can
view the active roster, while adding, editing, and removing roster members
remains Admin-only.

## Scheduled reports and log retention

The FastAPI process checks its maintenance schedule every minute using Doha
local time. It stores one CSV report for the previous calendar day in Postgres
when configured (SQLite locally),
including all shifts and archived records. Report creation is idempotent and
catches up the missed dates after a short service outage. Authenticated clients
retrieve the latest report from `GET /reports/daily/latest`. A `404` from an older
backend without this optional
route is treated as “no report available.” The app does not download reports
automatically; users can explicitly download the latest CSV from Reports &
Analytics. Reports generated during an outage remain available for download
when a user next opens the app.

Once weekly, completed logs older than seven days are moved from the active
`key_logs` table to `key_logs_archive`. Active, unreturned keys continue to
carry forward; records that have passed their overdue threshold are instead
marked missing. Both active and archived logs remain visible through `/logs`;
archived logs and daily report snapshots older than the retention window are
purged. Audit records are also purged when their creation time is older than
that window. The default is 30 days; set `KEY_LOG_RETENTION_DAYS` on the
backend service to a positive number of days (maximum 36500) to customize it.
Active, unreturned logs are not removed. Scheduled maintenance failures are
logged and retried without failing API requests.

**Configure Postgres for durable Render persistence.** Set `DATABASE_URL` on
the FastAPI service to the Supabase Postgres connection string and run
[`supabase_schema.sql`](../supabase_schema.sql) in the Supabase SQL editor
before deploying. The backend also applies the idempotent schema at startup.
With `DATABASE_URL` set, Render does not need a persistent disk and ignores
`HOTEL_KEYS_DB`. Without `DATABASE_URL`, local development uses SQLite; on
Render, a persistent disk and `HOTEL_KEYS_DB=/var/data/hotel_keys.db` remain
required as a legacy fallback. Keep database credentials in Render's
environment settings, never in Flutter or source control.

Existing SQLite data is not copied automatically when switching storage.
Export and import any records you need to retain before pointing a deployment
at a new Postgres database.

On Render, set `DATABASE_URL` to the Supabase Postgres connection string and
`RAMADA_ADMIN_PASSWORD` to a strong, unique password. `RAMADA_ADMIN_USERNAME`
is optional and defaults to `admin`. `RAMADA_ADMIN_PIN` and `ADMIN_PIN` are
legacy-only admin-login alternatives; neither a persistent disk nor
`SUPABASE_SERVICE_ROLE_KEY` is needed for the Postgres configuration.

To verify durable persistence, create a uniquely named test issuance in the
deployed app, note its log ID, restart or redeploy the Render service, sign in
again, and confirm the same log remains in the dashboard and `/logs`. You can
also verify it in Supabase SQL Editor with
`SELECT id, room_no, remarks FROM public.key_logs WHERE id = <log_id>;`.

Inventory metrics are calculated per selected date and shift, with outstanding
handover and missing keys counted separately so that
`Total Keys = Remaining in FD + Handover Issued + Missing Keys`.
Missing Keys counts only the still-unreturned quantity marked missing/lost in
the backend log, either manually or by the overdue engine. Ordinary `PENDING`
entries remain active before their 24-hour deadline and, for guest stays, until
the scheduled check-out date has passed. Partial returns and partial missing
quantities are reconciled separately, and the dashboard recalculates the cards
from the fetched log data.

The app starts with the records currently in the backend; an empty database
shows an empty log rather than local demonstration records.
