REVOKE CREATE ON SCHEMA public FROM PUBLIC;
CREATE ROLE final_agent LOGIN IN ROLE nexus_agent;
ALTER ROLE final_agent SET default_transaction_read_only=on;
\getenv pwd AGENT
ALTER ROLE final_agent PASSWORD :'pwd';
\getenv pwd WORKER
ALTER ROLE nexus_recovery_worker PASSWORD :'pwd';
\getenv pwd PAYMENT
ALTER ROLE nexus_payment_service PASSWORD :'pwd';
\getenv pwd OBSERVER
ALTER ROLE nexus_observer PASSWORD :'pwd';
INSERT INTO accounts(account_id,balance) VALUES ('DEMO-A', 1000),('DEMO-B', 100);
CREATE VIEW nexus_security.dashboard_counts AS
SELECT (SELECT count(*) FROM nexus_security.recovery_approvals WHERE approval_status='PENDING') AS pending,
       (SELECT count(*) FROM nexus_security.recovery_approvals WHERE approval_status='REJECTED') AS rejected,
       (SELECT avg(extract(epoch from (used_at-created_at))) FROM nexus_security.recovery_approvals WHERE used_at IS NOT NULL) AS mean_seconds;
GRANT USAGE ON SCHEMA nexus_security TO nexus_observer;
GRANT SELECT ON nexus_security.dashboard_counts, public.recovery_records TO nexus_observer;
GRANT SELECT (transaction_id,event_type) ON public.audit_logs TO nexus_observer;
