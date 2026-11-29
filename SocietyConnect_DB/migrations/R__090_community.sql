-- Polls, events, marketplace moderation, protected messaging, notifications and files.

-- ------------------------------------------------------------ polls
CREATE OR REPLACE FUNCTION fn_poll_save(p_ctx jsonb, p_id bigint, p_data jsonb) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    a record; v polls%ROWTYPE; v_id bigint := p_id; v_options text[]; v_closes timestamptz := (p_data->>'closes_at')::timestamptz;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    PERFORM fn_require_society(a.sid);
    SELECT array_agg(trim(o) ORDER BY n) INTO v_options
      FROM jsonb_array_elements_text(COALESCE(p_data->'options', '[]')) WITH ORDINALITY x(o, n) WHERE trim(o) <> '';
    IF v_options IS NULL OR cardinality(v_options) < 2 THEN
        RAISE EXCEPTION 'Add at least two options.' USING ERRCODE = 'SC400';
    END IF;
    IF (SELECT count(DISTINCT lower(o)) FROM unnest(v_options) o) <> cardinality(v_options) THEN
        RAISE EXCEPTION 'Options must be different from each other.' USING ERRCODE = 'SC400';
    END IF;
    IF v_closes <= now() THEN RAISE EXCEPTION 'The closing time must be in the future.' USING ERRCODE = 'SC400'; END IF;

    IF p_id IS NULL THEN
        INSERT INTO polls (society_id, created_by, title, description, audience, one_vote_per_flat, closes_at)
        VALUES (a.sid, a.uid, p_data->>'title', p_data->>'description', COALESCE(p_data->>'audience', 'all'),
                COALESCE((p_data->>'one_vote_per_flat')::boolean, false), v_closes) RETURNING id INTO v_id;
        PERFORM fn_notify(a.sid,
            CASE WHEN p_data->>'audience' = 'committee' THEN fn_role_users(a.sid, 'committee', 'admin') ELSE fn_audience_users(a.sid, NULL) END,
            'New poll: ' || (p_data->>'title'), 'Voting closes ' || to_char(v_closes, 'DD Mon, HH12:MI AM'), 'poll', '/polls');
    ELSE
        SELECT * INTO v FROM polls WHERE id = p_id AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
        IF NOT FOUND OR (a.role <> 'admin' AND v.created_by <> a.uid) THEN
            RAISE EXCEPTION 'Poll not found, or you cannot change it.' USING ERRCODE = 'SC404';
        END IF;
        IF EXISTS (SELECT 1 FROM votes WHERE poll_id = p_id) THEN
            RAISE EXCEPTION 'A poll cannot be changed after voting has started.' USING ERRCODE = 'SC409';
        END IF;
        UPDATE polls SET title = p_data->>'title', description = p_data->>'description', audience = COALESCE(p_data->>'audience', audience),
               one_vote_per_flat = COALESCE((p_data->>'one_vote_per_flat')::boolean, one_vote_per_flat), closes_at = v_closes WHERE id = p_id;
        DELETE FROM poll_options WHERE poll_id = p_id;
    END IF;
    INSERT INTO poll_options (society_id, poll_id, label, position)
    SELECT a.sid, v_id, o, n FROM unnest(v_options) WITH ORDINALITY x(o, n);
    PERFORM fn_audit(p_ctx, a.sid, CASE WHEN p_id IS NULL THEN 'create' ELSE 'update' END, 'polls', v_id, p_data);
    RETURN jsonb_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION fn_poll_vote(p_ctx jsonb, p_poll bigint, p_option bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; p polls%ROWTYPE; v_flat bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_crud_get(p_ctx, 'polls', p_poll);  -- visibility
    SELECT * INTO p FROM polls WHERE id = p_poll FOR UPDATE;
    IF p.closes_at <= now() THEN RAISE EXCEPTION 'Voting has closed.' USING ERRCODE = 'SC409'; END IF;
    IF p.audience = 'committee' THEN
        IF a.role <> 'committee' THEN RAISE EXCEPTION 'Only committee members can vote on this.' USING ERRCODE = 'SC403'; END IF;
    ELSE
        SELECT r.flat_id INTO v_flat FROM residents r WHERE r.user_id = a.uid AND r.society_id = a.sid AND r.status = 'active'
           AND r.deleted_at IS NULL AND (p.audience = 'all' OR r.resident_type = 'owner') ORDER BY r.is_primary DESC, r.id LIMIT 1;
        IF v_flat IS NULL THEN
            RAISE EXCEPTION '%', CASE p.audience WHEN 'owners' THEN 'Only flat owners can vote on this.' ELSE 'Only residents can vote.' END USING ERRCODE = 'SC403';
        END IF;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM poll_options WHERE id = p_option AND poll_id = p_poll) THEN
        RAISE EXCEPTION 'Choose a valid option.' USING ERRCODE = 'SC400';
    END IF;
    IF EXISTS (SELECT 1 FROM votes WHERE poll_id = p_poll AND user_id = a.uid) THEN
        RAISE EXCEPTION 'You have already voted.' USING ERRCODE = 'SC409';
    END IF;
    IF p.one_vote_per_flat AND p.audience <> 'committee' AND EXISTS (SELECT 1 FROM votes WHERE poll_id = p_poll AND flat_key = v_flat) THEN
        RAISE EXCEPTION 'Your flat has already voted.' USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO votes (society_id, poll_id, option_id, user_id, flat_id, flat_key)
    VALUES (a.sid, p_poll, p_option, a.uid, v_flat, CASE WHEN p.one_vote_per_flat AND p.audience <> 'committee' THEN v_flat END);
    PERFORM fn_audit(p_ctx, a.sid, 'vote', 'polls', p_poll);  -- the chosen option is deliberately not logged
    RETURN fn_crud_get(p_ctx, 'polls', p_poll);
END $$;

CREATE OR REPLACE FUNCTION fn_poll_close(p_ctx jsonb, p_poll bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    UPDATE polls SET closes_at = now() WHERE id = p_poll AND society_id = a.sid AND deleted_at IS NULL AND closes_at > now()
        AND (a.role = 'admin' OR created_by = a.uid);
    IF NOT FOUND THEN RAISE EXCEPTION 'This poll cannot be closed by you.' USING ERRCODE = 'SC409'; END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'close', 'polls', p_poll);
    RETURN fn_crud_get(p_ctx, 'polls', p_poll);
END $$;

-- Who voted (turnout only, never the chosen option).
CREATE OR REPLACE FUNCTION fn_poll_turnout(p_ctx jsonb, p_poll bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    PERFORM fn_crud_get(p_ctx, 'polls', p_poll);
    RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('name', u.full_name, 'flat_no', f.flat_no, 'voted_at', v.created_at) ORDER BY v.created_at), '[]')
              FROM votes v JOIN users u ON u.id = v.user_id LEFT JOIN flats f ON f.id = v.flat_id WHERE v.poll_id = p_poll);
END $$;

-- ------------------------------------------------------------ events
CREATE OR REPLACE FUNCTION fn_event_register(p_ctx jsonb, p_event bigint, p_attendees int) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; e events%ROWTYPE; v_taken int;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO e FROM events WHERE id = p_event AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Event not found.' USING ERRCODE = 'SC404'; END IF;
    IF p_attendees <= 0 THEN
        UPDATE event_registrations SET status = 'cancelled' WHERE event_id = p_event AND user_id = a.uid AND status = 'registered';
        IF NOT FOUND THEN RAISE EXCEPTION 'You are not registered for this event.' USING ERRCODE = 'SC409'; END IF;
        RETURN fn_crud_get(p_ctx, 'events', p_event);
    END IF;
    IF e.status <> 'scheduled' OR e.starts_at <= now() OR COALESCE(e.registration_deadline < now(), false) THEN
        RAISE EXCEPTION 'Registration is closed.' USING ERRCODE = 'SC409';
    END IF;
    SELECT COALESCE(sum(attendees), 0) INTO v_taken FROM event_registrations WHERE event_id = p_event AND status <> 'cancelled' AND user_id <> a.uid;
    IF e.capacity IS NOT NULL AND v_taken + p_attendees > e.capacity THEN
        RAISE EXCEPTION 'Only % place(s) left.', GREATEST(e.capacity - v_taken, 0) USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO event_registrations (society_id, event_id, user_id, attendees) VALUES (a.sid, p_event, a.uid, p_attendees)
    ON CONFLICT (event_id, user_id) DO UPDATE SET attendees = excluded.attendees, status = 'registered';
    RETURN fn_crud_get(p_ctx, 'events', p_event);
END $$;

CREATE OR REPLACE FUNCTION fn_event_attendance(p_ctx jsonb, p_registration bigint, p_attended boolean) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    UPDATE event_registrations SET status = CASE WHEN p_attended THEN 'attended' ELSE 'registered' END
     WHERE id = p_registration AND society_id = a.sid AND status <> 'cancelled';
    IF NOT FOUND THEN RAISE EXCEPTION 'Registration not found.' USING ERRCODE = 'SC404'; END IF;
    RETURN jsonb_build_object('id', p_registration);
END $$;

CREATE OR REPLACE FUNCTION fn_event_remind(p_ctx jsonb, p_event bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; e events%ROWTYPE; v_users bigint[];
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin', 'committee');
    SELECT * INTO e FROM events WHERE id = p_event AND society_id = a.sid AND deleted_at IS NULL AND status = 'scheduled' AND starts_at > now();
    IF NOT FOUND THEN RAISE EXCEPTION 'Only upcoming events can send reminders.' USING ERRCODE = 'SC409'; END IF;
    SELECT COALESCE(array_agg(user_id), '{}') INTO v_users FROM event_registrations WHERE event_id = p_event AND status = 'registered';
    PERFORM fn_notify(a.sid, v_users, 'Reminder: ' || e.title, to_char(e.starts_at, 'DD Mon, HH12:MI AM') || ' at ' || e.location, 'event', '/events');
    UPDATE events SET reminder_sent_at = now() WHERE id = p_event;
    RETURN jsonb_build_object('reminded', cardinality(v_users));
END $$;

-- ------------------------------------------------------------ marketplace moderation
CREATE OR REPLACE FUNCTION fn_listing_report(p_ctx jsonb, p_listing bigint, p_reason text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; l marketplace_listings%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO l FROM marketplace_listings WHERE id = p_listing AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Listing not found.' USING ERRCODE = 'SC404'; END IF;
    IF l.user_id = a.uid THEN RAISE EXCEPTION 'You cannot report your own listing.' USING ERRCODE = 'SC409'; END IF;
    IF EXISTS (SELECT 1 FROM listing_reports WHERE listing_id = p_listing AND user_id = a.uid) THEN
        RAISE EXCEPTION 'You have already reported this listing.' USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO listing_reports (society_id, listing_id, user_id, reason) VALUES (a.sid, p_listing, a.uid, p_reason);
    UPDATE marketplace_listings SET report_count = report_count + 1,
           status = CASE WHEN report_count + 1 >= 3 THEN 'removed' ELSE status END WHERE id = p_listing;
    PERFORM fn_notify(a.sid, fn_role_users(a.sid, 'admin'), 'Listing reported', l.title || ': ' || p_reason, 'marketplace', '/marketplace');
    RETURN jsonb_build_object('id', p_listing);
END $$;

CREATE OR REPLACE FUNCTION fn_listing_moderate(p_ctx jsonb, p_listing bigint, p_action text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; l marketplace_listings%ROWTYPE;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO l FROM marketplace_listings WHERE id = p_listing AND society_id = a.sid AND deleted_at IS NULL FOR UPDATE;
    IF NOT FOUND THEN RAISE EXCEPTION 'Listing not found.' USING ERRCODE = 'SC404'; END IF;
    UPDATE marketplace_listings SET status = CASE WHEN p_action = 'remove' THEN 'removed' ELSE 'active' END,
           report_count = CASE WHEN p_action = 'restore' THEN 0 ELSE report_count END,
           expires_at = CASE WHEN p_action = 'restore' THEN GREATEST(expires_at, current_date + 7) ELSE expires_at END
     WHERE id = p_listing;
    IF p_action = 'restore' THEN DELETE FROM listing_reports WHERE listing_id = p_listing; END IF;
    PERFORM fn_notify(a.sid, ARRAY[l.user_id], 'Your listing was ' || p_action || 'd', l.title, 'marketplace', '/marketplace');
    PERFORM fn_audit(p_ctx, a.sid, p_action, 'listings', p_listing);
    RETURN jsonb_build_object('id', p_listing);
END $$;

-- ------------------------------------------------------------ protected messaging (phone numbers stay private)
CREATE OR REPLACE FUNCTION fn_message_context(p_type text, p_id bigint, p_sid bigint, OUT owner_id bigint, OUT title text)
LANGUAGE plpgsql STABLE AS $$
BEGIN
    IF p_type = 'lost_found' THEN
        SELECT i.user_id, i.title INTO owner_id, title FROM lost_found_items i WHERE i.id = p_id AND i.society_id = p_sid;
    ELSE
        SELECT l.user_id, l.title INTO owner_id, title FROM marketplace_listings l WHERE l.id = p_id AND l.society_id = p_sid;
    END IF;
END $$;

CREATE OR REPLACE FUNCTION fn_message_send(p_ctx jsonb, p_type text, p_id bigint, p_to bigint, p_body text) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; c record; v_to bigint := p_to; v_msg bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    SELECT * INTO c FROM fn_message_context(p_type, p_id, a.sid);
    IF c.owner_id IS NULL THEN RAISE EXCEPTION 'This item is no longer available.' USING ERRCODE = 'SC404'; END IF;
    IF a.uid <> c.owner_id THEN
        v_to := c.owner_id;   -- others can only write to the person who posted
    ELSIF v_to IS NULL OR NOT EXISTS (SELECT 1 FROM messages WHERE context_type = p_type AND context_id = p_id AND from_user = v_to AND to_user = a.uid) THEN
        RAISE EXCEPTION 'You can only reply to people who contacted you.' USING ERRCODE = 'SC403';
    END IF;
    INSERT INTO messages (society_id, context_type, context_id, from_user, to_user, body)
    VALUES (a.sid, p_type, p_id, a.uid, v_to, p_body) RETURNING id INTO v_msg;
    PERFORM fn_notify(a.sid, ARRAY[v_to], 'New message about ' || c.title, fn_user_name(a.uid) || ': ' || p_body, 'message', '/messages');
    RETURN jsonb_build_object('id', v_msg, 'to_user', v_to);
END $$;

CREATE OR REPLACE FUNCTION fn_message_threads(p_ctx jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    RETURN (
        WITH mine AS (
            SELECT m.*, CASE WHEN m.from_user = a.uid THEN m.to_user ELSE m.from_user END AS other_id
              FROM messages m WHERE m.society_id = a.sid AND (m.from_user = a.uid OR m.to_user = a.uid)),
        t AS (
            SELECT context_type, context_id, other_id, max(id) AS last_id,
                   count(*) FILTER (WHERE to_user = a.uid AND read_at IS NULL) AS unread
              FROM mine GROUP BY context_type, context_id, other_id)
        SELECT COALESCE(jsonb_agg(jsonb_build_object('context_type', t.context_type, 'context_id', t.context_id,
                 'other_id', t.other_id, 'other_name', u.full_name, 'title', c.title, 'unread', t.unread,
                 'last_body', m.body, 'last_at', m.created_at) ORDER BY m.id DESC), '[]')
          FROM t JOIN messages m ON m.id = t.last_id JOIN users u ON u.id = t.other_id
          CROSS JOIN LATERAL fn_message_context(t.context_type, t.context_id, a.sid) c);
END $$;

CREATE OR REPLACE FUNCTION fn_message_thread(p_ctx jsonb, p_type text, p_id bigint, p_other bigint) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    UPDATE messages SET read_at = now() WHERE society_id = a.sid AND context_type = p_type AND context_id = p_id
       AND from_user = p_other AND to_user = a.uid AND read_at IS NULL;
    RETURN (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', m.id, 'body', m.body, 'mine', m.from_user = a.uid, 'at', m.created_at) ORDER BY m.id), '[]')
              FROM messages m WHERE m.society_id = a.sid AND m.context_type = p_type AND m.context_id = p_id
               AND ((m.from_user = a.uid AND m.to_user = p_other) OR (m.from_user = p_other AND m.to_user = a.uid)));
END $$;

-- ------------------------------------------------------------ notifications
CREATE OR REPLACE FUNCTION fn_notification_list(p_ctx jsonb, p_page int DEFAULT 1, p_size int DEFAULT 20, p_unread boolean DEFAULT false)
RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    RETURN (
        WITH f AS (SELECT * FROM notifications WHERE user_id = a.uid AND (society_id IS NULL OR society_id = a.sid))
        SELECT jsonb_build_object(
            'unread', (SELECT count(*) FROM f WHERE read_at IS NULL),
            'total', (SELECT count(*) FROM f WHERE NOT p_unread OR read_at IS NULL),
            'page', p_page, 'page_size', p_size,
            'items', COALESCE((SELECT jsonb_agg(to_jsonb(x) - 'pushed_at' ORDER BY x.id DESC) FROM
                        (SELECT * FROM f WHERE NOT p_unread OR read_at IS NULL ORDER BY id DESC
                          LIMIT LEAST(p_size, 100) OFFSET (GREATEST(p_page, 1) - 1) * p_size) x), '[]')));
END $$;

CREATE OR REPLACE FUNCTION fn_notification_read(p_ctx jsonb, p_id bigint DEFAULT NULL) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    UPDATE notifications SET read_at = now() WHERE user_id = a.uid AND read_at IS NULL AND (p_id IS NULL OR id = p_id);
    RETURN 'true'::jsonb;
END $$;

CREATE OR REPLACE FUNCTION fn_device_token_save(p_ctx jsonb, p_token text, p_platform text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    INSERT INTO device_tokens (user_id, token, platform) VALUES (a.uid, p_token, p_platform)
    ON CONFLICT (token) DO UPDATE SET user_id = excluded.user_id, platform = excluded.platform;
    RETURN 'true'::jsonb;
END $$;

-- Takes a batch of notifications for push delivery. When push is disabled they are simply marked as handled.
CREATE OR REPLACE FUNCTION fn_push_claim(p_limit int DEFAULT 100) RETURNS jsonb LANGUAGE sql AS $$
    WITH c AS (
        UPDATE notifications SET pushed_at = now()
         WHERE id IN (SELECT id FROM notifications WHERE pushed_at IS NULL ORDER BY id LIMIT p_limit FOR UPDATE SKIP LOCKED)
        RETURNING id, user_id, title, body, link)
    SELECT COALESCE(jsonb_agg(jsonb_build_object('id', c.id, 'title', c.title, 'body', c.body, 'link', c.link,
              'tokens', (SELECT COALESCE(jsonb_agg(token), '[]') FROM device_tokens d WHERE d.user_id = c.user_id))), '[]') FROM c;
$$;

CREATE OR REPLACE FUNCTION fn_device_token_remove(p_token text) RETURNS jsonb LANGUAGE sql AS $$
    DELETE FROM device_tokens WHERE token = p_token;
    SELECT 'true'::jsonb;
$$;

-- ------------------------------------------------------------ files
CREATE OR REPLACE FUNCTION fn_file_create(p_ctx jsonb, p_storage text, p_path text, p_name text, p_mime text, p_size bigint) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; v_id bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require_society(a.sid);
    INSERT INTO files (society_id, uploaded_by, storage, path, original_name, mime, size_bytes)
    VALUES (a.sid, a.uid, p_storage, p_path, p_name, p_mime, p_size) RETURNING id INTO v_id;
    RETURN jsonb_build_object('id', v_id, 'original_name', p_name, 'mime', p_mime, 'size_bytes', p_size);
END $$;

-- Used by the download endpoint after it has validated the signed link.
CREATE OR REPLACE FUNCTION fn_file_get(p_id bigint) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT to_jsonb(f) FROM files f WHERE f.id = p_id;
$$;
