# Claude Code Kickoff Prompt
## FanCode — Live Content Cost Management Tool
### Paste this entire prompt into Claude Code to begin the build

---

```
You are building a production-ready internal Finance tool for FanCode called the
"Live Content Cost Management Tool". Build it as a Streamlit (Python) web application
with a PostgreSQL database, packaged in Docker Compose for on-premise deployment.
All code must be committed to a single GitHub repository.

Read every requirement carefully before writing any code. Do not skip or simplify
any module — this is a live financial sub-ledger used for monthly SAP reporting.

---

## TECH STACK

- Frontend + Backend: Streamlit (Python 3.11)
- Database: PostgreSQL 16
- ORM: SQLAlchemy (with Alembic for migrations)
- Excel I/O: openpyxl (for both upload parsing and report generation)
- Auth: Google OAuth 2.0 via Authlib + email whitelist (no passwords anywhere)
- Packaging: Docker Compose (app + postgres as two services)
- Python packages: pandas, openpyxl, sqlalchemy, alembic, psycopg2-binary,
  authlib, httpx, python-dotenv, itsdangerous

---

## ACCESS MODEL

Single role: Finance. All users have full access to all screens and actions.
No role restrictions. Admin screen for user management (add/remove/deactivate emails).
15 users maximum. On-premise deployment.

---

## AUTHENTICATION — GOOGLE OAUTH + EMAIL WHITELIST

No passwords. No username/password form. Login flow:

1. User lands on login page → sees only "Sign in with Google" button
2. Google OAuth redirects user to Google login (uses their existing FanCode Google account)
3. After Google confirms identity, app receives the user's verified email address
4. App checks: is this email in the `users` table AND is_active = TRUE?
   - YES → session created, user enters the tool
   - NO  → show error: "Access denied. Your email is not authorised.
            Contact your Finance admin to request access."
5. No token storage beyond Streamlit session state. Session expires on browser close.

Implementation:

- Use Authlib's OAuth2Session for Google OAuth flow
- Store OAuth client credentials (GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET) in .env file
- GOOGLE_REDIRECT_URI = http://[server-ip]:8501/oauth/callback (configured in .env)
- Session managed via Streamlit st.session_state + itsdangerous TimestampSigner
  for tamper-proof session tokens (expire after 8 hours)
- On every page load: verify session token. If invalid/expired → redirect to login.

Required .env variables for auth:
  GOOGLE_CLIENT_ID=your-client-id
  GOOGLE_CLIENT_SECRET=your-client-secret
  GOOGLE_REDIRECT_URI=http://your-server-ip:8501/oauth/callback
  SESSION_SECRET_KEY=random-secret-string

Google Cloud Console setup (IT does this once — document in README):
  1. Go to console.cloud.google.com → APIs & Services → Credentials
  2. Create OAuth 2.0 Client ID (Web Application)
  3. Add Authorised redirect URI: http://[server-ip]:8501/oauth/callback
  4. Copy Client ID and Secret into .env file

Admin — User Management screen:
- Shows table of allowed emails with name and is_active status
- "Add Email" form: enter name + email → inserts into users table
- "Deactivate" toggle → sets is_active = FALSE (user loses access immediately)
- No password fields anywhere in the UI
- All user additions/removals written to audit_log

---

## DATABASE SCHEMA

Use the exact schema defined in `schema.sql` (provided in this repo).
Run it via Alembic migrations — do not use raw SQL execution at app start.
The schema includes these tables:
  users, currencies, vendors, contract_categories, contracts, events,
  fx_rates, monthly_actuals, sap_invoices, invoice_allocations,
  monthly_snapshots, audit_log

Critical constraints from schema:
- audit_log is append-only. Never UPDATE or DELETE from it.
- monthly_actuals and monthly_snapshots have is_locked flag.
  Once locked, the DB trigger (fn_lock_guard) blocks any edits.
- All period fields are stored as DATE = first day of month (YYYY-MM-01).
- local_amount in monthly_actuals is a GENERATED column (matches_played × cost_per_game).
- invoice_allocations.sequence_order = allocation order (1 = oldest event month first).

---

## SCREENS TO BUILD

### 1. Login Page
- Email + password authentication
- Show FanCode logo + tool name
- Redirect to Dashboard on success

### 2. Dashboard — Movement Schedule (Main Screen)
Filters (top bar):
- Period selector (month/year dropdown — default: current open month)
- Vendor dropdown (multi-select, default: All)
- Contract Category dropdown (default: All)
- Balance Type filter: All / Provision / Prepaid
- Currency view toggle: Local + INR / INR Only

Display: Grouped table at Vendor → Category → Event level showing:
  | Event Name | Matches | Opening Local | Opening INR | Opening Type |
  | Actual Local | Actual INR | Invoice Local | Invoice INR |
  | Closing Local | Closing INR | Closing Type |

Colour coding in table:
- PROVISION rows: orange text/highlight
- PREPAID rows: green text/highlight
- NIL rows: grey

Summary KPI cards above table:
- Total Provision (Closing INR)
- Total Prepaid (Closing INR)
- Monthly Actual Cost (INR)
- SAP Invoices Booked (INR)
- FX Rate for period (USD→INR)

Actions (top right):
- "Export Excel" button → downloads Movement Schedule as formatted .xlsx
- "Lock Month" button → triggers month-end lock flow (with confirmation dialog)

IMPORTANT: Free Tour events (is_free = TRUE) must be EXCLUDED from this report
and from all financial calculations. They are tracked in the database only for
BI volume purposes.

### 3. Contract Master Upload (Opening Setup)
Two sub-tabs:

Tab A — Bulk Upload (Excel):
- Download template button → generates template .xlsx with columns:
  Vendor Name | Vendor Code (SAP) | Contract Category | Total Games |
  Start Date (DD-MM-YYYY) | End Date (DD-MM-YYYY) | Cost Per Game |
  Contract Currency (USD/EUR/AUD/BDT/INR)
- Upload Excel → validate → preview table → confirm import
- On confirm: create vendors (if new), contract_categories, contracts records
- Write to audit_log on every insert

Tab B — Manual Entry:
- Form: Vendor, Category, Total Games, Dates, Cost Per Game, Currency
- Save button

### 4. Opening Balance Upload (Critical — Run Once at Go-Live: 1 April 2026)
Purpose: Seeds the system with existing Prepaid/Provision balances before
the tool goes live. This becomes the Opening Balance for April 2026.

- Download template button → generates template .xlsx with columns:
  Vendor Code (SAP) | Contract Category | Tour ID | Event Name |
  Event Month (MM-YYYY) | Local Currency | Opening Local Amount |
  Opening INR Amount | Balance Type (PROVISION / PREPAID)

- Upload Excel → validate (check vendor codes exist, currencies valid, 
  balance type is PROVISION or PREPAID only) → preview → confirm

- On confirm: create events records (if new) + insert into monthly_snapshots
  for period = 2026-04-01 with:
    opening_balance_local = uploaded value
    opening_balance_inr   = uploaded value
    opening_type          = uploaded balance type
    monthly_actual_local  = 0
    monthly_actual_inr    = 0
    utilisation_local     = 0
    utilisation_inr       = 0
    closing_balance_local = opening value (no actuals yet)
    closing_balance_inr   = opening value
    closing_type          = same as opening type
    is_locked             = FALSE

- Show warning: "This upload seeds April 2026 Opening Balances. Only run once.
  If re-uploaded, existing April opening balances will be overwritten."
- Require typed confirmation: user must type "CONFIRM APRIL 2026" to proceed
- Write full before/after to audit_log

### 5. Ops Upload — Matches Played
- Download template button → .xlsx with columns:
  Tour ID | Event Name | Event Month (MM-YYYY) | Matches Played
- Upload Excel → validate → preview → confirm import
- System auto-looks up Tour ID → event in events table
- If Tour ID not mapped: flag rows in red with "UNMAPPED — Go to Tour ID Mapper"
- On confirm: insert/update monthly_actuals for matching events + period
- If FX rate already exists for period: auto-calculate inr_amount
- Write to audit_log

### 6. Tour ID Mapper
- Table showing all uploaded Tour IDs that are not yet mapped to a contract
- Dropdown per row: select Contract → Contract Category
- "Mark as Free Tour" toggle per row (sets is_free = TRUE on event)
- Save Mapping button
- Write to audit_log

### 7. SAP Import
- Download SAP template → .xlsx with columns:
  Vendor Name | Vendor Code | Narration/Event Name | Invoice Number |
  Invoice Date | Period (MM-YYYY) | Local Currency | Local Amount | INR Amount
- Upload Excel → parse → auto-match Vendor Code to vendors table
- Show preview: matched rows (green) + unmatched rows (red, require manual category selection)
- Finance selects Contract Category for each matched/unmatched invoice
- "Import & Run Netting" button → triggers Netting Engine (see below)
- Show netting results summary before final confirm
- Write to audit_log

### 8. Netting Engine (backend function — not a screen)
Called automatically after SAP Import confirm. Logic must be exact:

```python
def run_netting(invoice_id, db_session):
    invoice = get_invoice(invoice_id)
    category_id = invoice.category_id
    period = invoice.period
    
    # Get all unpaid provisions for this category, oldest event_month first
    provisions = db_session.query(MonthlySnapshot).filter(
        MonthlySnapshot.category_id == category_id,
        MonthlySnapshot.closing_type == 'provision',
        MonthlySnapshot.closing_balance_local > 0,
        MonthlySnapshot.is_locked == False
    ).order_by(MonthlySnapshot.event_month.asc()).all()
    
    remaining_invoice = invoice.local_amount
    
    for provision in provisions:
        if remaining_invoice <= 0:
            break
        
        if remaining_invoice >= provision.closing_balance_local:
            # Invoice exceeds this provision — wipe it to 0
            allocated = provision.closing_balance_local
            provision.closing_balance_local = 0
            provision.closing_balance_inr = 0
            provision.closing_type = 'nil'
            allocation_type = 'provision'
        else:
            # Invoice less than provision — reduce it
            allocated = remaining_invoice
            provision.closing_balance_local -= allocated
            provision.closing_balance_inr -= (allocated * fx_rate)
            allocation_type = 'provision'
        
        # Record allocation
        create_invoice_allocation(invoice_id, provision.event_id, 
                                  allocated, allocation_type, sequence_order)
        remaining_invoice -= allocated
    
    # If invoice amount exceeds all provisions — remainder is Prepaid
    if remaining_invoice > 0:
        create_invoice_allocation(invoice_id, None, 
                                  remaining_invoice, 'prepaid', sequence_order)
        # Create/update prepaid balance for this category
        update_prepaid_balance(category_id, period, remaining_invoice)
    
    # Update invoice allocation_status
    invoice.is_allocated = True
    invoice.allocation_status = 'complete'
    db_session.commit()
    
    # Write to audit_log
    log_audit('invoice_allocations', invoice_id, 'netting_complete', ...)
```

### 9. FX Closing Rates
- Table showing all periods and currencies with current rates
- Edit rate inline for any period + currency combination
- Currencies: USD, EUR, AUD, BDT → INR (INR = 1.0 always, not editable)
- On save: auto-recalculate inr_amount for all monthly_actuals in that period
  where is_locked = FALSE
- Write to audit_log on every change (old rate + new rate)

### 10. Month-End Lock
- Show checklist before lock:
  ✓ FX rates entered for all active currencies for this period?
  ✓ All Ops uploads complete (no unmapped Tour IDs)?
  ✓ All SAP invoices imported and allocated?
- If any check fails: show warning, do not block (Finance can override with reason)
- Require Finance to type: "LOCK [MONTH] [YEAR]" (e.g., "LOCK APRIL 2026")
- On confirm:
  1. Set is_locked = TRUE on all monthly_actuals for the period
  2. Finalize all monthly_snapshots for period
  3. Create next period's Opening Balance records:
     closing_balance of current period → opening_balance of next period
  4. Write lock event to audit_log with user + timestamp + period
- After lock: period is read-only everywhere in the UI

### 11. Audit Log Viewer
- Filterable table: by table_name, user, date range, action type
- Shows: Timestamp | User | Table | Record ID | Action | Before | After
- Before/After shown as expandable JSON
- Export to Excel button
- No edit/delete capability on this screen

### 12. Admin — User Management
- List all users with name, email, role, active status
- Add user form (name, email, temporary password)
- Deactivate user toggle
- Reset password option

### 13. Admin — Currency Master
- List currencies with code, name, active status
- Add new currency form (code, name) — extensible without code changes
- Deactivate currency toggle

---

## EXCEL EXPORT — MOVEMENT SCHEDULE

Generate formatted .xlsx using openpyxl with:
- Sheet name: "Movement Schedule — [Month] [Year]"
- Header row: Dark blue background, white bold text
- Vendor group rows: Light blue background, bold
- Category subgroup rows: Light grey, italic
- Event rows: White, normal
- PROVISION cells: Orange font
- PREPAID cells: Green font
- Subtotal rows per vendor: Light blue, bold, border top
- Grand total row: Dark blue, white bold
- Columns: Event Name | Matches | Opening Local | Opening INR | Type |
           Actual Local | Actual INR | Invoice Local | Invoice INR |
           Closing Local | Closing INR | Type
- Number format: #,##0.00 for all currency cells
- Include KPI summary at top: Total Provision INR | Total Prepaid INR |
  Total Actual INR | Total Invoices INR | FX Rates used

---

## DOCKER COMPOSE

```yaml
version: '3.8'
services:
  app:
    build: .
    ports:
      - "8501:8501"
    environment:
      - DATABASE_URL=postgresql://fancode:${DB_PASSWORD}@db:5432/costmgmt
    depends_on:
      db:
        condition: service_healthy
    volumes:
      - ./:/app

  db:
    image: postgres:16-alpine
    environment:
      - POSTGRES_USER=fancode
      - POSTGRES_PASSWORD=${DB_PASSWORD}
      - POSTGRES_DB=costmgmt
    volumes:
      - pgdata:/var/lib/postgresql/data
    healthcheck:
      test: ["CMD-SHELL", "pg_isready -U fancode -d costmgmt"]
      interval: 5s
      timeout: 5s
      retries: 5
    ports:
      - "5432:5432"

volumes:
  pgdata:
```

---

## GITHUB REPO STRUCTURE

```
fancode-cost-tool/
├── docker-compose.yml
├── Dockerfile
├── .env.example
├── requirements.txt
├── README.md                    ← Setup instructions for IT
│
├── alembic/                     ← DB migrations
│   ├── env.py
│   └── versions/
│
├── app/
│   ├── main.py                  ← Streamlit entry point + navigation
│   ├── auth.py                  ← Authentication
│   ├── database.py              ← SQLAlchemy engine + session
│   ├── models.py                ← SQLAlchemy ORM models
│   │
│   ├── pages/
│   │   ├── 01_dashboard.py      ← Movement Schedule
│   │   ├── 02_contract_upload.py
│   │   ├── 03_opening_balance.py
│   │   ├── 04_ops_upload.py
│   │   ├── 05_tour_mapper.py
│   │   ├── 06_sap_import.py
│   │   ├── 07_fx_rates.py
│   │   ├── 08_month_lock.py
│   │   ├── 09_audit_log.py
│   │   └── 10_admin.py
│   │
│   ├── services/
│   │   ├── netting_engine.py    ← Core netting + allocation logic
│   │   ├── excel_parser.py      ← Upload file parsing + validation
│   │   ├── excel_export.py      ← Movement Schedule Excel generation
│   │   ├── snapshot_service.py  ← Month-end lock + snapshot creation
│   │   └── audit_service.py     ← Audit log writer
│   │
│   └── templates/               ← Excel upload templates
│       ├── contract_master_template.xlsx
│       ├── opening_balance_template.xlsx
│       ├── ops_upload_template.xlsx
│       └── sap_import_template.xlsx
│
└── schema.sql                   ← Reference schema (do not run directly)
```

---

## VALIDATION RULES (enforce strictly)

- Contract upload: Vendor Code must be unique. Currency must be in currencies table.
  End Date must be after Start Date. Cost Per Game must be > 0.
- Opening Balance upload: Balance Type must be exactly "PROVISION" or "PREPAID".
  Vendor Code must exist (run contract upload first). INR Amount must be > 0.
  Warn if event_month is after April 2026.
- Ops upload: Matches Played must be integer ≥ 0. Event Month format MM-YYYY.
  Period must not be locked.
- SAP import: Local Amount must be numeric. Currency must be in currencies table.
  Invoice Number must be unique (warn on duplicate, do not block).
- FX Rates: Rate must be > 0. Cannot edit rate for locked period.

---

## AUDIT LOG — WRITE ON EVERY ACTION

Every data change must call audit_service.log() with:
- table_name, record_id, action (INSERT/UPDATE/DELETE)
- old_values (dict), new_values (dict)
- user email, timestamp
- For month lock: include note "Month Lock: [Period]"
- For opening balance upload: include note "Opening Balance Seed: April 2026"

---

## README.md MUST INCLUDE

1. Prerequisites: Docker Desktop installed
2. Google OAuth Setup (one-time by IT):
   a. Go to console.cloud.google.com → APIs & Services → Credentials
   b. Create OAuth 2.0 Client ID (Web Application type)
   c. Add Authorised Redirect URI: http://[your-server-ip]:8501/oauth/callback
   d. Copy Client ID + Client Secret
3. Setup steps:
   a. git clone [repo]
   b. cp .env.example .env
   c. Edit .env: set DB_PASSWORD, GOOGLE_CLIENT_ID, GOOGLE_CLIENT_SECRET,
      GOOGLE_REDIRECT_URI, SESSION_SECRET_KEY
   d. docker-compose up -d
   e. docker-compose exec app alembic upgrade head
   f. Open http://[server-ip]:8501
   g. First login: add your own email via the users table directly in DB,
      then use Admin screen to add remaining team emails
4. First-time setup order:
   Step 1 — Admin: Add users
   Step 2 — Admin: Confirm currencies (USD, EUR, AUD, BDT, INR pre-loaded)
   Step 3 — Contract Master Upload (use provided Excel template)
   Step 4 — Opening Balance Upload (1 April 2026 balances — run ONCE)
   Step 5 — Start monthly operations: Ops Upload → FX Rates → SAP Import → Lock
4. Backup: pg_dump command for PostgreSQL volume
5. Updating the app: git pull && docker-compose up -d --build

---

## BUILD ORDER

Build in this exact sequence:
1. Docker Compose + PostgreSQL setup + health check
2. Alembic migrations from schema.sql
3. SQLAlchemy models (models.py)
4. Authentication (auth.py) — Google OAuth + email whitelist + session management
5. Audit service (audit_service.py) — needed by all other services
6. Contract Master Upload (prerequisite for all other data)
7. Opening Balance Upload (prerequisite for Month 1 movement schedule)
8. Ops Upload + Tour ID Mapper
9. FX Rates screen
10. SAP Import + Netting Engine
11. Movement Schedule Dashboard + Excel Export
12. Month-End Lock
13. Audit Log Viewer
14. Admin screens
15. All Excel templates
16. README.md

After each module: run a quick smoke test before proceeding to the next.
Do not move to the next module if the current one has broken functionality.

---

Begin now. Start with Step 1: Docker Compose setup.
```

---

## How IT Uses This Prompt

1. Install Claude Code: `npm install -g @anthropic-ai/claude-code`
2. Create empty folder: `mkdir fancode-cost-tool && cd fancode-cost-tool`
3. Copy `schema.sql` into this folder (from the files shared by Finance)
4. Run: `claude`
5. Paste the entire prompt above
6. Claude Code builds the app module by module — review each step
7. When complete: `docker-compose up -d` on your server
8. Share `http://[server-ip]:8501` with Finance team

**Estimated build time via Claude Code: 4–6 hours of active session**
