
BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_approver'
    ) THEN
        CREATE ROLE nexus_approver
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
TO nexus_approver;

GRANT USAGE ON SCHEMA nexus_security
TO nexus_approver;

REVOKE ALL PRIVILEGES ON
    nexus_security.recovery_approvals
FROM nexus_approver;

REVOKE ALL PRIVILEGES ON
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
FROM nexus_approver;

COMMIT;
