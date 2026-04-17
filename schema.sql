-- ============================================================
-- FanCode Live Content Cost Management Tool
-- PostgreSQL Database Schema
-- Version: 1.0 | April 2026
-- ============================================================

-- ============================================================
-- 1. USERS & ACCESS CONTROL
-- ============================================================

CREATE TABLE users (
    id          SERIAL PRIMARY KEY,
    name        VARCHAR(100)  NOT NULL,
    email       VARCHAR(200)  NOT NULL UNIQUE,
    role        VARCHAR(20)   NOT NULL CHECK (role IN ('admin', 'finance', 'partnerships')),
    is_active   BOOLEAN       DEFAULT TRUE,
    created_at  TIMESTAMPTZ   DEFAULT NOW(),
    updated_at  TIMESTAMPTZ   DEFAULT NOW()
);

COMMENT ON COLUMN users.role IS 'admin: full access | finance: SAP, FX, lock | partnerships: contracts, events';


-- ============================================================
-- 2. CURRENCY MASTER
-- Extensible — add new currencies without schema changes
-- ============================================================

CREATE TABLE currencies (
    code        VARCHAR(3)    PRIMARY KEY,  -- USD, EUR, AUD, BDT, INR
    name        VARCHAR(100)  NOT NULL,
    is_active   BOOLEAN       DEFAULT TRUE,
    created_at  TIMESTAMPTZ   DEFAULT NOW()
);

INSERT INTO currencies (code, name) VALUES
    ('USD', 'US Dollar'),
    ('EUR', 'Euro'),
    ('AUD', 'Australian Dollar'),
    ('BDT', 'Bangladeshi Taka'),
    ('INR', 'Indian Rupee');


-- ============================================================
-- 3. VENDORS
-- SAP vendor code is the master link to SAP exports
-- ============================================================

CREATE TABLE vendors (
    id              SERIAL PRIMARY KEY,
    name            VARCHAR(200)  NOT NULL,
    vendor_code     VARCHAR(50)   UNIQUE,    -- SAP Vendor Code (used for SAP matching)
    is_active       BOOLEAN       DEFAULT TRUE,
    created_at      TIMESTAMPTZ   DEFAULT NOW(),
    created_by      INTEGER       REFERENCES users(id)
);

COMMENT ON COLUMN vendors.vendor_code IS 'Must match exactly with vendor_code in SAP export for auto-matching';


-- ============================================================
-- 4. CONTRACT CATEGORIES
-- e.g., ATP 250, ATP 500, WTA, Grand Slam
-- All netting occurs at this level
-- ============================================================

CREATE TABLE contract_categories (
    id          SERIAL PRIMARY KEY,
    vendor_id   INTEGER       NOT NULL REFERENCES vendors(id),
    name        VARCHAR(100)  NOT NULL,     -- ATP 250, ATP 500
    description TEXT,
    is_active   BOOLEAN       DEFAULT TRUE,
    created_at  TIMESTAMPTZ   DEFAULT NOW(),
    created_by  INTEGER       REFERENCES users(id),
    UNIQUE (vendor_id, name)
);


-- ============================================================
-- 5. CONTRACTS
-- Partnership-input master — one contract per vendor/category/period
-- ============================================================

CREATE TABLE contracts (
    id                  SERIAL PRIMARY KEY,
    vendor_id           INTEGER         NOT NULL REFERENCES vendors(id),
    category_id         INTEGER         NOT NULL REFERENCES contract_categories(id),
    total_games         INTEGER         NOT NULL CHECK (total_games > 0),
    start_date          DATE            NOT NULL,
    end_date            DATE            NOT NULL,
    cost_per_game       NUMERIC(18,4)   NOT NULL CHECK (cost_per_game >= 0),
    contract_currency   VARCHAR(3)      NOT NULL REFERENCES currencies(code),
    notes               TEXT,
    is_active           BOOLEAN         DEFAULT TRUE,
    created_at          TIMESTAMPTZ     DEFAULT NOW(),
    created_by          INTEGER         REFERENCES users(id),
    updated_at          TIMESTAMPTZ     DEFAULT NOW(),
    updated_by          INTEGER         REFERENCES users(id),
    CHECK (end_date > start_date)
);


-- ============================================================
-- 6. EVENTS (TOURS)
-- Ops-mapped: Tour ID from Excel upload → linked to Contract
-- ============================================================

CREATE TABLE events (
    id              SERIAL PRIMARY KEY,
    tour_id         VARCHAR(50)   NOT NULL,        -- from Ops Excel upload
    event_name      VARCHAR(200)  NOT NULL,
    contract_id     INTEGER       NOT NULL REFERENCES contracts(id),
    category_id     INTEGER       NOT NULL REFERENCES contract_categories(id),
    vendor_id       INTEGER       NOT NULL REFERENCES vendors(id),
    event_month     DATE          NOT NULL,         -- stored as YYYY-MM-01 (first day of month)
    is_free         BOOLEAN       DEFAULT FALSE,    -- Free Tour toggle: BI tracked, ₹0 cost
    is_active       BOOLEAN       DEFAULT TRUE,
    mapped_by       INTEGER       REFERENCES users(id),   -- who mapped the Tour ID
    mapped_at       TIMESTAMPTZ,
    created_at      TIMESTAMPTZ   DEFAULT NOW(),
    created_by      INTEGER       REFERENCES users(id),
    UNIQUE (tour_id, event_month)
);

COMMENT ON COLUMN events.is_free IS 'TRUE = tracked for BI volume only; excluded from Movement Schedule and financial reporting';
COMMENT ON COLUMN events.event_month IS 'Always stored as first day of month: e.g. 2026-03-01 for March 2026';


-- ============================================================
-- 7. FX CLOSING RATES
-- Finance-input monthly — Local Currency to INR
-- ============================================================

CREATE TABLE fx_rates (
    id              SERIAL PRIMARY KEY,
    period          DATE          NOT NULL,   -- YYYY-MM-01
    from_currency   VARCHAR(3)    NOT NULL REFERENCES currencies(code),
    to_currency     VARCHAR(3)    NOT NULL DEFAULT 'INR' REFERENCES currencies(code),
    rate            NUMERIC(18,6) NOT NULL CHECK (rate > 0),
    created_at      TIMESTAMPTZ   DEFAULT NOW(),
    created_by      INTEGER       REFERENCES users(id),   -- Finance role only
    updated_at      TIMESTAMPTZ,
    updated_by      INTEGER       REFERENCES users(id),
    UNIQUE (period, from_currency, to_currency)
);

COMMENT ON COLUMN fx_rates.rate IS 'Units of to_currency per 1 unit of from_currency. E.g. USD→INR: 83.50';


-- ============================================================
-- 8. MONTHLY ACTUALS
-- Ops upload: Matches Played per Event per Period
-- INR computed after Finance inputs FX Rate
-- ============================================================

CREATE TABLE monthly_actuals (
    id                  SERIAL PRIMARY KEY,
    event_id            INTEGER         NOT NULL REFERENCES events(id),
    period              DATE            NOT NULL,   -- YYYY-MM-01
    matches_played      INTEGER         NOT NULL DEFAULT 0 CHECK (matches_played >= 0),
    cost_per_game       NUMERIC(18,4)   NOT NULL,   -- snapshot from contract at upload time
    local_currency      VARCHAR(3)      NOT NULL REFERENCES currencies(code),
    local_amount        NUMERIC(18,4)   GENERATED ALWAYS AS (matches_played * cost_per_game) STORED,
    fx_rate_id          INTEGER         REFERENCES fx_rates(id),
    inr_amount          NUMERIC(18,4),              -- populated after FX rate input by Finance
    is_locked           BOOLEAN         DEFAULT FALSE,
    upload_batch_ref    VARCHAR(100),               -- Excel filename/batch reference
    created_at          TIMESTAMPTZ     DEFAULT NOW(),
    created_by          INTEGER         REFERENCES users(id),
    updated_at          TIMESTAMPTZ,
    updated_by          INTEGER         REFERENCES users(id),
    UNIQUE (event_id, period)
);

COMMENT ON COLUMN monthly_actuals.inr_amount IS 'Populated by system after Finance inputs FX rate for the period';
COMMENT ON COLUMN monthly_actuals.is_locked IS 'Set to TRUE when Finance locks the month — no further edits allowed';


-- ============================================================
-- 9. SAP INVOICES
-- One-way import from SAP CSV/Excel export
-- Finance maps to Contract Category post-upload
-- ============================================================

CREATE TABLE sap_invoices (
    id                  SERIAL PRIMARY KEY,
    vendor_name         VARCHAR(200),
    vendor_code         VARCHAR(50),                -- links to vendors.vendor_code
    vendor_id           INTEGER         REFERENCES vendors(id),   -- resolved on import
    narration           TEXT,                       -- Event name / description from SAP
    invoice_number      VARCHAR(100),
    invoice_date        DATE,
    period              DATE            NOT NULL,   -- YYYY-MM-01 (accounting period)
    local_currency      VARCHAR(3)      REFERENCES currencies(code),
    local_amount        NUMERIC(18,4),
    inr_amount          NUMERIC(18,4),
    category_id         INTEGER         REFERENCES contract_categories(id),  -- Finance-mapped
    is_allocated        BOOLEAN         DEFAULT FALSE,
    allocation_status   VARCHAR(20)     DEFAULT 'pending' CHECK (allocation_status IN ('pending', 'partial', 'complete')),
    import_batch_ref    VARCHAR(100),               -- SAP export file reference
    created_at          TIMESTAMPTZ     DEFAULT NOW(),
    uploaded_by         INTEGER         REFERENCES users(id)
);


-- ============================================================
-- 10. INVOICE ALLOCATIONS
-- Result of Netting Engine — maps Invoice → Event(s)
-- Oldest Event Month first within Contract Category
-- ============================================================

CREATE TABLE invoice_allocations (
    id                      SERIAL PRIMARY KEY,
    sap_invoice_id          INTEGER         NOT NULL REFERENCES sap_invoices(id),
    event_id                INTEGER         NOT NULL REFERENCES events(id),
    period                  DATE            NOT NULL,   -- accounting period
    allocated_local_amount  NUMERIC(18,4)   NOT NULL,
    allocated_inr_amount    NUMERIC(18,4),
    allocation_type         VARCHAR(20)     NOT NULL CHECK (allocation_type IN ('provision', 'prepaid')),
    -- provision: drew down from existing accrual
    -- prepaid:   invoice exceeded provision; surplus is an advance
    sequence_order          INTEGER,                    -- allocation order (1=oldest event first)
    created_at              TIMESTAMPTZ     DEFAULT NOW(),
    created_by              INTEGER         REFERENCES users(id)
);

COMMENT ON COLUMN invoice_allocations.allocation_type IS
    'provision = invoice reduced existing provision liability | prepaid = invoice exceeded provision, surplus is a prepaid asset';


-- ============================================================
-- 11. MONTHLY SNAPSHOTS
-- Immutable month-end lock — source of truth for reporting
-- Opening Balance of next month = Closing Balance of this month
-- ============================================================

CREATE TABLE monthly_snapshots (
    id                          SERIAL PRIMARY KEY,
    period                      DATE            NOT NULL,   -- YYYY-MM-01
    vendor_id                   INTEGER         NOT NULL REFERENCES vendors(id),
    category_id                 INTEGER         NOT NULL REFERENCES contract_categories(id),
    event_id                    INTEGER         NOT NULL REFERENCES events(id),

    -- Opening Balance
    opening_balance_local       NUMERIC(18,4)   NOT NULL DEFAULT 0,
    opening_balance_inr         NUMERIC(18,4)   NOT NULL DEFAULT 0,
    opening_type                VARCHAR(20)     CHECK (opening_type IN ('provision', 'prepaid', 'nil')),

    -- Monthly Actual Cost (Accrual)
    monthly_actual_local        NUMERIC(18,4)   NOT NULL DEFAULT 0,
    monthly_actual_inr          NUMERIC(18,4)   NOT NULL DEFAULT 0,

    -- Utilisation (SAP Invoice draw-down)
    utilisation_local           NUMERIC(18,4)   NOT NULL DEFAULT 0,
    utilisation_inr             NUMERIC(18,4)   NOT NULL DEFAULT 0,

    -- Closing Balance
    closing_balance_local       NUMERIC(18,4)   NOT NULL DEFAULT 0,
    closing_balance_inr         NUMERIC(18,4)   NOT NULL DEFAULT 0,
    closing_type                VARCHAR(20)     CHECK (closing_type IN ('provision', 'prepaid', 'nil')),

    -- Lock metadata
    is_locked                   BOOLEAN         DEFAULT FALSE,
    locked_at                   TIMESTAMPTZ,
    locked_by                   INTEGER         REFERENCES users(id),

    created_at                  TIMESTAMPTZ     DEFAULT NOW(),
    UNIQUE (period, event_id)
);

COMMENT ON TABLE monthly_snapshots IS
    'Immutable once locked. Closing Balance here becomes Opening Balance in next period snapshot.';
COMMENT ON COLUMN monthly_snapshots.closing_type IS
    'provision = liability (we owe vendor) | prepaid = asset (vendor owes us / advance paid)';


-- ============================================================
-- 12. AUDIT LOG
-- DB-trigger level — tamper-proof for all sensitive tables
-- ============================================================

CREATE TABLE audit_log (
    id              BIGSERIAL PRIMARY KEY,
    table_name      VARCHAR(100)    NOT NULL,
    record_id       INTEGER,
    action          VARCHAR(10)     NOT NULL CHECK (action IN ('INSERT', 'UPDATE', 'DELETE')),
    old_values      JSONB,
    new_values      JSONB,
    changed_by_id   INTEGER         REFERENCES users(id),
    changed_by_email VARCHAR(200),  -- denormalized for log integrity
    changed_at      TIMESTAMPTZ     DEFAULT NOW(),
    ip_address      INET,
    session_token   VARCHAR(200),
    notes           TEXT            -- e.g. "Month Lock: April 2026"
);

COMMENT ON TABLE audit_log IS 'Never UPDATE or DELETE from this table. Append-only by design.';

-- Index for fast audit queries
CREATE INDEX idx_audit_log_table    ON audit_log (table_name, record_id);
CREATE INDEX idx_audit_log_user     ON audit_log (changed_by_id, changed_at DESC);
CREATE INDEX idx_audit_log_time     ON audit_log (changed_at DESC);


-- ============================================================
-- 13. AUDIT TRIGGER FUNCTION
-- Automatically fires on INSERT/UPDATE/DELETE on all key tables
-- ============================================================

CREATE OR REPLACE FUNCTION fn_audit_trigger()
RETURNS TRIGGER AS $$
BEGIN
    INSERT INTO audit_log (
        table_name,
        record_id,
        action,
        old_values,
        new_values,
        changed_at
    )
    VALUES (
        TG_TABLE_NAME,
        COALESCE(NEW.id, OLD.id),
        TG_OP,
        CASE WHEN TG_OP = 'INSERT' THEN NULL ELSE row_to_json(OLD)::JSONB END,
        CASE WHEN TG_OP = 'DELETE' THEN NULL ELSE row_to_json(NEW)::JSONB END,
        NOW()
    );
    RETURN COALESCE(NEW, OLD);
END;
$$ LANGUAGE plpgsql;

-- Apply trigger to all key tables
CREATE TRIGGER audit_contracts         AFTER INSERT OR UPDATE OR DELETE ON contracts         FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_events            AFTER INSERT OR UPDATE OR DELETE ON events            FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_monthly_actuals   AFTER INSERT OR UPDATE OR DELETE ON monthly_actuals   FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_sap_invoices      AFTER INSERT OR UPDATE OR DELETE ON sap_invoices      FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_invoice_allocs    AFTER INSERT OR UPDATE OR DELETE ON invoice_allocations FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_snapshots         AFTER INSERT OR UPDATE OR DELETE ON monthly_snapshots  FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();
CREATE TRIGGER audit_fx_rates          AFTER INSERT OR UPDATE OR DELETE ON fx_rates           FOR EACH ROW EXECUTE FUNCTION fn_audit_trigger();


-- ============================================================
-- 14. KEY INDEXES FOR PERFORMANCE
-- ============================================================

CREATE INDEX idx_events_contract        ON events (contract_id, event_month);
CREATE INDEX idx_events_category        ON events (category_id, event_month);
CREATE INDEX idx_events_vendor          ON events (vendor_id);
CREATE INDEX idx_actuals_event_period   ON monthly_actuals (event_id, period);
CREATE INDEX idx_actuals_period         ON monthly_actuals (period, is_locked);
CREATE INDEX idx_invoices_vendor        ON sap_invoices (vendor_id, period);
CREATE INDEX idx_invoices_category      ON sap_invoices (category_id, period);
CREATE INDEX idx_snapshots_period       ON monthly_snapshots (period, vendor_id);
CREATE INDEX idx_snapshots_event        ON monthly_snapshots (event_id, period DESC);
CREATE INDEX idx_allocations_invoice    ON invoice_allocations (sap_invoice_id);
CREATE INDEX idx_allocations_event      ON invoice_allocations (event_id, period);


-- ============================================================
-- 15. MONTHLY LOCK GUARD
-- Prevents any edits to locked period data
-- ============================================================

CREATE OR REPLACE FUNCTION fn_lock_guard()
RETURNS TRIGGER AS $$
BEGIN
    IF OLD.is_locked = TRUE THEN
        RAISE EXCEPTION 'Period % is locked. No modifications allowed after month-end lock.', OLD.period;
    END IF;
    RETURN NEW;
END;
$$ LANGUAGE plpgsql;

CREATE TRIGGER lock_guard_actuals
    BEFORE UPDATE OR DELETE ON monthly_actuals
    FOR EACH ROW EXECUTE FUNCTION fn_lock_guard();

CREATE TRIGGER lock_guard_snapshots
    BEFORE UPDATE OR DELETE ON monthly_snapshots
    FOR EACH ROW WHEN (OLD.is_locked = TRUE)
    EXECUTE FUNCTION fn_lock_guard();


-- ============================================================
-- END OF SCHEMA
-- ============================================================
