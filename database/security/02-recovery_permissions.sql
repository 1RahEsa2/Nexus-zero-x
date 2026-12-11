
-- NEXUS ZERO X
-- Secure Recovery Access Control

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_recovery'
    ) THEN
        CREATE ROLE nexus_recovery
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
TO nexus_recovery;

GRANT USAGE ON SCHEMA public
TO nexus_recovery;

REVOKE ALL PRIVILEGES ON
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
FROM nexus_recovery;

GRANT SELECT ON
    public.transactions,
    public.ledger_entries,
    public.recovery_records
TO nexus_recovery;

COMMIT;
