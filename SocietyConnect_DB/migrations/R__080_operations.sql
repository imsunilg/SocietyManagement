-- Complaints, visitors, domestic help, amenities, staff, expenses, parking and SOS workflows.

-- ------------------------------------------------------------ complaints
CREATE OR REPLACE FUNCTION fn_complaint_detail(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; v jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    v := fn_crud_get(p_ctx, 'complaints', p_id);
    RETURN v || jsonb_build_object(
        'attachments', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', x.id, 'file_id', x.file_id, 'name', f.original_name, 'mime', f.mime) ORDER BY x.id), '[]')
                          FROM complaint_attachments x JOIN files f ON f.id = x.file_id WHERE x.complaint_id = p_id),
        'timeline', (SELECT COALESCE(jsonb_agg(jsonb_build_object('status', c.status, 'comment', c.comment, 'is_internal', c.is_internal,
                            'by', u.full_name, 'by_role', u.role_code, 'at', c.created_at) ORDER BY c.created_at, c.id), '[]')
                       FROM complaint_updates c LEFT JOIN users u ON u.id = c.user_id
                      WHERE c.complaint_id = p_id AND (NOT c.is_internal OR a.role IN ('admin','committee'))));
END $$;

CREATE OR REPLACE FUNCTION fn_complaint_attach(p_ctx jsonb, p_id bigint, p_file bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; c jsonb;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    c := fn_crud_get(p_ctx, 'complaints', p_id);
    IF a.role <> 'admin' AND NOT (c->>'_writable')::boolean THEN
        RAISE EXCEPTION 'You cannot add files to this complaint.' USING ERRCODE = 'SC403';
    END IF;
    PERFORM fn_check_refs('complaint_attachments', jsonb_build_object('file_id', p_file), a.sid, a.uid, a.role);
    IF (SELECT count(*) FROM complaint_attachments WHERE complaint_id = p_id) >= 5 THEN
        RAISE EXCEPTION 'A complaint can have at most 5 attachments.' USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO complaint_attachments (society_id, complaint_id, file_id) VALUES (a.sid, p_id, p_file);
    RETURN fn_complaint_detail(p_ctx, p_id);
END $$;

-- Single entry point for the status workflow.
CREATE OR REPLACE FUNCTION fn_complaint_action(p_ctx jsonb, p_id bigint, p_action text, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE
    a record; c complaints%ROWTYPE;
    v_new text;
    v_comment text := NULLIF(trim(p_data->>'comment'), '');
    v_staff bigint := NULLIF(p_data->>'staff_id', '')::bigint;
    v_rating int := NULLIF(p_data->>'rating', '')::int;
    v_internal boolean := COALESCE((p_data->>'is_internal')::boolean, false);
    v_mine boolean;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_crud_get(p_ctx, 'complaints', p_id);  -- visibility
    SELECT * INTO c FROM complaints WHERE id = p_id FOR UPDATE;
    v_mine := COALESCE(c.flat_id = ANY (a.flat_ids), false) OR c.raised_by = a.uid;

    IF p_action IN ('review','assign','start','resolve','reject') THEN
        PERFORM fn_require(a.role, 'admin');
    ELSIF p_action IN ('reopen','rate') AND NOT (v_mine OR a.role = 'admin') THEN
        RAISE EXCEPTION 'Only the person who raised the complaint can do this.' USING ERRCODE = 'SC403';
    ELSIF p_action = 'comment' AND NOT (v_mine OR a.role IN ('admin','committee')) THEN
        RAISE EXCEPTION 'You cannot comment on this complaint.' USING ERRCODE = 'SC403';
    END IF;

    IF p_action = 'review' AND c.status IN ('submitted','reopened') THEN v_new := 'under_review';
    ELSIF p_action = 'assign' AND c.status NOT IN ('resolved','rejected') THEN
        IF v_staff IS NULL THEN RAISE EXCEPTION 'Choose a staff member.' USING ERRCODE = 'SC400'; END IF;
        IF NOT EXISTS (SELECT 1 FROM staff WHERE id = v_staff AND society_id = a.sid AND status = 'active' AND deleted_at IS NULL) THEN
            RAISE EXCEPTION 'Selected staff member is not available.' USING ERRCODE = 'SC400';
        END IF;
        v_new := 'assigned';
        UPDATE maintenance_tasks SET status = 'cancelled' WHERE complaint_id = p_id AND status IN ('pending','in_progress') AND staff_id <> v_staff;
        IF NOT EXISTS (SELECT 1 FROM maintenance_tasks WHERE complaint_id = p_id AND staff_id = v_staff AND status IN ('pending','in_progress')) THEN
            INSERT INTO maintenance_tasks (society_id, staff_id, complaint_id, title, description, priority, scheduled_date, due_date)
            VALUES (a.sid, v_staff, p_id, c.ticket_no || ': ' || c.title, c.description, c.priority, current_date, c.due_at::date);
        END IF;
        v_comment := COALESCE(v_comment, 'Assigned to ' || (SELECT full_name FROM staff WHERE id = v_staff));
    ELSIF p_action = 'start' AND c.status IN ('assigned','under_review','reopened','submitted') THEN
        v_new := 'in_progress';
        UPDATE maintenance_tasks SET status = 'in_progress' WHERE complaint_id = p_id AND status = 'pending';
    ELSIF p_action = 'resolve' AND c.status NOT IN ('resolved','rejected') THEN
        IF v_comment IS NULL THEN RAISE EXCEPTION 'Add resolution notes.' USING ERRCODE = 'SC400'; END IF;
        v_new := 'resolved';
        UPDATE maintenance_tasks SET status = 'completed' WHERE complaint_id = p_id AND status IN ('pending','in_progress');
    ELSIF p_action = 'reject' AND c.status NOT IN ('resolved','rejected') THEN
        IF v_comment IS NULL THEN RAISE EXCEPTION 'Give a reason for rejecting.' USING ERRCODE = 'SC400'; END IF;
        v_new := 'rejected';
        UPDATE maintenance_tasks SET status = 'cancelled' WHERE complaint_id = p_id AND status IN ('pending','in_progress');
    ELSIF p_action = 'reopen' AND c.status IN ('resolved','rejected') THEN
        IF v_comment IS NULL THEN RAISE EXCEPTION 'Tell us why you are reopening this.' USING ERRCODE = 'SC400'; END IF;
        v_new := 'reopened';
    ELSIF p_action = 'rate' AND c.status = 'resolved' THEN
        IF v_rating IS NULL OR v_rating NOT BETWEEN 1 AND 5 THEN RAISE EXCEPTION 'Rate from 1 to 5.' USING ERRCODE = 'SC400'; END IF;
        IF NOT v_mine THEN RAISE EXCEPTION 'Only the resident can rate the resolution.' USING ERRCODE = 'SC403'; END IF;
        UPDATE complaints SET rating = v_rating, feedback = v_comment WHERE id = p_id;
        v_comment := 'Rated ' || v_rating || '/5' || COALESCE(': ' || v_comment, '');
    ELSIF p_action = 'comment' THEN
        IF v_comment IS NULL THEN RAISE EXCEPTION 'Write a comment.' USING ERRCODE = 'SC400'; END IF;
        v_internal := v_internal AND a.role IN ('admin','committee');
    ELSE
        RAISE EXCEPTION 'This action is not possible while the complaint is %.', replace(c.status, '_', ' ') USING ERRCODE = 'SC409';
    END IF;

    IF v_new IS NOT NULL THEN
        UPDATE complaints SET status = v_new,
            assigned_staff_id = CASE WHEN p_action = 'assign' THEN v_staff ELSE assigned_staff_id END,
            resolution_notes = CASE WHEN p_action IN ('resolve','reject') THEN v_comment WHEN p_action = 'reopen' THEN NULL ELSE resolution_notes END,
            resolved_at = CASE WHEN p_action = 'resolve' THEN now() WHEN p_action = 'reopen' THEN NULL ELSE resolved_at END,
            rating = CASE WHEN p_action = 'reopen' THEN NULL ELSE rating END
         WHERE id = p_id;
        v_internal := false;
    END IF;

    INSERT INTO complaint_updates (society_id, complaint_id, user_id, status, comment, is_internal)
    VALUES (a.sid, p_id, a.uid, v_new, v_comment, v_internal);

    IF NOT v_internal THEN
        PERFORM fn_notify(a.sid,
            CASE WHEN v_mine AND a.role <> 'admin' THEN fn_role_users(a.sid, 'admin')
                 ELSE COALESCE(fn_flat_users(c.flat_id), '{}') || c.raised_by END,
            'Complaint ' || c.ticket_no || ': ' || replace(COALESCE(v_new, 'new comment'), '_', ' '),
            COALESCE(v_comment, c.title), 'complaint', '/complaints/' || p_id);
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_action, 'complaints', p_id, p_data);
    RETURN fn_complaint_detail(p_ctx, p_id);
END $$;

-- ------------------------------------------------------------ visitors
CREATE OR REPLACE FUNCTION fn_visitor_lock(p_ctx jsonb, p_id bigint) RETURNS visitors LANGUAGE plpgsql AS $$
DECLARE a record; v visitors;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO v FROM visitors x WHERE x.id = p_id AND x.society_id = a.sid AND x.deleted_at IS NULL
        AND (a.role IN ('admin','security') OR x.flat_id = ANY (a.flat_ids)) FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Visitor not found.' USING ERRCODE = 'SC404'; END IF;
    RETURN v;
END $$;

CREATE OR REPLACE FUNCTION fn_visitor_decide(p_ctx jsonb, p_id bigint, p_decision text, p_note text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; v visitors; v_new text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    v := fn_visitor_lock(p_ctx, p_id);
    IF v.status <> 'pending' THEN
        RAISE EXCEPTION 'This request is already %.', replace(v.status, '_', ' ') USING ERRCODE = 'SC409';
    END IF;
    IF a.role = 'security' AND COALESCE(trim(p_note), '') = '' THEN
        RAISE EXCEPTION 'Note how the resident confirmed (for example, by intercom).' USING ERRCODE = 'SC400';
    END IF;
    v_new := CASE p_decision WHEN 'approved' THEN 'approved' ELSE 'rejected' END;
    UPDATE visitors SET status = v_new WHERE id = p_id;
    INSERT INTO visitor_approvals (society_id, visitor_id, decided_by, decision, note) VALUES (a.sid, p_id, a.uid, v_new, p_note);
    INSERT INTO visitor_logs (society_id, visitor_id, action, by_user) VALUES (a.sid, p_id, v_new, a.uid);
    PERFORM fn_notify(a.sid,
        CASE WHEN a.role = 'security' THEN fn_flat_users(v.flat_id) ELSE fn_role_users(a.sid, 'security') END,
        'Visitor ' || v_new, v.name || ' for flat ' || (SELECT flat_no FROM flats WHERE id = v.flat_id), 'visitor',
        CASE WHEN a.role = 'security' THEN '/visitors' ELSE '/gate' END);
    RETURN jsonb_build_object('id', p_id, 'status', v_new);
END $$;

CREATE OR REPLACE FUNCTION fn_visitor_gate(p_ctx jsonb, p_id bigint, p_action text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; v visitors; v_new text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'security', 'admin');
    v := fn_visitor_lock(p_ctx, p_id);
    IF p_action = 'entry' THEN
        IF v.status NOT IN ('approved','pre_approved') THEN
            RAISE EXCEPTION 'Entry is not allowed: the request is %.', replace(v.status, '_', ' ') USING ERRCODE = 'SC409';
        END IF;
        IF v.valid_until < now() THEN
            RAISE EXCEPTION 'This visitor pass has expired.' USING ERRCODE = 'SC409';
        END IF;
        IF v.expected_at > now() + interval '12 hours' THEN
            RAISE EXCEPTION 'This pass is for a later date.' USING ERRCODE = 'SC409';
        END IF;
        v_new := 'inside';
        UPDATE visitors SET status = v_new, entry_at = now() WHERE id = p_id;
    ELSE
        IF v.status <> 'inside' THEN RAISE EXCEPTION 'This visitor is not inside.' USING ERRCODE = 'SC409'; END IF;
        v_new := 'exited';
        UPDATE visitors SET status = v_new, exit_at = now() WHERE id = p_id;
        UPDATE parking_slots SET visitor_id = NULL, status = 'available' WHERE visitor_id = p_id;
    END IF;
    INSERT INTO visitor_logs (society_id, visitor_id, action, by_user) VALUES (a.sid, p_id, p_action, a.uid);
    PERFORM fn_notify(a.sid, fn_flat_users(v.flat_id), CASE p_action WHEN 'entry' THEN 'Visitor entered' ELSE 'Visitor left' END,
        v.name || ' (' || v.purpose || ')', 'visitor', '/visitors');
    RETURN jsonb_build_object('id', p_id, 'status', v_new, 'name', v.name);
END $$;

-- Looks up a visitor pass by QR code or by one-time password.
CREATE OR REPLACE FUNCTION fn_visitor_verify(p_ctx jsonb, p_code text, p_visitor bigint DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; v visitors%ROWTYPE; h domestic_helpers%ROWTYPE; v_code text := upper(trim(p_code)); v_count int;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'security', 'admin');

    IF v_code ~ '^[0-9]{6}$' THEN
        IF p_visitor IS NOT NULL THEN
            SELECT * INTO v FROM visitors WHERE id = p_visitor AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
            IF NOT FOUND THEN RAISE EXCEPTION 'Visitor not found.' USING ERRCODE = 'SC404'; END IF;
            IF v.otp_attempts >= 5 THEN RAISE EXCEPTION 'Too many wrong codes for this visitor. Ask the resident to approve instead.' USING ERRCODE = 'SC409'; END IF;
            IF v.otp <> v_code THEN
                UPDATE visitors SET otp_attempts = otp_attempts + 1 WHERE id = v.id;
                RETURN jsonb_build_object('valid', false, 'message', 'The one-time code does not match.');
            END IF;
        ELSE
            SELECT count(*) INTO v_count FROM visitors WHERE society_id = a.sid AND otp = v_code AND status IN ('pre_approved','approved') AND valid_until >= now() AND deleted_at IS NULL;
            IF v_count <> 1 THEN
                RETURN jsonb_build_object('valid', false, 'message', 'No single active pass matches this code. Scan the QR pass or pick the visitor first.');
            END IF;
            SELECT * INTO v FROM visitors WHERE society_id = a.sid AND otp = v_code AND status IN ('pre_approved','approved') AND valid_until >= now() AND deleted_at IS NULL;
        END IF;
    ELSIF v_code LIKE 'DH%' THEN
        SELECT * INTO h FROM domestic_helpers WHERE society_id = a.sid AND pass_code = v_code AND deleted_at IS NULL;
        IF NOT FOUND THEN RETURN jsonb_build_object('valid', false, 'message', 'Unknown helper pass.'); END IF;
        RETURN jsonb_build_object('valid', h.status = 'active' AND EXISTS (SELECT 1 FROM helper_flats WHERE helper_id = h.id AND status = 'approved'),
            'kind', 'helper',
            'message', CASE WHEN h.status <> 'active' THEN 'This helper is blocked.'
                            WHEN NOT EXISTS (SELECT 1 FROM helper_flats WHERE helper_id = h.id AND status = 'approved') THEN 'No flat currently authorises this helper.'
                            ELSE 'Authorised domestic helper' END,
            'helper', (SELECT to_jsonb(x) - 'flat_id_list' - 'id_proof_last4' - 'address' FROM v_helpers x WHERE x.id = h.id));
    ELSE
        SELECT * INTO v FROM visitors WHERE society_id = a.sid AND pass_code = v_code AND deleted_at IS NULL;
        IF NOT FOUND THEN RETURN jsonb_build_object('valid', false, 'message', 'Unknown visitor pass.'); END IF;
    END IF;

    RETURN jsonb_build_object(
        'valid', v.status IN ('pre_approved','approved') AND v.valid_until >= now(), 'kind', 'visitor',
        'message', CASE WHEN v.status IN ('pre_approved','approved') AND v.valid_until >= now() THEN 'Pass verified'
                        WHEN v.valid_until < now() THEN 'This pass has expired.'
                        ELSE 'Pass status: ' || replace(v.status, '_', ' ') END,
        'visitor', (SELECT to_jsonb(x) - 'otp' FROM v_visitors x WHERE x.id = v.id));
END $$;

-- ------------------------------------------------------------ domestic helpers
CREATE OR REPLACE FUNCTION fn_helper_set_access(p_ctx jsonb, p_helper bigint, p_flat bigint, p_status text) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; v_flat bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'resident', 'committee', 'security');
    v_flat := COALESCE(p_flat, a.flat_ids[1]);
    IF NOT EXISTS (SELECT 1 FROM domestic_helpers WHERE id = p_helper AND society_id = a.sid AND deleted_at IS NULL)
       OR NOT EXISTS (SELECT 1 FROM flats WHERE id = v_flat AND society_id = a.sid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'Select a valid helper and flat.' USING ERRCODE = 'SC400';
    END IF;
    -- security may only request access; residents decide for their own flat
    IF a.role = 'security' AND p_status <> 'pending' THEN
        RAISE EXCEPTION 'Only the resident can approve or revoke access.' USING ERRCODE = 'SC403';
    END IF;
    IF a.role IN ('resident','committee') AND NOT (v_flat = ANY (a.flat_ids)) THEN
        RAISE EXCEPTION 'You can only manage access for your own flat.' USING ERRCODE = 'SC403';
    END IF;
    IF a.role = 'security' AND EXISTS (SELECT 1 FROM helper_flats WHERE helper_id = p_helper AND flat_id = v_flat AND status = 'approved') THEN
        RAISE EXCEPTION 'This helper already has access to the flat.' USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO helper_flats (society_id, helper_id, flat_id, status, approved_by, approved_at, revoked_at)
    VALUES (a.sid, p_helper, v_flat, p_status, CASE WHEN p_status = 'approved' THEN a.uid END,
            CASE WHEN p_status = 'approved' THEN now() END, CASE WHEN p_status = 'revoked' THEN now() END)
    ON CONFLICT (helper_id, flat_id) DO UPDATE SET status = excluded.status,
        approved_by = COALESCE(excluded.approved_by, helper_flats.approved_by),
        approved_at = COALESCE(excluded.approved_at, helper_flats.approved_at), revoked_at = excluded.revoked_at;
    IF p_status = 'pending' THEN
        PERFORM fn_notify(a.sid, fn_flat_users(v_flat), 'Domestic help access request',
            (SELECT full_name FROM domestic_helpers WHERE id = p_helper) || ' needs your approval.', 'helper', '/helpers');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_status, 'helper_flats', p_helper, jsonb_build_object('flat_id', v_flat));
    RETURN jsonb_build_object('helper_id', p_helper, 'flat_id', v_flat, 'status', p_status);
END $$;

CREATE OR REPLACE FUNCTION fn_helper_gate(p_ctx jsonb, p_helper bigint, p_action text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; h domestic_helpers%ROWTYPE; f record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'security', 'admin');
    SELECT * INTO h FROM domestic_helpers WHERE id = p_helper AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Helper not found.' USING ERRCODE = 'SC404'; END IF;
    IF p_action = 'entry' THEN
        IF h.status <> 'active' THEN RAISE EXCEPTION 'This helper is blocked.' USING ERRCODE = 'SC409'; END IF;
        IF NOT EXISTS (SELECT 1 FROM helper_flats WHERE helper_id = p_helper AND status = 'approved') THEN
            RAISE EXCEPTION 'No flat currently authorises this helper.' USING ERRCODE = 'SC409';
        END IF;
        IF EXISTS (SELECT 1 FROM helper_logs WHERE helper_id = p_helper AND exit_at IS NULL) THEN
            RAISE EXCEPTION 'This helper is already inside.' USING ERRCODE = 'SC409';
        END IF;
        INSERT INTO helper_logs (society_id, helper_id, recorded_by) VALUES (a.sid, p_helper, a.uid);
    ELSE
        UPDATE helper_logs SET exit_at = now() WHERE helper_id = p_helper AND exit_at IS NULL;
        IF NOT FOUND THEN RAISE EXCEPTION 'This helper is not inside.' USING ERRCODE = 'SC409'; END IF;
    END IF;
    FOR f IN SELECT flat_id FROM helper_flats WHERE helper_id = p_helper AND status = 'approved' LOOP
        PERFORM fn_notify(a.sid, fn_flat_users(f.flat_id), h.full_name || CASE p_action WHEN 'entry' THEN ' has entered' ELSE ' has left' END,
            'Recorded at the main gate', 'helper', '/helpers');
    END LOOP;
    RETURN jsonb_build_object('helper_id', p_helper, 'action', p_action, 'name', h.full_name);
END $$;

-- Returns the encrypted identity number to administrators and records the access.
CREATE OR REPLACE FUNCTION fn_helper_id_proof(p_ctx jsonb, p_helper bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; h domestic_helpers%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO h FROM domestic_helpers WHERE id = p_helper AND society_id = a.sid AND deleted_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'Helper not found.' USING ERRCODE = 'SC404'; END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'view_id_proof', 'helpers', p_helper);
    RETURN jsonb_build_object('id_proof_type', h.id_proof_type, 'id_proof_enc', h.id_proof_enc);
END $$;

-- ------------------------------------------------------------ amenities
CREATE OR REPLACE FUNCTION fn_amenity_availability(p_ctx jsonb, p_amenity bigint, p_date date) RETURNS jsonb
LANGUAGE plpgsql STABLE AS $$
DECLARE a record; m amenities%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO m FROM amenities WHERE id = p_amenity AND society_id = a.sid AND deleted_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'Amenity not found.' USING ERRCODE = 'SC404'; END IF;
    RETURN jsonb_build_object('amenity', to_jsonb(m), 'date', p_date,
      'slots', (SELECT COALESCE(jsonb_agg(jsonb_build_object(
                    'start', to_char(s.st, 'HH24:MI'), 'end', to_char(s.en, 'HH24:MI'),
                    'booked', u.booked, 'mine', u.mine,
                    'remaining', CASE WHEN m.is_exclusive THEN CASE WHEN u.booked > 0 THEN 0 ELSE m.capacity END
                                      ELSE GREATEST(m.capacity - u.booked, 0) END,
                    'past', s.st <= now()::timestamp) ORDER BY s.st), '[]')
                FROM (SELECT g AS st, g + make_interval(mins => m.slot_minutes) AS en
                        FROM generate_series(p_date + m.open_time, p_date + m.close_time - make_interval(mins => m.slot_minutes),
                                             make_interval(mins => m.slot_minutes)) g) s
                CROSS JOIN LATERAL (
                    SELECT COALESCE(sum(k.guests), 0) AS booked, COALESCE(bool_or(k.flat_id = ANY (a.flat_ids)), false) AS mine
                      FROM amenity_bookings k WHERE k.amenity_id = m.id AND k.booking_date = p_date AND k.status IN ('pending','approved','completed')
                       AND k.start_time < s.en::time AND k.end_time > s.st::time) u));
END $$;

CREATE OR REPLACE FUNCTION fn_booking_create(p_ctx jsonb, p_data jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record; m amenities%ROWTYPE;
    v_date date := (p_data->>'booking_date')::date;
    v_start time := (p_data->>'start_time')::time;
    v_end time := (p_data->>'end_time')::time;
    v_guests int := COALESCE(NULLIF(p_data->>'guests', '')::int, 1);
    v_flat bigint := NULLIF(p_data->>'flat_id', '')::bigint;
    v_slots numeric; v_used int; v_id bigint; v_status text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'resident', 'committee');
    SELECT * INTO m FROM amenities WHERE id = (p_data->>'amenity_id')::bigint AND society_id = a.sid AND deleted_at IS NULL AND is_active;
    IF NOT FOUND THEN RAISE EXCEPTION 'This amenity is not available.' USING ERRCODE = 'SC404'; END IF;
    v_flat := COALESCE(v_flat, a.flat_ids[1]);
    IF v_flat IS NULL OR NOT EXISTS (SELECT 1 FROM flats WHERE id = v_flat AND society_id = a.sid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'Select a flat for this booking.' USING ERRCODE = 'SC400';
    END IF;
    IF a.role <> 'admin' AND NOT (v_flat = ANY (a.flat_ids)) THEN
        RAISE EXCEPTION 'You can only book for your own flat.' USING ERRCODE = 'SC403';
    END IF;
    IF v_end <= v_start OR v_start < m.open_time OR v_end > m.close_time THEN
        RAISE EXCEPTION 'Choose a time between % and %.', to_char(date '2000-01-01' + m.open_time, 'HH12:MI AM'), to_char(date '2000-01-01' + m.close_time, 'HH12:MI AM') USING ERRCODE = 'SC400';
    END IF;
    v_slots := extract(epoch FROM (v_end - v_start)) / 60 / m.slot_minutes;
    IF v_slots <> floor(v_slots) OR mod((extract(epoch FROM (v_start - m.open_time)) / 60)::numeric, m.slot_minutes) <> 0 THEN
        RAISE EXCEPTION 'Bookings must follow the % minute slots.', m.slot_minutes USING ERRCODE = 'SC400';
    END IF;
    IF v_date + v_start <= now()::timestamp THEN RAISE EXCEPTION 'This time has already passed.' USING ERRCODE = 'SC400'; END IF;
    IF v_date > current_date + m.max_advance_days THEN
        RAISE EXCEPTION 'Bookings open % days in advance.', m.max_advance_days USING ERRCODE = 'SC400';
    END IF;
    IF v_guests < 1 OR v_guests > m.capacity THEN
        RAISE EXCEPTION 'Number of people must be between 1 and %.', m.capacity USING ERRCODE = 'SC400';
    END IF;

    -- serialise bookings of the same amenity and day so two people cannot take the same place
    PERFORM pg_advisory_xact_lock(hashtext('booking:' || m.id || ':' || v_date));

    IF EXISTS (SELECT 1 FROM amenity_bookings WHERE amenity_id = m.id AND booking_date = v_date AND flat_id = v_flat
                AND status IN ('pending','approved') AND start_time < v_end AND end_time > v_start) THEN
        RAISE EXCEPTION 'Your flat already has a booking at this time.' USING ERRCODE = 'SC409';
    END IF;
    IF (SELECT count(*) FROM amenity_bookings WHERE amenity_id = m.id AND flat_id = v_flat AND status IN ('pending','approved','completed')
          AND date_trunc('month', booking_date) = date_trunc('month', v_date)) >= m.max_bookings_per_month THEN
        RAISE EXCEPTION 'Monthly booking limit of % reached for this amenity.', m.max_bookings_per_month USING ERRCODE = 'SC409';
    END IF;
    -- highest simultaneous occupancy within the requested window, checked slot by slot
    SELECT COALESCE(max(used), 0) INTO v_used FROM (
        SELECT (SELECT COALESCE(sum(k.guests), 0) FROM amenity_bookings k WHERE k.amenity_id = m.id AND k.booking_date = v_date
                   AND k.status IN ('pending','approved') AND k.start_time < (g + make_interval(mins => m.slot_minutes))::time AND k.end_time > g::time) AS used
          FROM generate_series(v_date + v_start, v_date + v_end - make_interval(mins => m.slot_minutes), make_interval(mins => m.slot_minutes)) g) x;
    IF (m.is_exclusive AND v_used > 0) THEN
        RAISE EXCEPTION 'This slot is already booked.' USING ERRCODE = 'SC409';
    END IF;
    IF NOT m.is_exclusive AND v_used + v_guests > m.capacity THEN
        RAISE EXCEPTION 'Only % place(s) left in this slot.', GREATEST(m.capacity - v_used, 0) USING ERRCODE = 'SC409';
    END IF;

    v_status := CASE WHEN m.requires_approval AND a.role <> 'admin' THEN 'pending' ELSE 'approved' END;
    INSERT INTO amenity_bookings (society_id, amenity_id, flat_id, user_id, booking_date, start_time, end_time, guests, fee, status, notes)
    VALUES (a.sid, m.id, v_flat, a.uid, v_date, v_start, v_end, v_guests, m.fee_per_slot * v_slots, v_status, p_data->>'notes')
    RETURNING id INTO v_id;
    IF v_status = 'pending' THEN
        PERFORM fn_notify(a.sid, fn_role_users(a.sid, 'admin'), 'Booking needs approval',
            m.name || ' on ' || to_char(v_date, 'DD Mon'), 'booking', '/bookings');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'create', 'bookings', v_id, p_data);
    RETURN jsonb_build_object('id', v_id, 'status', v_status, 'fee', m.fee_per_slot * v_slots);
END $$;

CREATE OR REPLACE FUNCTION fn_booking_action(p_ctx jsonb, p_id bigint, p_action text, p_reason text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; k amenity_bookings%ROWTYPE; m amenities%ROWTYPE; v_new text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO k FROM amenity_bookings WHERE id = p_id AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND OR (a.role NOT IN ('admin') AND NOT (k.flat_id = ANY (a.flat_ids))) THEN
        RAISE EXCEPTION 'Booking not found.' USING ERRCODE = 'SC404';
    END IF;
    SELECT * INTO m FROM amenities WHERE id = k.amenity_id;
    IF p_action IN ('approve','reject') THEN
        PERFORM fn_require(a.role, 'admin');
        IF k.status <> 'pending' THEN RAISE EXCEPTION 'This booking is already %.', k.status USING ERRCODE = 'SC409'; END IF;
        v_new := CASE p_action WHEN 'approve' THEN 'approved' ELSE 'rejected' END;
    ELSE
        IF k.status NOT IN ('pending','approved') THEN RAISE EXCEPTION 'This booking is already %.', k.status USING ERRCODE = 'SC409'; END IF;
        IF a.role <> 'admin' AND k.booking_date + k.start_time < now()::timestamp + make_interval(hours => m.cancel_before_hours) THEN
            RAISE EXCEPTION 'Bookings must be cancelled at least % hours before they start.', m.cancel_before_hours USING ERRCODE = 'SC409';
        END IF;
        IF k.fee_paid THEN RAISE EXCEPTION 'The fee is already billed. Ask the administrator to adjust it.' USING ERRCODE = 'SC409'; END IF;
        v_new := 'cancelled';
    END IF;
    UPDATE amenity_bookings SET status = v_new, decided_by = a.uid, cancel_reason = p_reason WHERE id = p_id;
    PERFORM fn_notify(a.sid, CASE WHEN a.uid = k.user_id THEN fn_role_users(a.sid, 'admin') ELSE ARRAY[k.user_id] END,
        'Booking ' || v_new, m.name || ' on ' || to_char(k.booking_date, 'DD Mon'), 'booking', '/amenities');
    PERFORM fn_audit(p_ctx, a.sid, p_action, 'bookings', p_id, jsonb_build_object('reason', p_reason));
    RETURN jsonb_build_object('id', p_id, 'status', v_new);
END $$;

-- ------------------------------------------------------------ staff
CREATE OR REPLACE FUNCTION fn_attendance_sheet(p_ctx jsonb, p_date date) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security', 'committee');
    RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('staff_id', s.id, 'full_name', s.full_name, 'staff_role', s.staff_role,
                'phone', s.phone, 'shift_start', s.shift_start, 'shift_end', s.shift_end, 'status', t.status,
                'check_in', t.check_in, 'check_out', t.check_out, 'notes', t.notes) ORDER BY s.full_name), '[]')
              FROM staff s LEFT JOIN staff_attendance t ON t.staff_id = s.id AND t.attendance_date = p_date
             WHERE s.society_id = a.sid AND s.deleted_at IS NULL AND s.status = 'active');
END $$;

CREATE OR REPLACE FUNCTION fn_attendance_mark(p_ctx jsonb, p_data jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record;
    v_staff bigint := (p_data->>'staff_id')::bigint;
    v_date date := COALESCE(NULLIF(p_data->>'attendance_date', '')::date, current_date);
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security');
    IF NOT EXISTS (SELECT 1 FROM staff WHERE id = v_staff AND society_id = a.sid AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'Staff member not found.' USING ERRCODE = 'SC404';
    END IF;
    IF v_date > current_date THEN RAISE EXCEPTION 'Attendance cannot be marked for a future date.' USING ERRCODE = 'SC400'; END IF;
    IF a.role = 'security' AND v_date <> current_date THEN
        RAISE EXCEPTION 'The gate can only record attendance for today.' USING ERRCODE = 'SC403';
    END IF;
    INSERT INTO staff_attendance AS t (society_id, staff_id, attendance_date, status, check_in, check_out, notes, marked_by)
    VALUES (a.sid, v_staff, v_date, COALESCE(p_data->>'status', 'present'), NULLIF(p_data->>'check_in', '')::time,
            NULLIF(p_data->>'check_out', '')::time, p_data->>'notes', a.uid)
    ON CONFLICT (staff_id, attendance_date) DO UPDATE SET
        status = excluded.status,
        check_in = CASE WHEN p_data ? 'check_in' THEN excluded.check_in ELSE t.check_in END,
        check_out = CASE WHEN p_data ? 'check_out' THEN excluded.check_out ELSE t.check_out END,
        notes = COALESCE(excluded.notes, t.notes), marked_by = excluded.marked_by;
    RETURN jsonb_build_object('staff_id', v_staff, 'attendance_date', v_date);
END $$;

CREATE OR REPLACE FUNCTION fn_task_set_status(p_ctx jsonb, p_id bigint, p_status text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    UPDATE maintenance_tasks SET status = p_status WHERE id = p_id AND society_id = a.sid AND deleted_at IS NULL;
    IF NOT FOUND THEN RAISE EXCEPTION 'Task not found.' USING ERRCODE = 'SC404'; END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_status, 'tasks', p_id);
    RETURN jsonb_build_object('id', p_id, 'status', p_status);
END $$;

-- ------------------------------------------------------------ expenses
CREATE OR REPLACE FUNCTION fn_expense_action(p_ctx jsonb, p_id bigint, p_action text, p_data jsonb) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; e expenses%ROWTYPE; v_new text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO e FROM expenses WHERE id = p_id AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Expense not found.' USING ERRCODE = 'SC404'; END IF;
    IF p_action IN ('approve','reject') THEN
        PERFORM fn_require(a.role, 'admin', 'committee');
        IF a.role = 'committee' AND NOT e.requires_committee THEN
            RAISE EXCEPTION 'Only large expenses need committee approval.' USING ERRCODE = 'SC403';
        END IF;
        IF a.role = 'admin' AND e.requires_committee AND p_action = 'approve' AND NOT a.is_super THEN
            RAISE EXCEPTION 'This expense is above the approval limit and must be approved by a committee member.' USING ERRCODE = 'SC403';
        END IF;
        IF e.status <> 'pending' THEN RAISE EXCEPTION 'This expense is already %.', e.status USING ERRCODE = 'SC409'; END IF;
        IF p_action = 'reject' AND COALESCE(trim(p_data->>'reason'), '') = '' THEN
            RAISE EXCEPTION 'Give a reason for rejecting.' USING ERRCODE = 'SC400';
        END IF;
        v_new := CASE p_action WHEN 'approve' THEN 'approved' ELSE 'rejected' END;
        UPDATE expenses SET status = v_new, approved_by = a.uid, approved_at = now(), rejection_reason = p_data->>'reason' WHERE id = p_id;
    ELSE
        PERFORM fn_require(a.role, 'admin');
        IF e.status <> 'approved' THEN RAISE EXCEPTION 'Only approved expenses can be paid.' USING ERRCODE = 'SC409'; END IF;
        v_new := 'paid';
        UPDATE expenses SET status = v_new, paid_at = COALESCE(NULLIF(p_data->>'paid_at', '')::date, current_date),
               payment_method = p_data->>'payment_method', payment_ref = p_data->>'payment_ref' WHERE id = p_id;
    END IF;
    IF e.created_by IS NOT NULL AND e.created_by <> a.uid THEN
        PERFORM fn_notify(a.sid, ARRAY[e.created_by], 'Expense ' || v_new, e.title, 'expense', '/expenses');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_action, 'expenses', p_id, p_data);
    RETURN jsonb_build_object('id', p_id, 'status', v_new);
END $$;

-- ------------------------------------------------------------ parking
CREATE OR REPLACE FUNCTION fn_parking_allocate(p_ctx jsonb, p_slot bigint, p_vehicle bigint, p_visitor bigint, p_flat bigint) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; s parking_slots%ROWTYPE; v_vtype text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security');
    SELECT * INTO s FROM parking_slots WHERE id = p_slot AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Parking slot not found.' USING ERRCODE = 'SC404'; END IF;
    IF s.status = 'maintenance' THEN RAISE EXCEPTION 'This slot is under maintenance.' USING ERRCODE = 'SC409'; END IF;
    IF s.vehicle_id IS NOT NULL OR s.visitor_id IS NOT NULL THEN RAISE EXCEPTION 'This slot is occupied.' USING ERRCODE = 'SC409'; END IF;
    IF s.slot_type = 'visitor' THEN
        IF p_visitor IS NULL OR NOT EXISTS (SELECT 1 FROM visitors WHERE id = p_visitor AND society_id = a.sid AND status = 'inside') THEN
            RAISE EXCEPTION 'Choose a visitor who is currently inside.' USING ERRCODE = 'SC400';
        END IF;
        IF EXISTS (SELECT 1 FROM parking_slots WHERE visitor_id = p_visitor AND deleted_at IS NULL) THEN
            RAISE EXCEPTION 'This visitor already has a slot.' USING ERRCODE = 'SC409';
        END IF;
        UPDATE parking_slots SET visitor_id = p_visitor, allocated_at = now() WHERE id = p_slot;
    ELSE
        PERFORM fn_require(a.role, 'admin');
        IF p_vehicle IS NOT NULL THEN
            SELECT vehicle_type INTO v_vtype FROM vehicles WHERE id = p_vehicle AND society_id = a.sid AND deleted_at IS NULL;
            IF v_vtype IS NULL THEN RAISE EXCEPTION 'Vehicle not found.' USING ERRCODE = 'SC400'; END IF;
            IF v_vtype <> s.vehicle_type THEN RAISE EXCEPTION 'This slot is for a % only.', replace(s.vehicle_type, '_', ' ') USING ERRCODE = 'SC400'; END IF;
            UPDATE parking_slots SET vehicle_id = p_vehicle, allocated_at = now() WHERE id = p_slot;
        ELSE
            IF p_flat IS NULL OR NOT EXISTS (SELECT 1 FROM flats WHERE id = p_flat AND society_id = a.sid AND deleted_at IS NULL) THEN
                RAISE EXCEPTION 'Choose a vehicle or a flat.' USING ERRCODE = 'SC400';
            END IF;
            UPDATE parking_slots SET flat_id = p_flat, status = 'reserved', allocated_at = now() WHERE id = p_slot;
        END IF;
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'allocate', 'parking', p_slot, jsonb_build_object('vehicle_id', p_vehicle, 'visitor_id', p_visitor, 'flat_id', p_flat));
    RETURN jsonb_build_object('id', p_slot);
END $$;

CREATE OR REPLACE FUNCTION fn_parking_release(p_ctx jsonb, p_slot bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; s parking_slots%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security');
    SELECT * INTO s FROM parking_slots WHERE id = p_slot AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Parking slot not found.' USING ERRCODE = 'SC404'; END IF;
    IF s.slot_type <> 'visitor' THEN PERFORM fn_require(a.role, 'admin'); END IF;
    UPDATE parking_slots SET vehicle_id = NULL, visitor_id = NULL, flat_id = NULL, status = 'available', allocated_at = NULL WHERE id = p_slot;
    PERFORM fn_audit(p_ctx, a.sid, 'release', 'parking', p_slot);
    RETURN jsonb_build_object('id', p_slot);
END $$;

-- ------------------------------------------------------------ emergency SOS
CREATE OR REPLACE FUNCTION fn_sos_raise(p_ctx jsonb, p_category bigint, p_message text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; v_id bigint; v_cat text; v_flat text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require_society(a.sid);
    SELECT name INTO v_cat FROM emergency_categories WHERE id = p_category AND society_id = a.sid AND is_active AND deleted_at IS NULL;
    IF v_cat IS NULL THEN RAISE EXCEPTION 'Choose the type of emergency.' USING ERRCODE = 'SC400'; END IF;
    SELECT id INTO v_id FROM emergency_alerts WHERE raised_by = a.uid AND category_id = p_category AND status = 'active'
       AND created_at > now() - interval '1 minute';
    IF v_id IS NULL THEN
        INSERT INTO emergency_alerts (society_id, category_id, flat_id, raised_by, message)
        VALUES (a.sid, p_category, a.flat_ids[1], a.uid, p_message) RETURNING id INTO v_id;
        SELECT flat_no INTO v_flat FROM flats WHERE id = a.flat_ids[1];
        PERFORM fn_notify(a.sid, fn_role_users(a.sid, 'admin', 'security', 'committee'),
            'SOS: ' || v_cat || COALESCE(' at flat ' || v_flat, ''),
            fn_user_name(a.uid) || COALESCE(' - ' || NULLIF(p_message, ''), ''), 'sos', '/sos');
        PERFORM fn_audit(p_ctx, a.sid, 'sos', 'alerts', v_id);
    END IF;
    RETURN jsonb_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION fn_sos_update(p_ctx jsonb, p_id bigint, p_action text, p_notes text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; e emergency_alerts%ROWTYPE; v_new text;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO e FROM emergency_alerts WHERE id = p_id AND society_id = a.sid FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Alert not found.' USING ERRCODE = 'SC404'; END IF;
    IF a.role NOT IN ('admin','security') AND NOT (p_action = 'resolve' AND e.raised_by = a.uid) THEN
        RAISE EXCEPTION 'You cannot update this alert.' USING ERRCODE = 'SC403';
    END IF;
    IF e.status = 'resolved' THEN RAISE EXCEPTION 'This alert is already resolved.' USING ERRCODE = 'SC409'; END IF;
    IF p_action = 'acknowledge' THEN
        IF e.status <> 'active' THEN RAISE EXCEPTION 'This alert is already acknowledged.' USING ERRCODE = 'SC409'; END IF;
        v_new := 'acknowledged';
        UPDATE emergency_alerts SET status = v_new, acknowledged_by = a.uid, acknowledged_at = now() WHERE id = p_id;
    ELSE
        v_new := 'resolved';
        UPDATE emergency_alerts SET status = v_new, resolved_by = a.uid, resolved_at = now(), resolution_notes = p_notes WHERE id = p_id;
    END IF;
    IF e.raised_by <> a.uid THEN
        PERFORM fn_notify(a.sid, ARRAY[e.raised_by], 'Your SOS was ' || v_new, 'By ' || fn_user_name(a.uid), 'sos', '/sos');
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, p_action, 'alerts', p_id, jsonb_build_object('notes', p_notes));
    RETURN jsonb_build_object('id', p_id, 'status', v_new);
END $$;
