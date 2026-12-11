-- NEXUS ZERO X
-- Observer Access Control

BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_observer'
    ) THEN
        CREATE ROLE nexus_observer
            LOGIN
            NOSUPERUSER
            NOCREATEDB
            NOCREATEROLE
            NOREPLICATION
            NOBYPASSRLS;
    END IF;
END
$$;

GRANT CONNECT ON DATABASE nexus_final_live
TO nexus_observer;

GRANT USAGE ON SCHEMA public
TO nexus_observer;

REVOKE ALL PRIVILEGES ON
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
FROM nexus_observer;

GRANT SELECT ON
    public.accounts,
    public.transactions,
    public.ledger_entries
TO nexus_observer;

COMMIT;