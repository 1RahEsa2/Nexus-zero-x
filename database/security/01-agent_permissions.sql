
-- NEXUS ZERO X
-- AI Agent Access Control
-- Principle of Least Privilege

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_agent'
    ) THEN
        CREATE ROLE nexus_agent
            NOLOGIN
            NOSUPERUSER
            NOCREATEDB
            NOCREATEROLE
            NOREPLICATION
            NOBYPASSRLS;
    END IF;
END
$$;

GRANT CONNECT ON DATABASE nexus_final_live
TO nexus_agent;

GRANT USAGE ON SCHEMA public
TO nexus_agent;

REVOKE ALL PRIVILEGES ON
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
FROM nexus_agent;

GRANT SELECT ON
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
TO nexus_agent;

COMMIT;
