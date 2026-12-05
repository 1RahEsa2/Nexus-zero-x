CREATE TABLE accounts (
    account_id VARCHAR(100) PRIMARY KEY,
    balance NUMERIC(18, 2) NOT NULL CHECK (balance >= 0),
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE transactions (
    transaction_id VARCHAR(100) PRIMARY KEY,
    sender_id VARCHAR(100) NOT NULL REFERENCES accounts(account_id),
    receiver_id VARCHAR(100) NOT NULL REFERENCES accounts(account_id),
    amount NUMERIC(18, 2) NOT NULL CHECK (amount > 0),
    status VARCHAR(20) NOT NULL DEFAULT 'PENDING'
        CHECK (status IN (
            'PENDING',
            'PROCESSING',
            'COMPLETED',
            'FAILED',
            'UNCERTAIN'
        )),
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    updated_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    CHECK (sender_id <> receiver_id)
);
CREATE TABLE ledger_entries (
    entry_id BIGSERIAL PRIMARY KEY,
    transaction_id VARCHAR(100) NOT NULL
        REFERENCES transactions(transaction_id),
    account_id VARCHAR(100) NOT NULL
        REFERENCES accounts(account_id),
    entry_type VARCHAR(10) NOT NULL
        CHECK (entry_type IN ('DEBIT', 'CREDIT')),
    amount NUMERIC(18, 2) NOT NULL
        CHECK (amount > 0),
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    UNIQUE (transaction_id, account_id, entry_type)
);
CREATE TABLE audit_logs (
    log_id BIGSERIAL PRIMARY KEY,
    transaction_id VARCHAR(100)
        REFERENCES transactions(transaction_id),
    service_name VARCHAR(100) NOT NULL,
    event_type VARCHAR(50) NOT NULL,
    severity VARCHAR(10) NOT NULL
        CHECK (severity IN (
            'INFO',
            'WARNING',
            'ERROR',
            'CRITICAL'
        )),
    actor VARCHAR(100) NOT NULL,
    message TEXT NOT NULL,
    details JSONB NOT NULL DEFAULT '{}',
    created_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP
);
CREATE TABLE recovery_records (
    recovery_id BIGSERIAL PRIMARY KEY,
    transaction_id VARCHAR(100) NOT NULL
        REFERENCES transactions(transaction_id),
    proposed_action VARCHAR(50) NOT NULL,
    reason TEXT NOT NULL,
    sandbox_result JSONB,
    status VARCHAR(20) NOT NULL DEFAULT 'PROPOSED'
        CHECK (status IN (
            'PROPOSED',
            'VALIDATED',
            'REJECTED',
            'APPLIED',
            'FAILED'
        )),
    created_at TIMESTAMPTZ DEFAULT CURRENT_TIMESTAMP,
    applied_at TIMESTAMPTZ
);