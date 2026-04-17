# FanCode — Live Content Cost Management Tool
## Implementation Strategy
**Version:** 1.0 | April 2026 | Finance — Senior Manager

---

## 1. Tech Stack Decision

| Layer | Technology | Why |
|---|---|---|
| Frontend | Next.js 14 (React) | Single framework, Finance-friendly tables, Excel upload/download |
| Backend | Next.js API Routes (Node.js) | No separate backend process — one repo, one deploy |
| Database | PostgreSQL 16 | Transactional netting, audit triggers, immutable snapshots |
| Excel I/O | ExcelJS (Node) | SAP import + Movement Schedule export |
| Auth | NextAuth.js (Credentials) | Simple email+password, no cloud dependency |
| Packaging | Docker Compose | Single `docker-compose up` on your server |
| Version Control | GitHub (private repo) | All code changes via PRs, no direct server edits |

**Why NOT Retool:** The netting/allocation engine (oldest-event-first logic with Prepaid↔Provision flip) cannot be expressed in Retool's query editor. Would require complex workarounds that become unmaintainable.

---

## 2. GitHub Repository Structure

```
fancode-cost-tool/
├── docker-compose.yml          ← Single command deploy
├── .env.example                ← Environment variables template
├── README.md                   ← Setup instructions for IT
│
├── prisma/
│   ├── schema.prisma           ← DB model definitions
│   └── migrations/             ← DB version history (auto-generated)
│
├── src/
│   ├── app/                    ← Next.js pages
│   │   ├── (auth)/login/       ← Login page
│   │   ├── dashboard/          ← Movement Schedule
│   │   ├── contracts/          ← Partnership: Contract Master
│   │   ├── ops-upload/         ← Ops: Matches Played upload
│   │   ├── sap-import/         ← Finance: SAP ingestion
│   │   ├── fx-rates/           ← Finance: FX Closing Rates
│   │   ├── audit-log/          ← Audit trail viewer
│   │   └── admin/              ← Users, Vendors, Currencies
│   │
│   ├── api/                    ← Backend logic (Next.js API routes)
│   │   ├── contracts/
│   │   ├── events/
│   │   ├── actuals/
│   │   ├── sap/
│   │   │   └── import.ts       ← SAP ingestion + netting trigger
│   │   ├── netting/
│   │   │   └── engine.ts       ← Core netting + allocation logic
│   │   ├── fx/
│   │   ├── snapshots/
│   │   │   └── lock.ts         ← Month-end lock + snapshot creation
│   │   └── reports/
│   │       └── movement.ts     ← Movement Schedule Excel export
│   │
│   ├── lib/
│   │   ├── db.ts               ← Prisma DB client
│   │   ├── auth.ts             ← NextAuth config
│   │   └── audit.ts            ← Audit log helper
│   │
│   └── components/             ← Reusable UI components
│       ├── MovementTable/
│       ├── ExcelUpload/
│       └── LockModal/
│
└── public/
    └── templates/
        └── ops-upload-template.xlsx  ← Ops team download template
```

---

## 3. Core Module Breakdown

### Module A — Netting Engine (`src/api/netting/engine.ts`)
Most critical module. Logic:
```
1. On SAP import: group invoices by Contract Category
2. For each category invoice:
   a. Fetch all unpaid provisions, sorted by event_month ASC (oldest first)
   b. Iterate events: deduct invoice amount until exhausted
   c. If invoice > total provisions: set all provisions to 0, remainder → Prepaid
   d. If invoice < total provisions: reduce oldest event(s) first, remainder stays Provision
3. Write results to invoice_allocations table
4. Update monthly_snapshots closing balances
5. Write to audit_log
```

### Module B — SAP Import (`src/api/sap/import.ts`)
```
1. Accept CSV/Excel file upload
2. Parse rows: vendor_code, narration, currency, local_amount, inr_amount
3. Auto-match vendor_code → vendors table
4. Flag unmatched rows for manual Finance review
5. Finance confirms category mapping
6. Trigger Netting Engine (Module A)
```

### Module C — Monthly Lock (`src/api/snapshots/lock.ts`)
```
1. Finance triggers lock for a period
2. System checks: FX rates exist? All actuals uploaded?
3. Takes snapshot of all event balances → monthly_snapshots
4. Sets is_locked = TRUE on monthly_actuals for that period
5. Closing Balance → becomes Opening Balance for next period
6. Writes lock event to audit_log with Finance user + timestamp
```

### Module D — Excel Export (`src/api/reports/movement.ts`)
```
1. Query monthly_snapshots for selected period + filters
2. Group by Vendor → Category → Event
3. Build ExcelJS workbook with:
   - One sheet per vendor (or all on one sheet, Finance preference)
   - Columns: Event | Opening (Local + INR + Type) | Actual | Utilisation | Closing
   - Totals row per category + grand total
   - Colour coding: Provision = orange, Prepaid = green
4. Stream file to browser as .xlsx download
```

---

## 4. Role-Based Access Control

| Screen / Action | Finance | Partnerships | Admin |
|---|---|---|---|
| View Movement Schedule | ✅ | ✅ | ✅ |
| Export Excel | ✅ | ✅ | ✅ |
| Input FX Closing Rates | ✅ | ❌ | ✅ |
| SAP Import | ✅ | ❌ | ✅ |
| Month-End Lock | ✅ | ❌ | ✅ |
| Contract Master | ❌ | ✅ | ✅ |
| Tour ID Mapper | ❌ | ✅ | ✅ |
| Ops Upload (Matches) | ❌ | ✅ | ✅ |
| Free Tour Toggle | ❌ | ✅ | ✅ |
| Vendor Master | ❌ | ❌ | ✅ |
| User Management | ❌ | ❌ | ✅ |
| Audit Log (view) | ✅ | ❌ | ✅ |
| Currency Master | ❌ | ❌ | ✅ |

---

## 5. Docker Compose Setup

```yaml
# docker-compose.yml
version: '3.8'
services:
  app:
    build: .
    ports:
      - "3000:3000"
    environment:
      - DATABASE_URL=postgresql://fancode:password@db:5432/costmgmt
      - NEXTAUTH_SECRET=your-secret-here
      - NEXTAUTH_URL=http://your-server-ip:3000
    depends_on:
      - db

  db:
    image: postgres:16
    volumes:
      - pgdata:/var/lib/postgresql/data
      - ./prisma/seed.sql:/docker-entrypoint-initdb.d/seed.sql
    environment:
      - POSTGRES_USER=fancode
      - POSTGRES_PASSWORD=password
      - POSTGRES_DB=costmgmt
    ports:
      - "5432:5432"   # Restrict to internal network in production

volumes:
  pgdata:
```

**Deploy command (on your server):**
```bash
git clone https://github.com/fancode/cost-management-tool.git
cd cost-management-tool
cp .env.example .env          # Edit with your settings
docker-compose up -d          # Done — app runs on :3000
```

---

## 6. Adding New Currencies (Future)

No code change needed for new currency support:
1. Admin logs in → Admin → Currency Master → Add New
2. Input: Currency Code (e.g., `GBP`), Currency Name
3. Finance inputs monthly FX rate for new currency under FX Closing Rates
4. New currency appears automatically in Contract Master dropdown

Only code change needed: if a new currency requires special decimal handling (BDT has no decimals at certain amounts) — a 1-line config update in `src/lib/currency-config.ts`.

---

## 7. Audit Log — What Gets Captured

Every action on sensitive tables is captured at DB trigger level (not application level — cannot be bypassed):

| Action | What's Logged |
|---|---|
| Contract created/edited | Before + After values, user, timestamp |
| SAP file imported | Filename, row count, user, timestamp |
| Netting engine run | Invoice ID, allocations made, amounts |
| FX rate input | Currency, rate, previous rate, user |
| Month locked | Period, user, timestamp, snapshot hash |
| Free Tour toggled | Event, old/new status, user |
| Any record deleted | Full before-state preserved in JSON |

Finance can view full audit log from the sidebar → filtered by table, user, or date range.

---

## 8. Development Phases

### Phase 1 — Core (4–5 weeks)
- Database setup + Docker
- User auth + role access
- Contract Master (Partnerships)
- Ops Excel Upload + Tour ID Mapper
- Basic Movement Schedule view

### Phase 2 — Finance Engine (3–4 weeks)
- FX Rate input
- SAP Import + auto-vendor matching
- Netting Engine + Auto-Allocator
- Month-End Lock + Snapshot
- Excel Export (Movement Schedule)

### Phase 3 — Polish (2 weeks)
- Audit Log viewer
- Free Tour toggle
- Dashboard KPI cards
- Error handling + validation messages
- User acceptance testing with Finance team

**Total estimate: 9–11 weeks** with one developer (or Claude Code-assisted build)

---

## 9. Handoff to GitHub / IT

After tool is built, Finance team manages via GitHub:

- **Bug fix / small change:** IT raises a PR → Finance reviews description → merges → `docker-compose pull && docker-compose up -d` on server
- **New currency:** Admin UI — no code needed
- **New contract category:** Partnerships UI — no code needed
- **Schema change:** IT runs `npx prisma migrate deploy` — migration files are auto-documented in `prisma/migrations/`
- **Backup:** PostgreSQL volume (`pgdata`) should be backed up daily to your existing backup server

---

## 10. What Finance Team Can Do Without IT

- All data entry (Contracts, FX Rates, SAP Import)
- All reporting (Movement Schedule export)
- Month-end lock
- Add vendors, users, currencies (Admin role)
- View audit log

**IT is only needed for:** server restarts, schema migrations after code updates, initial setup.

---

*Document prepared for FanCode Finance — Senior Manager (Financial Controllership)*
*All design decisions finalized in consultation with Finance and Partnerships requirements.*
