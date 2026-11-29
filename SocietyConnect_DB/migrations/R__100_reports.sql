-- Dashboards, reports, lookups, search and scheduled jobs.

CREATE OR REPLACE FUNCTION fn_months(p_count int) RETURNS TABLE (m date) LANGUAGE sql STABLE AS $$
    SELECT g::date FROM generate_series(date_trunc('month', now()) - make_interval(months => p_count - 1), date_trunc('month', now()), interval '1 month') g;
$$;

-- Latest billed month (falls back to the current month).
CREATE OR REPLACE FUNCTION fn_current_period(p_sid bigint) RETURNS date LANGUAGE sql STABLE AS $$
    SELECT COALESCE((SELECT max(period_month) FROM bill_cycles WHERE society_id = p_sid AND period_month <= date_trunc('month', now())::date),
                    date_trunc('month', now())::date);
$$;

CREATE OR REPLACE FUNCTION fn_finance_trend(p_sid bigint, p_months int) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT jsonb_agg(jsonb_build_object('month', to_char(x.m, 'Mon'), 'period', x.m,
        'expected', (SELECT COALESCE(sum(amount + late_fee), 0) FROM maintenance_bills b WHERE b.society_id = p_sid AND b.period_month = x.m AND b.status <> 'cancelled'),
        'collected', (SELECT COALESCE(sum(paid_amount), 0) FROM maintenance_bills b WHERE b.society_id = p_sid AND b.period_month = x.m AND b.status <> 'cancelled'),
        'income', (SELECT COALESCE(sum(amount), 0) FROM payments p WHERE p.society_id = p_sid AND p.status = 'success' AND date_trunc('month', p.paid_at)::date = x.m)
                + (SELECT COALESCE(sum(amount), 0) FROM incomes i WHERE i.society_id = p_sid AND i.deleted_at IS NULL AND date_trunc('month', i.income_date)::date = x.m),
        'expense', (SELECT COALESCE(sum(amount), 0) FROM expenses e WHERE e.society_id = p_sid AND e.deleted_at IS NULL AND e.status IN ('approved','paid') AND date_trunc('month', e.expense_date)::date = x.m)
        ) ORDER BY x.m)
      FROM fn_months(p_months) x;
$$;

CREATE OR REPLACE FUNCTION fn_activity(p_sid bigint, p_limit int) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT COALESCE(jsonb_agg(to_jsonb(z) ORDER BY z.at DESC), '[]') FROM (
        SELECT * FROM (
            (SELECT p.created_at AS at, CASE p.status WHEN 'success' THEN 'success' WHEN 'rejected' THEN 'danger' ELSE 'warning' END AS tone,
                    'Payment of Rs ' || p.amount || ' from ' || f.flat_no AS title,
                    replace(p.method, '_', ' ') || ' - ' || replace(p.status, '_', ' ') AS detail,
                    CASE WHEN p.status = 'pending_approval' THEN '/approvals' ELSE '/receipts' END AS link
               FROM payments p JOIN flats f ON f.id = p.flat_id WHERE p.society_id = p_sid AND p.status <> 'created' ORDER BY p.created_at DESC LIMIT p_limit)
            UNION ALL
            (SELECT c.created_at, 'danger', 'Complaint raised: ' || c.title, c.ticket_no || ' - ' || replace(c.category, '_', ' '), '/complaints/' || c.id
               FROM complaints c WHERE c.society_id = p_sid AND c.deleted_at IS NULL ORDER BY c.created_at DESC LIMIT p_limit)
            UNION ALL
            (SELECT a.publish_at, 'info', 'Notice published: ' || a.title, initcap(a.category), '/notices'
               FROM announcements a WHERE a.society_id = p_sid AND a.deleted_at IS NULL AND a.publish_at <= now() ORDER BY a.publish_at DESC LIMIT p_limit)
            UNION ALL
            (SELECT s.allocated_at, 'neutral', 'Parking slot ' || s.slot_no || ' allocated', COALESCE(f.flat_no, 'Visitor'), '/parking'
               FROM parking_slots s LEFT JOIN flats f ON f.id = s.flat_id WHERE s.society_id = p_sid AND s.allocated_at IS NOT NULL AND s.deleted_at IS NULL ORDER BY s.allocated_at DESC LIMIT p_limit)
        ) u ORDER BY at DESC LIMIT p_limit) z;
$$;

CREATE OR REPLACE FUNCTION fn_dashboard_admin(p_sid bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE v_period date := fn_current_period(p_sid);
BEGIN
    RETURN jsonb_build_object(
        'period', v_period,
        'societies', (SELECT count(*) FROM societies WHERE deleted_at IS NULL),
        'buildings', (SELECT count(*) FROM buildings WHERE society_id = p_sid AND deleted_at IS NULL),
        'flats', (SELECT jsonb_build_object('total', count(*), 'occupied', count(*) FILTER (WHERE occupancy_status = 'owner_occupied'),
                    'rented', count(*) FILTER (WHERE occupancy_status = 'rented'), 'vacant', count(*) FILTER (WHERE occupancy_status = 'vacant'))
                    FROM flats WHERE society_id = p_sid AND deleted_at IS NULL),
        'residents', (SELECT jsonb_build_object(
                    'owners', count(*) FILTER (WHERE resident_type = 'owner'), 'tenants', count(*) FILTER (WHERE resident_type = 'tenant'),
                    'family', (SELECT count(*) FROM family_members WHERE society_id = p_sid AND deleted_at IS NULL))
                    FROM residents WHERE society_id = p_sid AND status = 'active' AND deleted_at IS NULL),
        'billing', (SELECT jsonb_build_object('expected', COALESCE(sum(amount + late_fee), 0), 'collected', COALESCE(sum(paid_amount), 0),
                    'bills', count(*), 'paid', count(*) FILTER (WHERE status = 'paid'), 'partial', count(*) FILTER (WHERE status = 'partially_paid'),
                    'unpaid', count(*) FILTER (WHERE status IN ('pending','overdue')))
                    FROM maintenance_bills WHERE society_id = p_sid AND period_month = v_period AND status <> 'cancelled'),
        'outstanding', (SELECT jsonb_build_object('amount', COALESCE(sum(amount + late_fee - paid_amount), 0), 'bills', count(*),
                    'overdue', count(*) FILTER (WHERE due_date < current_date))
                    FROM maintenance_bills WHERE society_id = p_sid AND status NOT IN ('paid','cancelled') AND deleted_at IS NULL),
        'late_fee_month', (SELECT COALESCE(sum(LEAST(late_fee, GREATEST(paid_amount - amount, 0))), 0) FROM maintenance_bills WHERE society_id = p_sid AND updated_at >= date_trunc('month', now())),
        'payments', (SELECT jsonb_build_object('pending', count(*) FILTER (WHERE status = 'pending_approval'),
                    'missing_proof', count(*) FILTER (WHERE status = 'pending_approval' AND proof_file_id IS NULL AND method <> 'cash'))
                    FROM payments WHERE society_id = p_sid),
        'complaints', (SELECT jsonb_build_object('open', count(*) FILTER (WHERE status NOT IN ('resolved','rejected')),
                    'overdue', count(*) FILTER (WHERE status NOT IN ('resolved','rejected') AND due_at < now()))
                    FROM complaints WHERE society_id = p_sid AND deleted_at IS NULL),
        'visitors', (SELECT jsonb_build_object('today', count(*) FILTER (WHERE created_at::date = current_date),
                    'inside', count(*) FILTER (WHERE status = 'inside'), 'pending', count(*) FILTER (WHERE status = 'pending'))
                    FROM visitors WHERE society_id = p_sid AND deleted_at IS NULL),
        'month', (SELECT t->-1 FROM fn_finance_trend(p_sid, 1) t),
        'pending_expenses', (SELECT count(*) FROM expenses WHERE society_id = p_sid AND status = 'pending' AND deleted_at IS NULL),
        'pending_users', (SELECT count(*) FROM users u JOIN user_societies s ON s.user_id = u.id WHERE s.society_id = p_sid AND u.status = 'pending' AND u.deleted_at IS NULL),
        'pending_bookings', (SELECT count(*) FROM amenity_bookings WHERE society_id = p_sid AND status = 'pending' AND booking_date >= current_date),
        'upcoming_bookings', (SELECT count(*) FROM amenity_bookings WHERE society_id = p_sid AND status IN ('pending','approved') AND booking_date >= current_date),
        'renewals', (SELECT count(*) FROM v_tenant_renewals WHERE society_id = p_sid AND days_left <= 30),
        'active_alerts', (SELECT count(*) FROM emergency_alerts WHERE society_id = p_sid AND status <> 'resolved'),
        'trend', fn_finance_trend(p_sid, 6),
        'wings', (SELECT COALESCE(jsonb_agg(jsonb_build_object('name', b.name, 'expected', x.expected, 'collected', x.collected) ORDER BY b.name), '[]')
                    FROM buildings b CROSS JOIN LATERAL (SELECT COALESCE(sum(m.amount + m.late_fee), 0) AS expected, COALESCE(sum(m.paid_amount), 0) AS collected
                        FROM maintenance_bills m JOIN flats f ON f.id = m.flat_id WHERE f.building_id = b.id AND m.period_month = v_period AND m.status <> 'cancelled') x
                   WHERE b.society_id = p_sid AND b.deleted_at IS NULL),
        'activity', fn_activity(p_sid, 6),
        'attention', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (
            (SELECT name || ' contract' AS title, CASE WHEN contract_end_date < current_date THEN 'Expired' ELSE 'Expires in ' || (contract_end_date - current_date) || ' days' END AS detail,
                    'Renew' AS tag, 'warning' AS tone, '/r/vendors' AS link
               FROM vendors WHERE society_id = p_sid AND deleted_at IS NULL AND status = 'active' AND contract_end_date <= current_date + 30 ORDER BY contract_end_date LIMIT 2)
            UNION ALL
            (SELECT 'Tenant agreement, ' || flat_no, 'Renewal due ' || to_char(agreement_end_date, 'DD Mon'), 'Due soon', 'warning', '/r/tenant_renewals'
               FROM v_tenant_renewals WHERE society_id = p_sid AND days_left <= 30 ORDER BY agreement_end_date LIMIT 2)
            UNION ALL
            (SELECT 'Complaint ' || ticket_no || ': ' || title, 'Open for ' || GREATEST(current_date - created_at::date, 0) || ' days', 'Overdue', 'danger', '/complaints/' || id
               FROM complaints WHERE society_id = p_sid AND deleted_at IS NULL AND status NOT IN ('resolved','rejected') AND due_at < now() ORDER BY due_at LIMIT 2)
            UNION ALL
            (SELECT title, to_char(starts_at, 'Dy DD Mon, HH12:MI AM'), 'Upcoming', 'info', '/events'
               FROM events WHERE society_id = p_sid AND deleted_at IS NULL AND status = 'scheduled' AND starts_at > now() ORDER BY starts_at LIMIT 2)) z),
        'announcements', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, title, category, priority, publish_at FROM announcements
                    WHERE society_id = p_sid AND deleted_at IS NULL AND publish_at <= now() ORDER BY publish_at DESC LIMIT 4) z));
END $$;

CREATE OR REPLACE FUNCTION fn_dashboard(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    IF a.sid IS NULL THEN RETURN jsonb_build_object('role', a.role, 'empty', true); END IF;

    IF a.role = 'admin' THEN
        RETURN jsonb_build_object('role', a.role) || fn_dashboard_admin(a.sid);

    ELSIF a.role = 'committee' THEN
        RETURN jsonb_build_object('role', a.role) || fn_dashboard_admin(a.sid) || jsonb_build_object(
            'approvals', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, title, amount, category_name, vendor_name, expense_date, created_by_name
                        FROM v_expenses WHERE society_id = a.sid AND status = 'pending' AND requires_committee ORDER BY expense_date LIMIT 10) z),
            'complaint_stats', (SELECT COALESCE(jsonb_object_agg(status, n), '{}') FROM (SELECT status, count(*) n FROM complaints WHERE society_id = a.sid AND deleted_at IS NULL GROUP BY status) z),
            'open_polls', (SELECT count(*) FROM polls WHERE society_id = a.sid AND deleted_at IS NULL AND closes_at > now()));

    ELSIF a.role = 'security' THEN
        RETURN jsonb_build_object('role', a.role,
            'visitors_today', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND (created_at::date = current_date OR entry_at::date = current_date)),
            'inside', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND status = 'inside' AND deleted_at IS NULL),
            'pending', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND status = 'pending' AND deleted_at IS NULL),
            'staff_in', (SELECT count(*) FROM staff_attendance WHERE society_id = a.sid AND attendance_date = current_date AND check_in IS NOT NULL AND check_out IS NULL),
            'helpers_inside', (SELECT count(*) FROM helper_logs WHERE society_id = a.sid AND exit_at IS NULL),
            'active_alerts', (SELECT count(*) FROM emergency_alerts WHERE society_id = a.sid AND status <> 'resolved'),
            'queue', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (
                        SELECT id, name, purpose, visitor_type, flat_no, status, created_at, entry_at, exit_at, expected_at, vehicle_no FROM v_visitors
                         WHERE society_id = a.sid AND (status IN ('pending','approved','inside')
                                OR (status = 'pre_approved' AND valid_until >= now() AND COALESCE(expected_at, now()) < current_date + 1)
                                OR (status IN ('rejected','exited') AND updated_at::date = current_date))
                         ORDER BY CASE status WHEN 'approved' THEN 0 WHEN 'pending' THEN 1 WHEN 'inside' THEN 2 WHEN 'pre_approved' THEN 3 ELSE 4 END, created_at DESC LIMIT 40) z));

    ELSE
        RETURN jsonb_build_object('role', a.role,
            'flat', (SELECT jsonb_build_object('id', f.id, 'flat_no', f.flat_no, 'floor', f.floor, 'flat_type', f.flat_type, 'area_sqft', f.area_sqft,
                        'building_name', b.name, 'resident_type', r.resident_type)
                       FROM residents r JOIN flats f ON f.id = r.flat_id JOIN buildings b ON b.id = f.building_id
                      WHERE r.user_id = a.uid AND r.society_id = a.sid AND r.status = 'active' AND r.deleted_at IS NULL ORDER BY r.is_primary DESC LIMIT 1),
            'dues', (SELECT jsonb_build_object('outstanding', COALESCE(sum(amount + late_fee - paid_amount), 0), 'bills', count(*),
                        'overdue', count(*) FILTER (WHERE due_date < current_date),
                        'next_due', min(due_date), 'latest_period', max(period_month),
                        'pending_approval', (SELECT COALESCE(sum(amount), 0) FROM payments WHERE flat_id = ANY (a.flat_ids) AND status = 'pending_approval'))
                       FROM maintenance_bills WHERE flat_id = ANY (a.flat_ids) AND status NOT IN ('paid','cancelled') AND deleted_at IS NULL),
            'payments', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, amount, method, status, receipt_no, paid_at FROM payments
                        WHERE flat_id = ANY (a.flat_ids) AND status <> 'created' AND deleted_at IS NULL ORDER BY paid_at DESC LIMIT 4) z),
            'complaints', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, ticket_no, title, status, category, created_at FROM complaints
                        WHERE (flat_id = ANY (a.flat_ids) OR raised_by = a.uid) AND society_id = a.sid AND status NOT IN ('resolved','rejected') AND deleted_at IS NULL ORDER BY created_at DESC LIMIT 4) z),
            'bookings', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, amenity_name, booking_date, start_time, end_time, status FROM v_bookings
                        WHERE flat_id = ANY (a.flat_ids) AND status IN ('pending','approved') AND booking_date >= current_date ORDER BY booking_date, start_time LIMIT 4) z),
            'announcements', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, title, category, priority, publish_at FROM v_announcements
                        WHERE society_id = a.sid AND state = 'live' AND (building_id IS NULL OR building_id = ANY (a.building_ids)) ORDER BY publish_at DESC LIMIT 4) z),
            'visitor_requests', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, name, purpose, visitor_type, phone, flat_no, created_at FROM v_visitors
                        WHERE flat_id = ANY (a.flat_ids) AND status = 'pending' ORDER BY created_at DESC) z),
            'open_polls', (SELECT count(*) FROM polls p WHERE p.society_id = a.sid AND p.deleted_at IS NULL AND p.closes_at > now() AND p.audience <> 'committee'
                        AND NOT EXISTS (SELECT 1 FROM votes v WHERE v.poll_id = p.id AND v.user_id = a.uid)));
    END IF;
END $$;

-- Counters shown as badges in the navigation.
CREATE OR REPLACE FUNCTION fn_badges(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    RETURN jsonb_build_object(
        'notifications', (SELECT count(*) FROM notifications WHERE user_id = a.uid AND read_at IS NULL AND (society_id IS NULL OR society_id = a.sid)),
        'messages', (SELECT count(*) FROM messages WHERE to_user = a.uid AND society_id = a.sid AND read_at IS NULL),
        'approvals', CASE WHEN a.role = 'admin' THEN (SELECT count(*) FROM payments WHERE society_id = a.sid AND status = 'pending_approval') ELSE 0 END,
        'complaints', CASE WHEN a.role IN ('admin','committee') THEN (SELECT count(*) FROM complaints WHERE society_id = a.sid AND deleted_at IS NULL AND status NOT IN ('resolved','rejected')) ELSE 0 END,
        'renewals', CASE WHEN a.role = 'admin' THEN (SELECT count(*) FROM v_tenant_renewals WHERE society_id = a.sid AND days_left <= 30) ELSE 0 END,
        'users', CASE WHEN a.role = 'admin' THEN (SELECT count(*) FROM users u JOIN user_societies s ON s.user_id = u.id WHERE s.society_id = a.sid AND u.status = 'pending' AND u.deleted_at IS NULL) ELSE 0 END,
        'expenses', CASE WHEN a.role IN ('admin','committee') THEN (SELECT count(*) FROM expenses WHERE society_id = a.sid AND deleted_at IS NULL AND status = 'pending' AND (a.role = 'admin' OR requires_committee)) ELSE 0 END,
        'visitors', CASE WHEN a.role IN ('resident','committee') THEN (SELECT count(*) FROM visitors WHERE flat_id = ANY (a.flat_ids) AND status = 'pending' AND deleted_at IS NULL) ELSE 0 END,
        'alerts', CASE WHEN a.role IN ('admin','security') THEN (SELECT count(*) FROM emergency_alerts WHERE society_id = a.sid AND status = 'active') ELSE 0 END);
END $$;

-- Options for drop-down fields, limited by role.
CREATE OR REPLACE FUNCTION fn_lookups(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; v_staffside boolean; v_adminside boolean;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    v_staffside := a.role IN ('admin','committee','security');
    v_adminside := a.role IN ('admin','committee');
    RETURN jsonb_build_object(
        'buildings', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name) ORDER BY name), '[]') FROM buildings WHERE society_id = a.sid AND deleted_at IS NULL),
        'flats', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', flat_no, 'building_id', building_id) ORDER BY flat_no), '[]') FROM flats
                   WHERE society_id = a.sid AND deleted_at IS NULL AND (v_staffside OR id = ANY (a.flat_ids))),
        'my_flats', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', flat_no) ORDER BY flat_no), '[]') FROM flats WHERE id = ANY (a.flat_ids)),
        'staff', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', full_name || ' (' || staff_role || ')') ORDER BY full_name), '[]') FROM staff
                   WHERE society_id = a.sid AND deleted_at IS NULL AND status = 'active' AND v_staffside),
        'vendors', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name) ORDER BY name), '[]') FROM vendors WHERE society_id = a.sid AND deleted_at IS NULL AND v_adminside),
        'expense_categories', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name) ORDER BY name), '[]') FROM expense_categories WHERE society_id = a.sid AND deleted_at IS NULL AND v_adminside),
        'billing_heads', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name, 'charge_type', charge_type, 'amount', amount) ORDER BY id), '[]') FROM billing_heads WHERE society_id = a.sid AND deleted_at IS NULL AND is_active AND v_adminside),
        'amenities', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name) ORDER BY name), '[]') FROM amenities WHERE society_id = a.sid AND deleted_at IS NULL),
        'vehicles', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', registration_no, 'flat_id', flat_id) ORDER BY registration_no), '[]') FROM vehicles
                   WHERE society_id = a.sid AND deleted_at IS NULL AND (v_staffside OR flat_id = ANY (a.flat_ids))),
        'inside_visitors', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name || COALESCE(' - ' || vehicle_no, '')) ORDER BY name), '[]') FROM visitors
                   WHERE society_id = a.sid AND status = 'inside' AND deleted_at IS NULL AND v_staffside),
        'complaints', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', ticket_no || ' - ' || title) ORDER BY id DESC), '[]') FROM complaints
                   WHERE society_id = a.sid AND deleted_at IS NULL AND status NOT IN ('resolved','rejected') AND v_adminside),
        'emergency_categories', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', id, 'label', name) ORDER BY id), '[]') FROM emergency_categories WHERE society_id = a.sid AND is_active AND deleted_at IS NULL),
        'emergency_contacts', (SELECT COALESCE(jsonb_agg(jsonb_build_object('name', name, 'role', contact_role, 'phone', phone) ORDER BY sort_order), '[]') FROM emergency_contacts WHERE society_id = a.sid AND deleted_at IS NULL));
END $$;

-- Gate directory: who lives where, with masked phone numbers.
CREATE OR REPLACE FUNCTION fn_directory(p_ctx jsonb, p_search text DEFAULT '') RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; q text := '%' || COALESCE(trim(p_search), '') || '%';
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security', 'committee');
    RETURN (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (
        SELECT r.id, f.flat_no, r.full_name, r.resident_type, fn_mask_phone(r.phone) AS phone
          FROM residents r JOIN flats f ON f.id = r.flat_id
         WHERE r.society_id = a.sid AND r.status = 'active' AND r.deleted_at IS NULL
           AND (f.flat_no ILIKE q OR r.full_name ILIKE q)
         ORDER BY f.flat_no, r.is_primary DESC LIMIT 100) z);
END $$;

CREATE OR REPLACE FUNCTION fn_search(p_ctx jsonb, p_search text) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; q text := '%' || COALESCE(trim(p_search), '') || '%';
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    RETURN jsonb_build_object(
        'flats', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, flat_no, building_name, owner_name, outstanding FROM v_flats
                    WHERE society_id = a.sid AND (flat_no ILIKE q OR owner_name ILIKE q OR tenant_name ILIKE q) ORDER BY flat_no LIMIT 8) z),
        'residents', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, full_name, flat_no, resident_type, flat_id FROM v_residents
                    WHERE society_id = a.sid AND (full_name ILIKE q OR phone ILIKE q OR email ILIKE q) ORDER BY full_name LIMIT 8) z),
        'complaints', (SELECT COALESCE(jsonb_agg(to_jsonb(z)), '[]') FROM (SELECT id, ticket_no, title, status FROM v_complaints
                    WHERE society_id = a.sid AND (ticket_no ILIKE q OR title ILIKE q) ORDER BY id DESC LIMIT 5) z));
END $$;

-- Reports. Each returns {columns:[{key,label,type}], rows:[...], summary:{...}}.
CREATE OR REPLACE FUNCTION fn_report(p_ctx jsonb, p_name text, p_from date, p_to date) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record; v_rows jsonb; v_cols jsonb; v_sum jsonb := '{}';
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    PERFORM fn_require_society(a.sid);
    IF p_to < p_from THEN RAISE EXCEPTION 'The end date is before the start date.' USING ERRCODE = 'SC400'; END IF;

    IF p_name = 'collection' THEN
        v_cols := '[["period","Month","text"],["bills","Bills","number"],["billed","Billed","money"],["late_fee","Late fees","money"],["collected","Collected","money"],["outstanding","Outstanding","money"],["rate","Collected %","number"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.m) INTO v_rows FROM (
            SELECT period_month AS m, to_char(period_month, 'Mon YYYY') AS period, count(*) AS bills, sum(amount) AS billed, sum(late_fee) AS late_fee,
                   sum(paid_amount) AS collected, sum(amount + late_fee - paid_amount) AS outstanding,
                   round(100 * sum(paid_amount) / NULLIF(sum(amount + late_fee), 0), 1) AS rate
              FROM maintenance_bills WHERE society_id = a.sid AND status <> 'cancelled' AND period_month BETWEEN date_trunc('month', p_from)::date AND p_to
             GROUP BY period_month) z;
        SELECT jsonb_build_object('Billed', COALESCE(sum(amount + late_fee), 0), 'Collected', COALESCE(sum(paid_amount), 0),
                  'Outstanding', COALESCE(sum(amount + late_fee - paid_amount), 0)) INTO v_sum
          FROM maintenance_bills WHERE society_id = a.sid AND status <> 'cancelled' AND period_month BETWEEN date_trunc('month', p_from)::date AND p_to;

    ELSIF p_name = 'yearly_collection' THEN
        v_cols := '[["year","Year","text"],["bills","Bills","number"],["billed","Billed","money"],["collected","Collected","money"],["outstanding","Outstanding","money"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.year) INTO v_rows FROM (
            SELECT to_char(period_month, 'YYYY') AS year, count(*) AS bills, sum(amount + late_fee) AS billed, sum(paid_amount) AS collected,
                   sum(amount + late_fee - paid_amount) AS outstanding
              FROM maintenance_bills WHERE society_id = a.sid AND status <> 'cancelled' GROUP BY 1) z;

    ELSIF p_name = 'defaulters' THEN
        v_cols := '[["flat_no","Flat","text"],["resident","Resident","text"],["bills","Open bills","number"],["oldest_due","Oldest due","date"],["outstanding","Outstanding","money"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.outstanding DESC) INTO v_rows FROM (
            SELECT flat_no, max(resident_name) AS resident, count(*) AS bills, min(due_date) AS oldest_due, sum(balance) AS outstanding
              FROM v_bills WHERE society_id = a.sid AND status NOT IN ('paid','cancelled') AND due_date < current_date GROUP BY flat_no) z;
        SELECT jsonb_build_object('Flats', jsonb_array_length(COALESCE(v_rows, '[]')),
                  'Overdue amount', COALESCE((SELECT sum((x->>'outstanding')::numeric) FROM jsonb_array_elements(COALESCE(v_rows, '[]')) x), 0)) INTO v_sum;

    ELSIF p_name = 'statement' THEN
        v_cols := '[["section","Section","text"],["head","Head","text"],["amount","Amount","money"]]';
        WITH l AS (
            SELECT 'Income' AS section, 'Maintenance collections' AS head, COALESCE(sum(amount), 0) AS amount FROM payments
              WHERE society_id = a.sid AND status = 'success' AND paid_at::date BETWEEN p_from AND p_to
            UNION ALL
            SELECT 'Income', initcap(category) || ' income', sum(amount) FROM incomes
              WHERE society_id = a.sid AND deleted_at IS NULL AND income_date BETWEEN p_from AND p_to GROUP BY category
            UNION ALL
            SELECT 'Expenditure', c.name, sum(e.amount) FROM expenses e JOIN expense_categories c ON c.id = e.category_id
              WHERE e.society_id = a.sid AND e.deleted_at IS NULL AND e.status IN ('approved','paid') AND e.expense_date BETWEEN p_from AND p_to GROUP BY c.name)
        SELECT jsonb_agg(to_jsonb(l) ORDER BY l.section DESC, l.amount DESC),
               jsonb_build_object('Income', COALESCE(sum(amount) FILTER (WHERE section = 'Income'), 0),
                    'Expenditure', COALESCE(sum(amount) FILTER (WHERE section = 'Expenditure'), 0),
                    'Surplus', COALESCE(sum(CASE WHEN section = 'Income' THEN amount ELSE -amount END), 0))
          INTO v_rows, v_sum FROM l;

    ELSIF p_name = 'income_expense' THEN
        v_cols := '[["period","Month","text"],["income","Income","money"],["expense","Expenditure","money"],["net","Net","money"]]';
        SELECT jsonb_agg(jsonb_build_object('period', to_char(m, 'Mon YYYY'), 'income', i, 'expense', e, 'net', i - e) ORDER BY m) INTO v_rows FROM (
            SELECT g::date AS m,
                (SELECT COALESCE(sum(amount), 0) FROM payments WHERE society_id = a.sid AND status = 'success' AND date_trunc('month', paid_at) = g)
              + (SELECT COALESCE(sum(amount), 0) FROM incomes WHERE society_id = a.sid AND deleted_at IS NULL AND date_trunc('month', income_date) = g) AS i,
                (SELECT COALESCE(sum(amount), 0) FROM expenses WHERE society_id = a.sid AND deleted_at IS NULL AND status IN ('approved','paid') AND date_trunc('month', expense_date) = g) AS e
              FROM generate_series(date_trunc('month', p_from::timestamp), date_trunc('month', p_to::timestamp), interval '1 month') g) z;
        SELECT jsonb_build_object('Income', COALESCE(sum((x->>'income')::numeric), 0), 'Expenditure', COALESCE(sum((x->>'expense')::numeric), 0),
                  'Surplus', COALESCE(sum((x->>'net')::numeric), 0)) INTO v_sum FROM jsonb_array_elements(COALESCE(v_rows, '[]')) x;

    ELSIF p_name = 'complaints' THEN
        v_cols := '[["category","Category","text"],["total","Total","number"],["open","Open","number"],["resolved","Resolved","number"],["avg_days","Avg days to resolve","number"],["avg_rating","Avg rating","number"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.total DESC) INTO v_rows FROM (
            SELECT initcap(replace(category, '_', ' ')) AS category, count(*) AS total,
                   count(*) FILTER (WHERE status NOT IN ('resolved','rejected')) AS open, count(*) FILTER (WHERE status = 'resolved') AS resolved,
                   round((avg(extract(epoch FROM resolved_at - created_at) / 86400) FILTER (WHERE resolved_at IS NOT NULL))::numeric, 1) AS avg_days,
                   round(avg(rating), 1) AS avg_rating
              FROM complaints WHERE society_id = a.sid AND deleted_at IS NULL AND created_at::date BETWEEN p_from AND p_to GROUP BY category) z;

    ELSIF p_name = 'visitors' THEN
        v_cols := '[["day","Date","date"],["total","Visitors","number"],["guests","Guests","number"],["deliveries","Deliveries","number"],["services","Service","number"],["cabs","Cabs","number"],["denied","Denied","number"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.day) INTO v_rows FROM (
            SELECT created_at::date AS day, count(*) AS total, count(*) FILTER (WHERE visitor_type = 'guest') AS guests,
                   count(*) FILTER (WHERE visitor_type = 'delivery') AS deliveries, count(*) FILTER (WHERE visitor_type IN ('service','domestic_help')) AS services,
                   count(*) FILTER (WHERE visitor_type = 'cab') AS cabs, count(*) FILTER (WHERE status = 'rejected') AS denied
              FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND created_at::date BETWEEN p_from AND p_to GROUP BY 1) z;

    ELSIF p_name = 'emergency_visitors' THEN
        -- everyone currently on the premises, for evacuation or security incidents
        v_cols := '[["kind","Type","text"],["name","Name","text"],["phone","Phone","text"],["flat","Flat","text"],["since","Inside since","datetime"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.since) INTO v_rows FROM (
            SELECT initcap(replace(visitor_type, '_', ' ')) AS kind, name, phone, flat_no AS flat, entry_at AS since FROM v_visitors WHERE society_id = a.sid AND status = 'inside'
            UNION ALL
            SELECT 'Domestic help', h.full_name, h.phone, h.flat_nos, l.entry_at FROM helper_logs l JOIN v_helpers h ON h.id = l.helper_id WHERE l.society_id = a.sid AND l.exit_at IS NULL) z;
        v_sum := jsonb_build_object('People inside', jsonb_array_length(COALESCE(v_rows, '[]')));

    ELSIF p_name = 'staff' THEN
        v_cols := '[["name","Staff","text"],["role","Role","text"],["present","Present","number"],["half_day","Half days","number"],["absent","Absent","number"],["leave","Leave","number"],["done","Tasks done","number"],["open","Tasks open","number"]]';
        SELECT jsonb_agg(to_jsonb(z) ORDER BY z.name) INTO v_rows FROM (
            SELECT s.full_name AS name, initcap(s.staff_role) AS role,
                   count(t.id) FILTER (WHERE t.status = 'present') AS present, count(t.id) FILTER (WHERE t.status = 'half_day') AS half_day,
                   count(t.id) FILTER (WHERE t.status = 'absent') AS absent, count(t.id) FILTER (WHERE t.status = 'leave') AS leave,
                   (SELECT count(*) FROM maintenance_tasks k WHERE k.staff_id = s.id AND k.status = 'completed' AND k.completed_at::date BETWEEN p_from AND p_to) AS done,
                   (SELECT count(*) FROM maintenance_tasks k WHERE k.staff_id = s.id AND k.status IN ('pending','in_progress') AND k.deleted_at IS NULL) AS open
              FROM staff s LEFT JOIN staff_attendance t ON t.staff_id = s.id AND t.attendance_date BETWEEN p_from AND p_to
             WHERE s.society_id = a.sid AND s.deleted_at IS NULL GROUP BY s.id) z;
    ELSE
        RAISE EXCEPTION 'Unknown report.' USING ERRCODE = 'SC404';
    END IF;

    RETURN jsonb_build_object('name', p_name, 'from', p_from, 'to', p_to,
        'columns', (SELECT jsonb_agg(jsonb_build_object('key', c->>0, 'label', c->>1, 'type', c->>2) ORDER BY n) FROM jsonb_array_elements(v_cols) WITH ORDINALITY x(c, n)),
        'rows', COALESCE(v_rows, '[]'), 'summary', v_sum);
END $$;

-- Visitor page header: counters, hourly distribution and category split for today.
CREATE OR REPLACE FUNCTION fn_visitor_stats(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'security', 'committee');
    RETURN jsonb_build_object(
        'today', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND created_at::date = current_date),
        'inside', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND status = 'inside'),
        'pending', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND status = 'pending'),
        'denied', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND status = 'rejected' AND created_at::date = current_date),
        'hourly', (SELECT jsonb_agg(jsonb_build_object('hour', h, 'count', (SELECT count(*) FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL
                      AND created_at::date = current_date AND extract(hour FROM created_at) = h)) ORDER BY h) FROM generate_series(0, 23) h),
        'categories', (SELECT COALESCE(jsonb_agg(jsonb_build_object('type', visitor_type, 'count', n) ORDER BY n DESC), '[]') FROM
                      (SELECT visitor_type, count(*) n FROM visitors WHERE society_id = a.sid AND deleted_at IS NULL AND created_at::date = current_date GROUP BY 1) z));
END $$;

-- Periodic housekeeping, run by the API scheduler.
CREATE OR REPLACE FUNCTION fn_jobs_run() RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_late int; v_visitors int; e record; v_users bigint[];
BEGIN
    IF NOT pg_try_advisory_xact_lock(hashtext('societyconnect:jobs')) THEN
        RETURN jsonb_build_object('skipped', true);
    END IF;
    v_late := fn_bills_apply_late_fees(NULL);

    UPDATE visitors SET status = 'expired' WHERE status IN ('pending','approved','pre_approved') AND valid_until < now();
    GET DIAGNOSTICS v_visitors = ROW_COUNT;

    -- scheduled announcements: touching the row lets the trigger send the notifications
    UPDATE announcements SET notified_at = NULL WHERE notified_at IS NULL AND publish_at <= now() AND deleted_at IS NULL;

    UPDATE marketplace_listings SET status = 'expired' WHERE status = 'active' AND expires_at < current_date;
    UPDATE amenity_bookings SET status = 'completed' WHERE status = 'approved' AND booking_date + end_time < now()::timestamp;
    UPDATE amenity_bookings SET status = 'rejected', cancel_reason = 'Not approved in time' WHERE status = 'pending' AND booking_date + start_time < now()::timestamp;
    UPDATE events SET status = 'completed' WHERE status = 'scheduled' AND COALESCE(ends_at, starts_at + interval '6 hours') < now();

    FOR e IN SELECT * FROM events WHERE status = 'scheduled' AND deleted_at IS NULL AND reminder_sent_at IS NULL
              AND starts_at BETWEEN now() AND now() + interval '24 hours' FOR UPDATE
    LOOP
        SELECT COALESCE(array_agg(user_id), '{}') INTO v_users FROM event_registrations WHERE event_id = e.id AND status = 'registered';
        PERFORM fn_notify(e.society_id, v_users, 'Reminder: ' || e.title, to_char(e.starts_at, 'DD Mon, HH12:MI AM') || ' at ' || e.location, 'event', '/events');
        UPDATE events SET reminder_sent_at = now() WHERE id = e.id;
    END LOOP;

    -- automatic payment reminder three days before the due date
    FOR e IN SELECT * FROM maintenance_bills WHERE status IN ('pending','partially_paid') AND last_reminder_at IS NULL
              AND due_date BETWEEN current_date AND current_date + 3 FOR UPDATE
    LOOP
        PERFORM fn_notify(e.society_id, fn_flat_users(e.flat_id), 'Payment due soon',
            'Rs ' || (e.amount + e.late_fee - e.paid_amount) || ' is due on ' || to_char(e.due_date, 'DD Mon') || '.', 'reminder', '/bills');
        UPDATE maintenance_bills SET last_reminder_at = now() WHERE id = e.id;
    END LOOP;

    DELETE FROM payments WHERE status = 'created' AND created_at < now() - interval '2 days';
    RETURN jsonb_build_object('late_fees', v_late, 'expired_visitors', v_visitors);
END $$;
