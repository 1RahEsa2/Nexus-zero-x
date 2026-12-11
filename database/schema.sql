
-- =====================================================
-- NEXUS ZERO X - INITIAL DATABASE SCHEMA
-- =====================================================

-- 1. ACCOUNTS
CREATE TABLE accounts (
    account_id VARCHAR(100) PRIMARY KEY,
    balance NUMERIC(18, 2) NOT NULL DEFAULT 0
        CHECK (balance >= 0),
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 2. TRANSACTIONS
CREATE TABLE transactions (
    transaction_id VARCHAR(100) PRIMARY KEY,

    sender_id VARCHAR(100) NOT NULL REFERENCES accounts(account_id),
    receiver_id VARCHAR(100) NOT NULL REFERENCES accounts(account_id),

    amount NUMERIC(18, 2) NOT NULL CHECK (amount > 0),

    status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (status IN (
            'PENDING', 'PROCESSING', 'COMPLETED',
            'FAILED', 'UNCERTAIN'
        )),

    -- Original PaySim fields
    paysim_step INTEGER,
    paysim_type VARCHAR(20),
    old_balance_orig NUMERIC(18, 2),
    new_balance_orig NUMERIC(18, 2),
    old_balance_dest NUMERIC(18, 2),
    new_balance_dest NUMERIC(18, 2),
    is_fraud BOOLEAN NOT NULL DEFAULT FALSE,

    -- Operational metadata
    simulation_scenario VARCHAR(30),
    idempotency_key VARCHAR(150) UNIQUE,
    correlation_id VARCHAR(150),

    payment_service_status VARCHAR(20),
    ledger_service_status VARCHAR(20),

    payment_service_node VARCHAR(50),
    ledger_service_node VARCHAR(50),

    retry_count INTEGER NOT NULL DEFAULT 0 CHECK (retry_count >= 0),
    failure_injected BOOLEAN NOT NULL DEFAULT FALSE,
    failure_type VARCHAR(50),

    duplicate_of VARCHAR(100) REFERENCES transactions(transaction_id),

    recovery_required BOOLEAN NOT NULL DEFAULT FALSE,
    is_synthetic BOOLEAN NOT NULL DEFAULT TRUE,
    is_generated_transaction BOOLEAN NOT NULL DEFAULT FALSE,

    simulation_timestamp TIMESTAMPTZ,

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    CHECK (sender_id <> receiver_id)
);

-- 3. LEDGER ENTRIES
CREATE TABLE ledger_entries (
    entry_id BIGSERIAL PRIMARY KEY,

    transaction_id VARCHAR(100) NOT NULL
        REFERENCES transactions(transaction_id),

    account_id VARCHAR(100) NOT NULL
        REFERENCES accounts(account_id),

    entry_type VARCHAR(10) NOT NULL
        CHECK (entry_type IN ('DEBIT', 'CREDIT')),

    amount NUMERIC(18, 2) NOT NULL CHECK (amount > 0),

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,

    UNIQUE (transaction_id, account_id, entry_type)
);

-- 4. AUDIT LOGS
CREATE TABLE audit_logs (
    log_id BIGSERIAL PRIMARY KEY,

    transaction_id VARCHAR(100)
        REFERENCES transactions(transaction_id),

    service_name VARCHAR(100) NOT NULL,
    event_type VARCHAR(50) NOT NULL,

    severity VARCHAR(10) NOT NULL
        CHECK (severity IN (
            'INFO', 'WARNING', 'ERROR', 'CRITICAL'
        )),

    actor VARCHAR(100) NOT NULL,
    message TEXT NOT NULL,
    details JSONB NOT NULL DEFAULT '{}',

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);

-- 5. RECOVERY RECORDS
CREATE TABLE recovery_records (
    recovery_id BIGSERIAL PRIMARY KEY,

    transaction_id VARCHAR(100) NOT NULL
        REFERENCES transactions(transaction_id),

    proposed_action VARCHAR(50) NOT NULL,
    reason TEXT NOT NULL,
    sandbox_result JSONB,

    status VARCHAR(20) NOT NULL DEFAULT 'PROPOSED'
        CHECK (status IN (
            'PROPOSED', 'VALIDATED', 'REJECTED',
            'APPLIED', 'FAILED'
        )),

    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    applied_at TIMESTAMPTZ
);

-- 6. INDEXES
CREATE INDEX idx_transactions_recovery_required
    ON transactions(recovery_required)
    WHERE recovery_required = TRUE;

CREATE INDEX idx_transactions_correlation_id
    ON transactions(correlation_id);

CREATE INDEX idx_transactions_scenario
    ON transactions(simulation_scenario);

CREATE INDEX idx_ledger_transaction
    ON ledger_entries(transaction_id);

CREATE INDEX idx_audit_transaction
    ON audit_logs(transaction_id);

CREATE INDEX idx_recovery_transaction
    ON recovery_records(transaction_id);
