-- Run only on the existing synthetic test database, with payment stopped.
-- All fixture rows and balance changes are rolled back; sequences may advance.
\set ON_ERROR_STOP on
BEGIN;

DO $$
DECLARE
    v_tx public.transactions%ROWTYPE;
    v_prefix text := 'qtest-' || md5(random()::text || clock_timestamp()::text);
BEGIN
    SELECT t.* INTO STRICT v_tx
    FROM public.transactions t
    JOIN nexus_security.recovery_requests r ON r.transaction_id = t.transaction_id
    JOIN nexus_security.recovery_approvals a ON a.transaction_id = t.transaction_id
        AND a.proposed_action = r.proposed_action
    WHERE t.transaction_id = 'demo-final-054704efe1e0411ca3613ce11822c621'
      AND t.is_synthetic IS TRUE AND t.status = 'PROCESSING'
      AND r.status = 'REJECTED' AND a.approval_status = 'REJECTED'
      AND a.used_at IS NULL AND a.evidence_id IS NOT NULL;
    PERFORM set_config('nexus.qtest_prefix', v_prefix, true);
    PERFORM set_config('nexus.qtest_sender', v_tx.sender_id, true);
    PERFORM set_config('nexus.qtest_receiver', v_tx.receiver_id, true);
    PERFORM set_config('nexus.qtest_sender_balance',
        (SELECT balance::text FROM public.accounts WHERE account_id=v_tx.sender_id), true);
    PERFORM set_config('nexus.qtest_receiver_balance',
        (SELECT balance::text FROM public.accounts WHERE account_id=v_tx.receiver_id), true);
    INSERT INTO public.accounts (account_id, balance)
    VALUES (v_prefix || '-A',100), (v_prefix || '-B',0);
END $$;

-- Use the actual restricted payment role, not the administrator.
SET LOCAL ROLE nexus_payment_service;
DO $$
DECLARE
    v_prefix text := current_setting('nexus.qtest_prefix');
    v_account text;
    v_counter integer := 0;
    v_result jsonb;
BEGIN
    FOREACH v_account IN ARRAY ARRAY[current_setting('nexus.qtest_sender'),
        current_setting('nexus.qtest_receiver')]
    LOOP
        v_counter := v_counter + 1;
        BEGIN
            PERFORM nexus_payment.execute_transfer(v_account, v_prefix || '-A', 1,
                v_prefix || '-blocked-out-' || v_counter);
            RAISE EXCEPTION 'FAIL: quarantined account could send';
        EXCEPTION WHEN SQLSTATE '22023' THEN
            IF SQLERRM <> 'Account quarantined: unresolved financial incident' THEN
                RAISE;
            END IF;
        END;
        BEGIN
            PERFORM nexus_payment.execute_transfer(v_prefix || '-A', v_account, 1,
                v_prefix || '-blocked-in-' || v_counter);
            RAISE EXCEPTION 'FAIL: quarantined account could receive';
        EXCEPTION WHEN SQLSTATE '22023' THEN
            IF SQLERRM <> 'Account quarantined: unresolved financial incident' THEN
                RAISE;
            END IF;
        END;
    END LOOP;
    RAISE NOTICE 'PASS: both affected accounts blocked in both directions';

    v_result := nexus_payment.execute_transfer(v_prefix || '-A', v_prefix || '-B', 25,
        v_prefix || '-allowed');
    IF v_result->>'status' IS DISTINCT FROM 'COMPLETED' THEN
        RAISE EXCEPTION 'FAIL: unrelated payment not completed';
    END IF;
    RAISE NOTICE 'PASS: unrelated payment completed';

    BEGIN
        PERFORM nexus_payment.execute_transfer(v_prefix || '-A', v_prefix || '-B', 25,
            v_prefix || '-allowed');
        RAISE EXCEPTION 'FAIL: duplicate accepted';
    EXCEPTION WHEN SQLSTATE 'PZ001' THEN
        RAISE NOTICE 'PASS: duplicate payment blocked';
    END;
END $$;
RESET ROLE;

DO $$
DECLARE
    v_prefix text := current_setting('nexus.qtest_prefix');
BEGIN
    IF (SELECT balance FROM public.accounts WHERE account_id=v_prefix || '-A') IS DISTINCT FROM 75::numeric
       OR (SELECT balance FROM public.accounts WHERE account_id=v_prefix || '-B') IS DISTINCT FROM 25::numeric
       OR (SELECT balance FROM public.accounts WHERE account_id=current_setting('nexus.qtest_sender'))
          IS DISTINCT FROM current_setting('nexus.qtest_sender_balance')::numeric
       OR (SELECT balance FROM public.accounts WHERE account_id=current_setting('nexus.qtest_receiver'))
          IS DISTINCT FROM current_setting('nexus.qtest_receiver_balance')::numeric
       OR EXISTS (SELECT 1 FROM public.transactions WHERE transaction_id LIKE v_prefix || '-blocked-%')
       OR (SELECT count(*) FROM public.ledger_entries WHERE transaction_id=v_prefix || '-allowed') <> 2
       OR NOT EXISTS (SELECT 1 FROM nexus_payment.payment_receipts WHERE transaction_id=v_prefix || '-allowed'
           AND sender_id=v_prefix || '-A' AND receiver_id=v_prefix || '-B' AND amount=25)
       OR NOT EXISTS (SELECT 1 FROM public.transactions WHERE transaction_id='demo-final-054704efe1e0411ca3613ce11822c621'
           AND status='PROCESSING')
    THEN
        RAISE EXCEPTION 'FAIL: balances, ledger, receipt or rejected transaction changed unexpectedly';
    END IF;
    RAISE NOTICE 'PASS: financial integrity and rejected state preserved';
END $$;
ROLLBACK;
SELECT 'ACCOUNT QUARANTINE TEST PASSED' AS result;
