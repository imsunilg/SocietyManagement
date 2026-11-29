-- Billing, late fees, payments, receipts and ledger.

CREATE OR REPLACE FUNCTION fn_bill_status(p_amount numeric, p_late numeric, p_paid numeric, p_due date) RETURNS text
LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN p_paid >= p_amount + p_late THEN 'paid'
                WHEN p_paid > 0 THEN 'partially_paid'
                WHEN p_due < current_date THEN 'overdue'
                ELSE 'pending' END;
$$;

-- Allocates the unallocated part of a successful payment: chosen bill first, then oldest unpaid.
CREATE OR REPLACE FUNCTION fn_payment_allocate(p_payment bigint) RETURNS void LANGUAGE plpgsql AS $$
DECLARE
    p payments%ROWTYPE;
    b maintenance_bills%ROWTYPE;
    v_left numeric;
    v_take numeric;
BEGIN
    SELECT * INTO p FROM payments WHERE id = p_payment AND status = 'success' FOR UPDATE;
    IF NOT FOUND THEN RETURN; END IF;
    v_left := p.amount - COALESCE((SELECT sum(amount) FROM payment_allocations WHERE payment_id = p.id), 0);

    FOR b IN SELECT * FROM maintenance_bills
              WHERE flat_id = p.flat_id AND status NOT IN ('paid','cancelled') AND deleted_at IS NULL
              ORDER BY COALESCE(id = p.bill_id, false) DESC, period_month, id FOR UPDATE
    LOOP
        EXIT WHEN v_left <= 0;
        v_take := LEAST(v_left, b.amount + b.late_fee - b.paid_amount);
        CONTINUE WHEN v_take <= 0;
        INSERT INTO payment_allocations (society_id, payment_id, bill_id, amount) VALUES (p.society_id, p.id, b.id, v_take);
        UPDATE maintenance_bills SET paid_amount = paid_amount + v_take,
               status = fn_bill_status(amount, late_fee, paid_amount + v_take, due_date)
         WHERE id = b.id;
        v_left := v_left - v_take;
    END LOOP;
END $$;

CREATE OR REPLACE FUNCTION fn_payment_success(p_payment bigint, p_approver bigint DEFAULT NULL) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE p payments%ROWTYPE;
BEGIN
    SELECT * INTO p FROM payments WHERE id = p_payment FOR UPDATE;
    UPDATE payments SET status = 'success',
           receipt_no = COALESCE(receipt_no, 'R-' || to_char(now(), 'YYYY') || '-' || lpad(fn_next_number(p.society_id, 'receipt')::text, 4, '0')),
           approved_by = p_approver, approved_at = CASE WHEN p_approver IS NULL THEN NULL ELSE now() END
     WHERE id = p_payment;
    PERFORM fn_payment_allocate(p_payment);
    PERFORM fn_notify(p.society_id, fn_flat_users(p.flat_id), 'Payment received',
        'Rs ' || p.amount || ' has been received. Your receipt is ready.', 'payment', '/receipts');
END $$;

CREATE OR REPLACE FUNCTION fn_bill_generate(p_ctx jsonb, p_data jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    v_month date := date_trunc('month', (p_data->>'period_month')::date)::date;
    v_due date := (p_data->>'due_date')::date;
    v_variable jsonb := COALESCE(p_data->'variable', '[]');  -- [{flat_id (optional), billing_head_id, amount}]
    v_cycle bigint;
    fl flats%ROWTYPE;
    h billing_heads%ROWTYPE;
    v_amt numeric;
    v_total numeric;
    v_bill bigint;
    v_count int := 0;
    v_sum numeric := 0;
    c record;
    p record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    PERFORM fn_require_society(a.sid);
    IF v_due < v_month THEN
        RAISE EXCEPTION 'The due date cannot be before the billing month.' USING ERRCODE = 'SC400';
    END IF;

    INSERT INTO bill_cycles (society_id, period_month, due_date, generated_by) VALUES (a.sid, v_month, v_due, a.uid)
    ON CONFLICT (society_id, period_month) DO UPDATE SET due_date = excluded.due_date
    RETURNING id INTO v_cycle;

    FOR fl IN SELECT * FROM flats WHERE society_id = a.sid AND deleted_at IS NULL
               AND (NULLIF(p_data->>'building_id', '') IS NULL OR building_id = (p_data->>'building_id')::bigint)
               AND NOT EXISTS (SELECT 1 FROM maintenance_bills m WHERE m.flat_id = flats.id AND m.period_month = v_month AND m.status <> 'cancelled')
             ORDER BY flat_no
    LOOP
        v_total := 0;
        INSERT INTO maintenance_bills (society_id, flat_id, cycle_id, bill_no, period_month, due_date, amount)
        VALUES (a.sid, fl.id, v_cycle,
                'B-' || to_char(v_month, 'YYYYMM') || '-' || lpad(fn_next_number(a.sid, 'bill')::text, 5, '0'),
                v_month, v_due, 0) RETURNING id INTO v_bill;

        FOR h IN SELECT * FROM billing_heads WHERE society_id = a.sid AND is_active AND deleted_at IS NULL ORDER BY id LOOP
            -- precedence: value entered for this run, flat specific charge, flat override of the main charge, head default
            SELECT sum((x->>'amount')::numeric) INTO v_amt FROM jsonb_array_elements(v_variable) x
             WHERE (x->>'billing_head_id')::bigint = h.id AND (x->>'flat_id' IS NULL OR (x->>'flat_id')::bigint = fl.id);
            IF v_amt IS NULL THEN
                SELECT amount INTO v_amt FROM flat_charges WHERE flat_id = fl.id AND billing_head_id = h.id AND deleted_at IS NULL;
            END IF;
            IF v_amt IS NULL AND fl.maintenance_amount IS NOT NULL
               AND h.id = (SELECT min(id) FROM billing_heads WHERE society_id = a.sid AND charge_type = 'fixed' AND is_active AND deleted_at IS NULL) THEN
                v_amt := fl.maintenance_amount;
            END IF;
            IF v_amt IS NULL THEN
                v_amt := CASE h.charge_type WHEN 'fixed' THEN h.amount
                              WHEN 'per_sqft' THEN round(h.amount * COALESCE(fl.area_sqft, 0), 2) ELSE h.amount END;
            END IF;
            IF v_amt > 0 THEN
                INSERT INTO bill_items (society_id, bill_id, billing_head_id, description, amount) VALUES (a.sid, v_bill, h.id, h.name, v_amt);
                v_total := v_total + v_amt;
            END IF;
        END LOOP;

        -- approved but unpaid amenity fees are collected with the maintenance bill
        SELECT sum(fee) INTO v_amt FROM amenity_bookings WHERE flat_id = fl.id AND status IN ('approved','completed') AND NOT fee_paid AND fee > 0;
        IF v_amt > 0 THEN
            INSERT INTO bill_items (society_id, bill_id, description, amount) VALUES (a.sid, v_bill, 'Amenity booking fees', v_amt);
            UPDATE amenity_bookings SET fee_paid = true WHERE flat_id = fl.id AND status IN ('approved','completed') AND NOT fee_paid AND fee > 0;
            v_total := v_total + v_amt;
        END IF;

        IF v_total = 0 THEN
            DELETE FROM maintenance_bills WHERE id = v_bill;
            CONTINUE;
        END IF;
        UPDATE maintenance_bills SET amount = v_total, status = fn_bill_status(v_total, 0, 0, v_due) WHERE id = v_bill;
        v_count := v_count + 1;
        v_sum := v_sum + v_total;

        -- use any advance credit of this flat
        FOR p IN SELECT id FROM payments y WHERE y.flat_id = fl.id AND y.status = 'success'
                  AND y.amount > COALESCE((SELECT sum(amount) FROM payment_allocations z WHERE z.payment_id = y.id), 0) ORDER BY paid_at
        LOOP PERFORM fn_payment_allocate(p.id); END LOOP;

        PERFORM fn_notify(a.sid, fn_flat_users(fl.id), 'Maintenance bill for ' || to_char(v_month, 'Mon YYYY'),
            'Rs ' || v_total || ' is due on ' || to_char(v_due, 'DD Mon YYYY') || '.', 'bill', '/bills');
    END LOOP;

    IF v_count = 0 THEN
        RAISE EXCEPTION 'No new bills to generate: every selected flat already has a bill for this month.' USING ERRCODE = 'SC409';
    END IF;
    UPDATE bill_cycles c2 SET bills_count = s.n, total_amount = s.t
      FROM (SELECT count(*) n, COALESCE(sum(amount), 0) t FROM maintenance_bills WHERE cycle_id = v_cycle AND status <> 'cancelled') s
     WHERE c2.id = v_cycle;
    PERFORM fn_audit(p_ctx, a.sid, 'generate', 'bill_cycles', v_cycle, jsonb_build_object('bills', v_count, 'amount', v_sum, 'month', v_month));
    RETURN jsonb_build_object('cycle_id', v_cycle, 'bills_created', v_count, 'total_amount', v_sum);
END $$;

CREATE OR REPLACE FUNCTION fn_bill_detail(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE v jsonb;
BEGIN
    v := fn_crud_get(p_ctx, 'bills', p_id);  -- enforces visibility
    RETURN v || jsonb_build_object(
        'items', (SELECT COALESCE(jsonb_agg(jsonb_build_object('description', description, 'amount', amount) ORDER BY id), '[]')
                    FROM bill_items WHERE bill_id = p_id),
        'payments', (SELECT COALESCE(jsonb_agg(jsonb_build_object('payment_id', p.id, 'receipt_no', p.receipt_no, 'method', p.method,
                        'amount', x.amount, 'paid_at', p.paid_at) ORDER BY x.id), '[]')
                    FROM payment_allocations x JOIN payments p ON p.id = x.payment_id WHERE x.bill_id = p_id));
END $$;

CREATE OR REPLACE FUNCTION fn_bill_cancel(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; b maintenance_bills%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO b FROM maintenance_bills WHERE id = p_id AND society_id = a.sid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found.' USING ERRCODE = 'SC404'; END IF;
    IF b.paid_amount > 0 THEN RAISE EXCEPTION 'A bill with payments cannot be cancelled.' USING ERRCODE = 'SC409'; END IF;
    UPDATE maintenance_bills SET status = 'cancelled' WHERE id = p_id;
    PERFORM fn_audit(p_ctx, a.sid, 'cancel', 'bills', p_id);
    RETURN jsonb_build_object('id', p_id, 'status', 'cancelled');
END $$;

CREATE OR REPLACE FUNCTION fn_bill_waive_late_fee(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; b maintenance_bills%ROWTYPE; v_late numeric;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO b FROM maintenance_bills WHERE id = p_id AND society_id = a.sid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Bill not found.' USING ERRCODE = 'SC404'; END IF;
    IF b.late_fee = 0 OR b.paid_amount >= b.amount + b.late_fee THEN
        RAISE EXCEPTION 'There is no unpaid late fee on this bill.' USING ERRCODE = 'SC409';
    END IF;
    v_late := GREATEST(b.paid_amount - b.amount, 0);
    -- the waiver is remembered through the audit trail so the job does not apply the fee again
    UPDATE maintenance_bills SET late_fee = v_late,
           status = fn_bill_status(amount, v_late, paid_amount, due_date) WHERE id = p_id;
    PERFORM fn_audit(p_ctx, a.sid, 'waive_late_fee', 'bills', p_id, jsonb_build_object('waived', b.late_fee - v_late));
    RETURN jsonb_build_object('id', p_id, 'waived', b.late_fee - v_late);
END $$;

-- Marks overdue bills and applies the society late fee once per bill.
CREATE OR REPLACE FUNCTION fn_bills_apply_late_fees(p_sid bigint DEFAULT NULL) RETURNS int LANGUAGE plpgsql AS $$
DECLARE v_count int;
BEGIN
    UPDATE maintenance_bills SET status = 'overdue'
     WHERE status = 'pending' AND due_date < current_date AND (p_sid IS NULL OR society_id = p_sid);

    UPDATE maintenance_bills m
       SET late_fee = CASE s.late_fee_type WHEN 'flat' THEN s.late_fee_value
                           ELSE round(m.amount * s.late_fee_value / 100, 2) END
      FROM societies s
     WHERE s.id = m.society_id AND s.late_fee_type <> 'none' AND s.late_fee_value > 0
       AND m.status IN ('overdue','partially_paid') AND m.late_fee = 0
       AND m.due_date + s.grace_days < current_date AND (p_sid IS NULL OR m.society_id = p_sid)
       AND NOT EXISTS (SELECT 1 FROM audit_logs l WHERE l.entity = 'bills' AND l.action = 'waive_late_fee' AND l.entity_id = m.id);
    GET DIAGNOSTICS v_count = ROW_COUNT;
    RETURN v_count;
END $$;

CREATE OR REPLACE FUNCTION fn_bill_send_reminders(p_ctx jsonb, p_bill bigint DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; b record; n int := 0;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    PERFORM fn_bills_apply_late_fees(a.sid);
    FOR b IN SELECT * FROM maintenance_bills WHERE society_id = a.sid AND status IN ('pending','overdue','partially_paid')
              AND (p_bill IS NULL OR id = p_bill) AND (p_bill IS NOT NULL OR last_reminder_at IS NULL OR last_reminder_at < now() - interval '1 day')
    LOOP
        PERFORM fn_notify(a.sid, fn_flat_users(b.flat_id), 'Payment reminder',
            'Rs ' || (b.amount + b.late_fee - b.paid_amount) || ' for ' || to_char(b.period_month, 'Mon YYYY') || ' was due on ' || to_char(b.due_date, 'DD Mon YYYY') || '.',
            'reminder', '/bills');
        UPDATE maintenance_bills SET last_reminder_at = now() WHERE id = b.id;
        n := n + 1;
    END LOOP;
    PERFORM fn_audit(p_ctx, a.sid, 'send_reminders', 'bills', p_bill, jsonb_build_object('count', n));
    RETURN jsonb_build_object('reminded', n);
END $$;

CREATE OR REPLACE FUNCTION fn_flat_outstanding(p_flat bigint) RETURNS numeric LANGUAGE sql STABLE AS $$
    SELECT COALESCE(sum(amount + late_fee - paid_amount), 0) FROM maintenance_bills
     WHERE flat_id = p_flat AND status NOT IN ('paid','cancelled') AND deleted_at IS NULL;
$$;

-- Flat the caller may pay or record payments for.
CREATE OR REPLACE FUNCTION fn_payment_flat(p_ctx jsonb, p_flat bigint, p_bill bigint) RETURNS bigint LANGUAGE plpgsql STABLE AS $$
DECLARE a record; v_flat bigint := p_flat;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    IF p_bill IS NOT NULL THEN
        SELECT flat_id INTO v_flat FROM maintenance_bills WHERE id = p_bill AND society_id = a.sid AND status NOT IN ('paid','cancelled');
        IF v_flat IS NULL THEN RAISE EXCEPTION 'This bill is not open for payment.' USING ERRCODE = 'SC409'; END IF;
    END IF;
    v_flat := COALESCE(v_flat, a.flat_ids[1]);
    IF v_flat IS NULL OR NOT EXISTS (SELECT 1 FROM flats WHERE id = v_flat AND society_id = a.sid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'Select a valid flat.' USING ERRCODE = 'SC400';
    END IF;
    IF a.role <> 'admin' AND NOT (v_flat = ANY (a.flat_ids)) THEN
        RAISE EXCEPTION 'You can only pay for your own flat.' USING ERRCODE = 'SC403';
    END IF;
    RETURN v_flat;
END $$;

CREATE OR REPLACE FUNCTION fn_payment_create_order(p_ctx jsonb, p_flat bigint, p_bill bigint, p_amount numeric) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; v_flat bigint; v_due numeric; v_id bigint; v_amount numeric;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    v_flat := fn_payment_flat(p_ctx, p_flat, p_bill);
    v_due := fn_flat_outstanding(v_flat);
    v_amount := COALESCE(p_amount,
        (SELECT amount + late_fee - paid_amount FROM maintenance_bills WHERE id = p_bill), v_due);
    IF v_due <= 0 THEN RAISE EXCEPTION 'There is nothing to pay.' USING ERRCODE = 'SC409'; END IF;
    IF v_amount < 1 OR v_amount > v_due THEN
        RAISE EXCEPTION 'Amount must be between 1 and %.', v_due USING ERRCODE = 'SC400';
    END IF;
    INSERT INTO payments (society_id, flat_id, bill_id, user_id, amount, method, status)
    VALUES (a.sid, v_flat, p_bill, a.uid, v_amount, 'razorpay', 'created') RETURNING id INTO v_id;
    RETURN jsonb_build_object('payment_id', v_id, 'amount', v_amount,
        'flat_no', (SELECT flat_no FROM flats WHERE id = v_flat),
        'payer', (SELECT jsonb_build_object('name', full_name, 'email', email, 'phone', phone) FROM users WHERE id = a.uid),
        'society_name', (SELECT name FROM societies WHERE id = a.sid));
END $$;

CREATE OR REPLACE FUNCTION fn_payment_attach_order(p_payment bigint, p_order text) RETURNS jsonb LANGUAGE sql AS $$
    UPDATE payments SET gateway_order_id = p_order WHERE id = p_payment AND status = 'created';
    SELECT 'true'::jsonb;
$$;

CREATE OR REPLACE FUNCTION fn_payment_for_order(p_ctx jsonb, p_order text) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; p payments%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO p FROM payments WHERE gateway_order_id = p_order AND society_id = a.sid;
    IF NOT FOUND OR (a.role <> 'admin' AND p.user_id <> a.uid) THEN
        RAISE EXCEPTION 'Payment order not found.' USING ERRCODE = 'SC404';
    END IF;
    RETURN jsonb_build_object('id', p.id, 'amount', p.amount, 'status', p.status);
END $$;

-- Called only after the API has verified the gateway signature. Safe to call more than once.
CREATE OR REPLACE FUNCTION fn_payment_gateway_success(p_order text, p_gateway_payment text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE p payments%ROWTYPE;
BEGIN
    SELECT * INTO p FROM payments WHERE gateway_order_id = p_order FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment order not found.' USING ERRCODE = 'SC404'; END IF;
    IF p.status <> 'success' THEN
        UPDATE payments SET gateway_payment_id = p_gateway_payment, reference_no = p_gateway_payment, paid_at = now() WHERE id = p.id;
        PERFORM fn_payment_success(p.id);
        INSERT INTO audit_logs (society_id, user_id, action, entity, entity_id, details)
        VALUES (p.society_id, p.user_id, 'gateway_success', 'payments', p.id, jsonb_build_object('order', p_order, 'amount', p.amount));
    END IF;
    RETURN (SELECT jsonb_build_object('payment_id', id, 'receipt_no', receipt_no, 'amount', amount, 'status', status) FROM payments WHERE id = p.id);
END $$;

CREATE OR REPLACE FUNCTION fn_payment_gateway_failed(p_order text, p_reason text) RETURNS jsonb LANGUAGE sql AS $$
    UPDATE payments SET status = 'failed', rejection_reason = left(p_reason, 300) WHERE gateway_order_id = p_order AND status = 'created';
    SELECT 'true'::jsonb;
$$;

-- UPI / bank transfer / cash / cheque. Residents' entries wait for approval; an administrator may post directly.
CREATE OR REPLACE FUNCTION fn_payment_record_manual(p_ctx jsonb, p_data jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record; v_flat bigint; v_id bigint;
    v_bill bigint := NULLIF(p_data->>'bill_id', '')::bigint;
    v_proof bigint := NULLIF(p_data->>'proof_file_id', '')::bigint;
    v_direct boolean;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'resident', 'committee');
    v_flat := fn_payment_flat(p_ctx, NULLIF(p_data->>'flat_id', '')::bigint, v_bill);
    PERFORM fn_check_refs('payments', jsonb_strip_nulls(jsonb_build_object('proof_file_id', v_proof)), a.sid, a.uid, a.role);
    IF a.role <> 'admin' AND p_data->>'method' <> 'cash' AND COALESCE(p_data->>'reference_no', '') = '' THEN
        RAISE EXCEPTION 'Enter the transaction reference number.' USING ERRCODE = 'SC400';
    END IF;
    IF COALESCE(p_data->>'reference_no', '') <> '' AND EXISTS (SELECT 1 FROM payments WHERE society_id = a.sid
          AND reference_no = p_data->>'reference_no' AND method = p_data->>'method' AND status IN ('success','pending_approval')) THEN
        RAISE EXCEPTION 'A payment with this reference number is already recorded.' USING ERRCODE = 'SC409';
    END IF;
    v_direct := a.role = 'admin' AND COALESCE((p_data->>'approve_now')::boolean, false);

    INSERT INTO payments (society_id, flat_id, bill_id, user_id, amount, method, status, reference_no, proof_file_id, notes, paid_at)
    VALUES (a.sid, v_flat, v_bill, CASE WHEN a.role = 'admin' THEN NULL ELSE a.uid END, (p_data->>'amount')::numeric,
            p_data->>'method', 'pending_approval', NULLIF(p_data->>'reference_no', ''), v_proof, p_data->>'notes',
            COALESCE(NULLIF(p_data->>'paid_at', '')::timestamptz, now()))
    RETURNING id INTO v_id;

    IF v_direct THEN
        PERFORM fn_payment_success(v_id, a.uid);
    ELSE
        PERFORM fn_notify(a.sid, fn_role_users(a.sid, 'admin'), 'Payment waiting for approval',
            'Rs ' || (p_data->>'amount') || ' from flat ' || (SELECT flat_no FROM flats WHERE id = v_flat), 'payment', '/approvals');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'record', 'payments', v_id, p_data);
    RETURN (SELECT jsonb_build_object('payment_id', id, 'status', status, 'receipt_no', receipt_no) FROM payments WHERE id = v_id);
END $$;

CREATE OR REPLACE FUNCTION fn_payment_decide(p_ctx jsonb, p_id bigint, p_decision text, p_reason text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; p payments%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO p FROM payments WHERE id = p_id AND society_id = a.sid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Payment not found.' USING ERRCODE = 'SC404'; END IF;
    IF p.status <> 'pending_approval' THEN RAISE EXCEPTION 'This payment has already been processed.' USING ERRCODE = 'SC409'; END IF;
    IF p_decision = 'approve' THEN
        PERFORM fn_payment_success(p_id, a.uid);
    ELSE
        IF COALESCE(trim(p_reason), '') = '' THEN RAISE EXCEPTION 'Give a reason for rejecting.' USING ERRCODE = 'SC400'; END IF;
        UPDATE payments SET status = 'rejected', rejection_reason = p_reason, approved_by = a.uid, approved_at = now() WHERE id = p_id;
        PERFORM fn_notify(a.sid, fn_flat_users(p.flat_id), 'Payment rejected', 'Rs ' || p.amount || ': ' || p_reason, 'payment', '/receipts');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_decision, 'payments', p_id, jsonb_build_object('reason', p_reason, 'amount', p.amount));
    RETURN (SELECT jsonb_build_object('payment_id', id, 'status', status, 'receipt_no', receipt_no) FROM payments WHERE id = p_id);
END $$;

CREATE OR REPLACE FUNCTION fn_payment_summary(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    RETURN (SELECT jsonb_build_object(
        'pending', count(*) FILTER (WHERE status = 'pending_approval'),
        'pending_amount', COALESCE(sum(amount) FILTER (WHERE status = 'pending_approval'), 0),
        'missing_proof', count(*) FILTER (WHERE status = 'pending_approval' AND proof_file_id IS NULL AND method <> 'cash'),
        'approved_today', count(*) FILTER (WHERE status = 'success' AND approved_at::date = current_date),
        'approved_today_amount', COALESCE(sum(amount) FILTER (WHERE status = 'success' AND approved_at::date = current_date), 0),
        'rejected_month', count(*) FILTER (WHERE status = 'rejected' AND approved_at >= date_trunc('month', now())))
      FROM payments WHERE society_id = a.sid AND deleted_at IS NULL);
END $$;

CREATE OR REPLACE FUNCTION fn_payment_receipt(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE v jsonb;
BEGIN
    v := fn_crud_get(p_ctx, 'receipts', p_id);
    RETURN v || jsonb_build_object(
        'society', (SELECT jsonb_build_object('name', s.name, 'registration_no', s.registration_no, 'address', s.address,
                        'city', s.city, 'pincode', s.pincode, 'phone', s.contact_phone, 'email', s.contact_email)
                      FROM societies s WHERE s.id = (v->>'society_id')::bigint),
        'allocations', (SELECT COALESCE(jsonb_agg(jsonb_build_object('bill_no', m.bill_no, 'period', to_char(m.period_month, 'Mon YYYY'),
                        'amount', x.amount) ORDER BY m.period_month), '[]')
                      FROM payment_allocations x JOIN maintenance_bills m ON m.id = x.bill_id WHERE x.payment_id = p_id));
END $$;

CREATE OR REPLACE FUNCTION fn_flat_ledger(p_ctx jsonb, p_flat bigint DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; v_flat bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    v_flat := COALESCE(p_flat, a.flat_ids[1]);
    IF v_flat IS NULL THEN RAISE EXCEPTION 'Select a flat.' USING ERRCODE = 'SC400'; END IF;
    IF NOT EXISTS (SELECT 1 FROM flats WHERE id = v_flat AND society_id = a.sid)
       OR (a.role NOT IN ('admin','committee') AND NOT (v_flat = ANY (a.flat_ids))) THEN
        RAISE EXCEPTION 'You cannot view this ledger.' USING ERRCODE = 'SC403';
    END IF;
    RETURN (
        WITH entries AS (
            SELECT m.created_at AS at, m.period_month AS entry_date, 'Bill ' || m.bill_no || ' (' || to_char(m.period_month, 'Mon YYYY') || ')' AS particulars,
                   m.amount + m.late_fee AS debit, 0::numeric AS credit, 1 AS ord, m.id
              FROM maintenance_bills m WHERE m.flat_id = v_flat AND m.status <> 'cancelled' AND m.deleted_at IS NULL
            UNION ALL
            SELECT p.paid_at, p.paid_at::date, 'Receipt ' || p.receipt_no || ' (' || replace(p.method, '_', ' ') || ')', 0, p.amount, 2, p.id
              FROM payments p WHERE p.flat_id = v_flat AND p.status = 'success' AND p.deleted_at IS NULL),
        running AS (
            SELECT entry_date, particulars, debit, credit,
                   sum(debit - credit) OVER (ORDER BY entry_date, ord, id) AS balance, ord, id FROM entries)
        SELECT jsonb_build_object(
            'flat', (SELECT jsonb_build_object('id', f.id, 'flat_no', f.flat_no, 'building_name', b.name)
                       FROM flats f JOIN buildings b ON b.id = f.building_id WHERE f.id = v_flat),
            'entries', COALESCE((SELECT jsonb_agg(jsonb_build_object('date', entry_date, 'particulars', particulars, 'debit', debit,
                           'credit', credit, 'balance', balance) ORDER BY entry_date, ord, id) FROM running), '[]'),
            'total_debit', COALESCE((SELECT sum(debit) FROM entries), 0),
            'total_credit', COALESCE((SELECT sum(credit) FROM entries), 0),
            'balance', COALESCE((SELECT sum(debit - credit) FROM entries), 0)));
END $$;
