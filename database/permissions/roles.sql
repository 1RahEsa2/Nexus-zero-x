
-- Nexus Zero X: restricted application database roles.
-- Execute as the PostgreSQL database administrator.

\getenv payment_password PAYMENT_DB_PASSWORD
\getenv ledger_password LEDGER_DB_PASSWORD
\getenv agent_password AGENT_DB_PASSWORD

-- Create roles only if they do not exist.
SELECT 'CREATE ROLE nexus_payment_user LOGIN'
WHERE NOT EXISTS (
    SELECT 1 FROM pg_roles WHERE rolname = 'nexus_payment_user'
);
\gexec

SELECT 'CREATE ROLE nexus_ledger_user LOGIN'
WHERE NOT EXISTS (
    SELECT 1 FROM pg_roles WHERE rolname = 'nexus_ledger_user'
);
\gexec

SELECT 'CREATE ROLE nexus_agent_user LOGIN'
WHERE NOT EXISTS (
    SELECT 1 FROM pg_roles WHERE rolname = 'nexus_agent_user'
);
\gexec

-- Update credentials.
ALTER ROLE nexus_payment_user
    WITH LOGIN PASSWORD :'payment_password';

ALTER ROLE nexus_ledger_user
    WITH LOGIN PASSWORD :'ledger_password';

ALTER ROLE nexus_agent_user
    WITH LOGIN PASSWORD :'agent_password';

-- Database and schema access.
GRANT CONNECT ON DATABASE nexus_main
    TO nexus_payment_user, nexus_ledger_user, nexus_agent_user;

GRANT USAGE ON SCHEMA public
    TO nexus_payment_user, nexus_ledger_user, nexus_agent_user;

-- Payment: only the fields needed for its status API.
GRANT SELECT (
    transaction_id,
    payment_service_status,
    correlation_id
)
ON public.transactions TO nexus_payment_user;

-- Ledger: transaction status and actual ledger entries.
GRANT SELECT (
    transaction_id,
    ledger_service_status,
    correlation_id
)
ON public.transactions TO nexus_ledger_user;

GRANT SELECT (
    entry_id,
    transaction_id,
    account_id,
    entry_type,
    amount,
    created_at
)
ON public.ledger_entries TO nexus_ledger_user;

-- Agent: read-only access to its investigation sources.
GRANT SELECT ON
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
TO nexus_agent_user;
