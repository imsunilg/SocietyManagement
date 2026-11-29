-- Helpers used only by the demo data loader (development). They are never exposed through the API.

CREATE OR REPLACE FUNCTION fn_seed_close_poll(p_poll bigint) RETURNS jsonb LANGUAGE sql AS $$
    UPDATE polls SET closes_at = now() - interval '1 hour' WHERE id = p_poll;
    SELECT 'true'::jsonb;
$$;

-- Moves timestamps of seeded history into the past so dashboards and timelines look natural.
CREATE OR REPLACE FUNCTION fn_seed_finalize(p_sid bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE c record; v_base timestamptz; i int := 0;
BEGIN
    UPDATE payments SET approved_at = paid_at, created_at = paid_at
     WHERE society_id = p_sid AND status = 'success' AND paid_at < now() - interval '2 days';
    UPDATE maintenance_bills SET created_at = period_month + interval '9 hours' WHERE society_id = p_sid;

    FOR c IN SELECT id, status FROM complaints WHERE society_id = p_sid ORDER BY id LOOP
        i := i + 1;
        v_base := now() - make_interval(days => GREATEST(10 - i, 0), hours => 3);
        UPDATE complaints SET created_at = v_base,
               due_at = v_base + CASE priority WHEN 'urgent' THEN interval '1 day' WHEN 'high' THEN interval '2 days' ELSE interval '5 days' END,
               resolved_at = CASE WHEN status = 'resolved' THEN v_base + interval '26 hours' END
         WHERE id = c.id;
        UPDATE complaint_updates u SET created_at = v_base + make_interval(mins => (x.n - 1)::int * 50)
          FROM (SELECT id, row_number() OVER (ORDER BY id) n FROM complaint_updates WHERE complaint_id = c.id) x
         WHERE u.id = x.id;
    END LOOP;

    -- spread today's gate activity and earlier allocations over time
    FOR c IN SELECT id, row_number() OVER (ORDER BY id DESC) AS n FROM visitors WHERE society_id = p_sid LOOP
        v_base := GREATEST(now() - make_interval(mins => (c.n * 23)::int), current_date + interval '5 minutes');
        UPDATE visitors SET created_at = v_base,
               entry_at = CASE WHEN entry_at IS NOT NULL THEN LEAST(v_base + interval '3 minutes', now()) END,
               exit_at = CASE WHEN exit_at IS NOT NULL THEN LEAST(v_base + interval '15 minutes', now()) END
         WHERE id = c.id;
        UPDATE visitor_logs SET logged_at = v_base WHERE visitor_id = c.id;
    END LOOP;
    UPDATE parking_slots SET allocated_at = now() - make_interval(days => (id % 40)::int + 2) WHERE society_id = p_sid AND allocated_at IS NOT NULL;
    UPDATE staff_attendance SET check_in = '08:55' WHERE society_id = p_sid AND attendance_date = current_date AND check_in IS NULL;

    -- older notifications are already read
    UPDATE notifications SET read_at = now(), pushed_at = now()
     WHERE society_id = p_sid AND id NOT IN (SELECT id FROM (SELECT id, row_number() OVER (PARTITION BY user_id ORDER BY id DESC) n
                                                              FROM notifications WHERE society_id = p_sid) z WHERE n <= 3);
    RETURN 'true'::jsonb;
END $$;
