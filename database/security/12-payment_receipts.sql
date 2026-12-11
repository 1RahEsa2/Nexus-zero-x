BEGIN;

CREATE TABLE nexus_payment.payment_receipts (
    transaction_id VARCHAR(100) PRIMARY KEY
        REFERENCES public.transactions(transaction_id),
    sender_id VARCHAR(100) NOT NULL,
    receiver_id VARCHAR(100) NOT NULL,
    amount NUMERIC(18,2) NOT NULL CHECK (amount > 0),
    executed_at TIMESTAMPTZ NOT NULL DEFAULT CURRENT_TIMESTAMP,
    CHECK (sender_id <> receiver_id)
);

REVOKE ALL ON nexus_payment.payment_receipts FROM PUBLIC;
GRANT INSERT ON nexus_payment.payment_receipts
TO nexus_payment_owner;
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

    INSERT INTO nexus_payment.payment_receipts
        (transaction_id, sender_id, receiver_id, amount)
    VALUES
        (p_tx_id, p_sender, p_receiver, p_amount);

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
COMMIT;