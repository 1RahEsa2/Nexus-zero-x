
BEGIN;

CREATE OR REPLACE FUNCTION
    nexus_security.execute_approved_recovery(
        p_approval_id BIGINT
    )

RETURNS TEXT
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp

AS $function$

DECLARE
    v_action TEXT;

BEGIN

    SELECT proposed_action
    INTO v_action

    FROM nexus_security.recovery_approvals

    WHERE approval_id = p_approval_id

    FOR UPDATE;

    IF NOT FOUND THEN

        RAISE EXCEPTION 'Approval not found';

    END IF;


    CASE v_action

        WHEN 'MARK_COMPLETED' THEN

            RETURN
                nexus_security.execute_verified_recovery(
                    p_approval_id
                );

        WHEN 'RESTORE_MISSING_LEDGER' THEN

            RETURN
                nexus_security.execute_verified_ledger_recovery(
                    p_approval_id
                );

        ELSE

            RAISE EXCEPTION
                'Unsupported recovery action';

    END CASE;

END;

$function$;


ALTER FUNCTION
    nexus_security.execute_approved_recovery(BIGINT)
OWNER TO nexus_recovery_owner;


REVOKE ALL ON FUNCTION
    nexus_security.execute_approved_recovery(BIGINT)
FROM PUBLIC, nexus_agent, nexus_approver;


GRANT EXECUTE ON FUNCTION
    nexus_security.execute_approved_recovery(BIGINT)
TO nexus_recovery_worker;

COMMIT;
