
BEGIN;

-- 1. Create restricted payment roles

DO $$
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_payment_service'
    ) THEN
        CREATE ROLE nexus_payment_service
            LOGIN NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;

    IF NOT EXISTS (
        SELECT 1 FROM pg_roles
        WHERE rolname = 'nexus_payment_owner'
    ) THEN
        CREATE ROLE nexus_payment_owner
            NOLOGIN NOSUPERUSER
            NOCREATEDB NOCREATEROLE
            NOREPLICATION NOBYPASSRLS;
    END IF;
END
$$;

-- 2. Create isolated payment schema

CREATE SCHEMA IF NOT EXISTS nexus_payment
AUTHORIZATION nexus_admin;

REVOKE ALL ON SCHEMA nexus_payment FROM PUBLIC;

GRANT CONNECT ON DATABASE nexus_final_live
TO nexus_payment_service;

GRANT USAGE ON SCHEMA nexus_payment
TO nexus_payment_service, nexus_payment_owner;

GRANT USAGE ON SCHEMA public
TO nexus_payment_owner;

-- 3. Block direct table access

REVOKE ALL ON TABLE
    public.accounts,
    public.transactions,
    public.ledger_entries,
    public.audit_logs,
    public.recovery_records
FROM nexus_payment_service;

REVOKE ALL ON TABLE
    nexus_security.recovery_approvals,
    nexus_security.recovery_evidence
FROM nexus_payment_service;

-- 4. Grant minimum permissions to function owner

GRANT SELECT (account_id, balance)
ON public.accounts
TO nexus_payment_owner;

GRANT UPDATE (balance)
ON public.accounts
TO nexus_payment_owner;

GRANT SELECT (transaction_id)
ON public.transactions
TO nexus_payment_owner;

GRANT INSERT (
    transaction_id,
    sender_id,
    receiver_id,
    amount,
    status
)
ON public.transactions
TO nexus_payment_owner;

GRANT UPDATE (status, updated_at)
ON public.transactions
TO nexus_payment_owner;

GRANT INSERT (
    transaction_id,
    account_id,
    entry_type,
    amount
)
ON public.ledger_entries
TO nexus_payment_owner;

GRANT USAGE ON SEQUENCE
    public.ledger_entries_entry_id_seq
TO nexus_payment_owner;

-- 5. Secure payment function

CREATE OR REPLACE FUNCTION
nexus_payment.execute_transfer(
    p_sender TEXT,
    p_receiver TEXT,
    p_amount NUMERIC,
    p_tx_id TEXT
)
RETURNS JSONB
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = pg_catalog, pg_temp
AS $$
DECLARE
    v_account_count INTEGER;
BEGIN

    -- Validate transaction data

    IF p_sender IS NULL
       OR p_receiver IS NULL
       OR p_tx_id IS NULL
       OR length(p_sender) NOT BETWEEN 1 AND 100
       OR length(p_receiver) NOT BETWEEN 1 AND 100
       OR length(p_tx_id) NOT BETWEEN 1 AND 100
       OR p_sender = p_receiver
    THEN
        RAISE EXCEPTION 'Invalid transaction data'
            USING ERRCODE = '22023';
    END IF;

    IF p_amount IS NULL
       OR p_amount <= 0
       OR p_amount >= 10000000000
       OR p_amount <> round(p_amount, 2)
    THEN
        RAISE EXCEPTION 'Invalid amount'
            USING ERRCODE = '22023';
    END IF;

    -- Lock both accounts

    PERFORM account_id
    FROM public.accounts
    WHERE account_id IN (p_sender, p_receiver)
    ORDER BY account_id
    FOR UPDATE;

    GET DIAGNOSTICS v_account_count = ROW_COUNT;

    IF v_account_count <> 2 THEN
        RAISE EXCEPTION 'Account does not exist'
            USING ERRCODE = '22023';
    END IF;

    -- Prevent duplicate transactions

    INSERT INTO public.transactions (
        transaction_id,
        sender_id,
        receiver_id,
        amount,
        status
    )
    VALUES (
        p_tx_id,
        p_sender,
        p_receiver,
        p_amount,
        'PROCESSING'
    )
    ON CONFLICT (transaction_id) DO NOTHING;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Transaction already exists'
            USING ERRCODE = 'PZ001';
    END IF;

    -- Debit sender

    UPDATE public.accounts
    SET balance = balance - p_amount
    WHERE account_id = p_sender
    AND balance >= p_amount;

    IF NOT FOUND THEN
        RAISE EXCEPTION 'Insufficient balance'
            USING ERRCODE = '22023';
    END IF;

    -- Credit receiver

    UPDATE public.accounts
    SET balance = balance + p_amount
    WHERE account_id = p_receiver;

    -- Record ledger entries

    INSERT INTO public.ledger_entries (
        transaction_id,
        account_id,
        entry_type,
        amount
    )
    VALUES
        (p_tx_id, p_sender, 'DEBIT', p_amount),
        (p_tx_id, p_receiver, 'CREDIT', p_amount);

    -- Complete transaction

    UPDATE public.transactions
    SET status = 'COMPLETED',
        updated_at = CURRENT_TIMESTAMP
    WHERE transaction_id = p_tx_id;

    RETURN jsonb_build_object(
        'transaction_id', p_tx_id,
        'status', 'COMPLETED'
    );

END;
$$;

-- 6. Protect the payment function

ALTER FUNCTION nexus_payment.execute_transfer(
    TEXT, TEXT, NUMERIC, TEXT
)
OWNER TO nexus_payment_owner;

REVOKE ALL ON FUNCTION
nexus_payment.execute_transfer(
    TEXT, TEXT, NUMERIC, TEXT
)
FROM PUBLIC, nexus_agent,
     nexus_approver, nexus_recovery;

GRANT EXECUTE ON FUNCTION
nexus_payment.execute_transfer(
    TEXT, TEXT, NUMERIC, TEXT
)
TO nexus_payment_service;

COMMIT;
