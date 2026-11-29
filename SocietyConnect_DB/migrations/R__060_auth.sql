-- Authentication, sessions and user administration. Passwords arrive already hashed by the API.

CREATE OR REPLACE FUNCTION fn_auth_find(p_email text) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT jsonb_build_object('id', u.id, 'password_hash', u.password_hash, 'status', u.status,
                              'locked', COALESCE(u.locked_until > now(), false))
      FROM users u WHERE lower(u.email) = lower(trim(p_email)) AND u.deleted_at IS NULL;
$$;

CREATE OR REPLACE FUNCTION fn_auth_login_failure(p_uid bigint, p_ip text) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
    UPDATE users SET failed_attempts = CASE WHEN failed_attempts + 1 >= 5 THEN 0 ELSE failed_attempts + 1 END,
                     locked_until = CASE WHEN failed_attempts + 1 >= 5 THEN now() + interval '15 minutes' ELSE locked_until END
     WHERE id = p_uid;
    INSERT INTO audit_logs (user_id, action, entity, entity_id, ip) VALUES (p_uid, 'login_failed', 'users', p_uid, p_ip);
    RETURN 'true'::jsonb;
END $$;

CREATE OR REPLACE FUNCTION fn_auth_me(p_uid bigint) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE u users%ROWTYPE;
BEGIN
    SELECT * INTO u FROM users WHERE id = p_uid AND deleted_at IS NULL AND status = 'active';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your session is no longer valid. Please sign in again.' USING ERRCODE = 'SC401';
    END IF;
    RETURN jsonb_build_object(
        'id', u.id, 'full_name', u.full_name, 'email', u.email, 'phone', u.phone,
        'role', u.role_code, 'role_name', (SELECT name FROM roles WHERE code = u.role_code), 'is_super', u.is_super,
        'societies', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', s.id, 'name', s.name, 'code', s.code) ORDER BY s.id), '[]')
                        FROM societies s WHERE s.deleted_at IS NULL
                          AND (u.is_super OR s.id IN (SELECT society_id FROM user_societies WHERE user_id = u.id))),
        'flats', (SELECT COALESCE(jsonb_agg(jsonb_build_object('id', f.id, 'flat_no', f.flat_no, 'society_id', f.society_id,
                        'floor', f.floor, 'building_name', b.name, 'wing', b.wing, 'resident_type', r.resident_type) ORDER BY r.is_primary DESC, f.flat_no), '[]')
                    FROM residents r JOIN flats f ON f.id = r.flat_id AND f.deleted_at IS NULL JOIN buildings b ON b.id = f.building_id
                   WHERE r.user_id = u.id AND r.status = 'active' AND r.deleted_at IS NULL),
        'permissions', (SELECT COALESCE(jsonb_object_agg(p.entity, jsonb_build_object('view', p.can_view, 'create', p.can_create,
                        'edit', p.can_edit, 'delete', p.can_delete, 'locked', to_jsonb(p.locked_cols))), '{}')
                    FROM role_permissions p WHERE p.role_code = u.role_code));
END $$;

CREATE OR REPLACE FUNCTION fn_auth_session_start(p_uid bigint, p_token_hash text, p_expires timestamptz, p_ip text) RETURNS jsonb
LANGUAGE plpgsql AS $$
BEGIN
    UPDATE users SET failed_attempts = 0, locked_until = NULL, last_login_at = now() WHERE id = p_uid;
    DELETE FROM refresh_tokens WHERE user_id = p_uid AND (expires_at < now() OR revoked_at < now() - interval '7 days');
    INSERT INTO refresh_tokens (user_id, token_hash, expires_at) VALUES (p_uid, p_token_hash, p_expires);
    INSERT INTO audit_logs (society_id, user_id, action, entity, entity_id, ip)
    SELECT (SELECT society_id FROM user_societies WHERE user_id = p_uid ORDER BY society_id LIMIT 1), p_uid, 'login', 'users', p_uid, p_ip;
    RETURN fn_auth_me(p_uid);
END $$;

-- Rotates a refresh token. Reuse of an already rotated token revokes every session of that user.
CREATE OR REPLACE FUNCTION fn_auth_refresh(p_old text, p_new text, p_expires timestamptz) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE t refresh_tokens%ROWTYPE;
BEGIN
    SELECT * INTO t FROM refresh_tokens WHERE token_hash = p_old FOR UPDATE;
    IF NOT FOUND OR t.expires_at < now() THEN RETURN NULL; END IF;
    IF t.revoked_at IS NOT NULL THEN
        -- short grace period for two tabs refreshing at the same moment
        IF t.revoked_at < now() - interval '30 seconds' THEN
            UPDATE refresh_tokens SET revoked_at = now() WHERE user_id = t.user_id AND revoked_at IS NULL;
            RETURN NULL;
        END IF;
    ELSE
        UPDATE refresh_tokens SET revoked_at = now() WHERE id = t.id;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM users WHERE id = t.user_id AND status = 'active' AND deleted_at IS NULL) THEN
        RETURN NULL;
    END IF;
    INSERT INTO refresh_tokens (user_id, token_hash, expires_at) VALUES (t.user_id, p_new, p_expires);
    RETURN fn_auth_me(t.user_id);
END $$;

CREATE OR REPLACE FUNCTION fn_auth_logout(p_token_hash text) RETURNS jsonb LANGUAGE sql AS $$
    UPDATE refresh_tokens SET revoked_at = now() - interval '1 minute' WHERE token_hash = p_token_hash AND revoked_at IS NULL;
    SELECT 'true'::jsonb;
$$;

CREATE OR REPLACE FUNCTION fn_auth_password_hash(p_uid bigint) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT to_jsonb(password_hash) FROM users WHERE id = p_uid AND deleted_at IS NULL;
$$;

CREATE OR REPLACE FUNCTION fn_auth_change_password(p_ctx jsonb, p_hash text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    UPDATE users SET password_hash = p_hash WHERE id = a.uid;
    UPDATE refresh_tokens SET revoked_at = now() - interval '1 minute' WHERE user_id = a.uid AND revoked_at IS NULL;
    PERFORM fn_audit(p_ctx, a.sid, 'password_change', 'users', a.uid);
    RETURN 'true'::jsonb;
END $$;

CREATE OR REPLACE FUNCTION fn_auth_update_profile(p_ctx jsonb, p_name text, p_phone text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    UPDATE users SET full_name = p_name, phone = p_phone WHERE id = a.uid;
    UPDATE residents SET full_name = p_name, phone = p_phone WHERE user_id = a.uid AND deleted_at IS NULL;
    PERFORM fn_audit(p_ctx, a.sid, 'update', 'profile', a.uid);
    RETURN fn_auth_me(a.uid);
END $$;

-- Candidate accounts for the demo sign-in panel. The hash stays on the server: the API uses it to
-- list only accounts whose password still is the configured demo password.
CREATE OR REPLACE FUNCTION fn_auth_demo_accounts(p_emails jsonb) RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT COALESCE(jsonb_agg(jsonb_build_object(
               'email', u.email, 'full_name', u.full_name, 'role', u.role_code, 'is_super', u.is_super,
               'password_hash', u.password_hash,
               'flat_no', (SELECT f.flat_no FROM residents r JOIN flats f ON f.id = r.flat_id
                            WHERE r.user_id = u.id AND r.status = 'active' AND r.deleted_at IS NULL ORDER BY r.id LIMIT 1)
           ) ORDER BY e.position), '[]')
      FROM jsonb_array_elements_text(p_emails) WITH ORDINALITY e(email, position)
      JOIN users u ON lower(u.email) = lower(e.email) AND u.deleted_at IS NULL AND u.status = 'active';
$$;

-- Public lookup used by the registration form.
CREATE OR REPLACE FUNCTION fn_auth_society_lookup(p_code text) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE s societies%ROWTYPE;
BEGIN
    SELECT * INTO s FROM societies WHERE upper(code) = upper(trim(p_code)) AND deleted_at IS NULL AND is_active;
    IF NOT FOUND THEN
        RAISE EXCEPTION 'No society found with this code.' USING ERRCODE = 'SC404';
    END IF;
    RETURN jsonb_build_object('name', s.name, 'code', s.code, 'city', s.city,
        'flats', (SELECT COALESCE(jsonb_agg(flat_no ORDER BY flat_no), '[]') FROM flats WHERE society_id = s.id AND deleted_at IS NULL));
END $$;

CREATE OR REPLACE FUNCTION fn_auth_register_resident(p_data jsonb, p_hash text, p_ip text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    s bigint; f bigint; u bigint;
BEGIN
    SELECT id INTO s FROM societies WHERE upper(code) = upper(trim(p_data->>'society_code')) AND deleted_at IS NULL AND is_active;
    IF s IS NULL THEN RAISE EXCEPTION 'No society found with this code.' USING ERRCODE = 'SC404'; END IF;
    SELECT id INTO f FROM flats WHERE society_id = s AND upper(flat_no) = upper(trim(p_data->>'flat_no')) AND deleted_at IS NULL;
    IF f IS NULL THEN RAISE EXCEPTION 'This flat number does not exist in the society.' USING ERRCODE = 'SC404'; END IF;
    IF EXISTS (SELECT 1 FROM users WHERE lower(email) = lower(p_data->>'email') AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'An account with this email already exists.' USING ERRCODE = 'SC409';
    END IF;

    INSERT INTO users (role_code, full_name, email, phone, password_hash, status)
    VALUES ('resident', p_data->>'full_name', lower(p_data->>'email'), p_data->>'phone', p_hash, 'pending') RETURNING id INTO u;
    INSERT INTO user_societies VALUES (u, s);
    INSERT INTO residents (society_id, flat_id, user_id, full_name, email, phone, resident_type, status)
    VALUES (s, f, u, p_data->>'full_name', lower(p_data->>'email'), p_data->>'phone', p_data->>'resident_type', 'pending');
    PERFORM fn_notify(s, fn_role_users(s, 'admin'), 'New registration request',
        (p_data->>'full_name') || ' registered for flat ' || upper(p_data->>'flat_no'), 'registration', '/users');
    INSERT INTO audit_logs (society_id, user_id, action, entity, entity_id, ip) VALUES (s, u, 'register', 'users', u, p_ip);
    RETURN jsonb_build_object('id', u, 'status', 'pending');
END $$;

-- ------------------------------------------------------------ user administration
CREATE OR REPLACE FUNCTION fn_user_list(p_ctx jsonb, p_params jsonb) RETURNS jsonb LANGUAGE plpgsql STABLE AS $$
DECLARE
    a record;
    v_search text := '%' || COALESCE(trim(p_params->>'search'), '') || '%';
    v_role text := NULLIF(p_params->>'role', '');
    v_status text := NULLIF(p_params->>'status', '');
    v_page int := GREATEST(COALESCE((p_params->>'page')::int, 1), 1);
    v_size int := LEAST(GREATEST(COALESCE((p_params->>'page_size')::int, 20), 1), 200);
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    RETURN (
        WITH f AS (
            SELECT u.id, u.full_name, u.email, u.phone, u.role_code, u.is_super, u.status, u.last_login_at, u.created_at,
                   (SELECT string_agg(fl.flat_no || CASE WHEN r.status = 'pending' THEN ' (pending)' ELSE '' END, ', ')
                      FROM residents r JOIN flats fl ON fl.id = r.flat_id
                     WHERE r.user_id = u.id AND r.society_id = a.sid AND r.deleted_at IS NULL AND r.status <> 'moved_out') AS flat_nos
              FROM users u
             WHERE u.deleted_at IS NULL
               AND (EXISTS (SELECT 1 FROM user_societies us WHERE us.user_id = u.id AND us.society_id = a.sid) OR (a.is_super AND u.is_super))
               AND (a.is_super OR NOT u.is_super)
               AND (u.full_name ILIKE v_search OR u.email ILIKE v_search OR COALESCE(u.phone, '') ILIKE v_search)
               AND (v_role IS NULL OR u.role_code = v_role)
               AND (v_status IS NULL OR u.status = v_status))
        SELECT jsonb_build_object('total', (SELECT count(*) FROM f), 'page', v_page, 'page_size', v_size,
            'items', COALESCE((SELECT jsonb_agg(to_jsonb(p)) FROM (SELECT * FROM f ORDER BY (status = 'pending') DESC, full_name
                      LIMIT v_size OFFSET (v_page - 1) * v_size) p), '[]')));
END $$;

-- Common guard: the target user must be manageable by this administrator.
CREATE OR REPLACE FUNCTION fn_user_guard(p_ctx jsonb, p_id bigint) RETURNS users LANGUAGE plpgsql STABLE AS $$
DECLARE a record; u users;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    SELECT * INTO u FROM users x WHERE x.id = p_id AND x.deleted_at IS NULL
        AND (a.is_super OR (NOT x.is_super AND EXISTS (SELECT 1 FROM user_societies us WHERE us.user_id = x.id AND us.society_id = a.sid)));
    IF NOT FOUND THEN RAISE EXCEPTION 'User not found.' USING ERRCODE = 'SC404'; END IF;
    -- an account shared with a society the caller does not manage is reserved for the super administrator,
    -- otherwise resetting its password would open that other society
    IF NOT a.is_super AND EXISTS (SELECT 1 FROM user_societies t WHERE t.user_id = u.id
           AND NOT EXISTS (SELECT 1 FROM user_societies mine WHERE mine.user_id = a.uid AND mine.society_id = t.society_id)) THEN
        RAISE EXCEPTION 'This account also belongs to another society. Ask the super administrator to change it.' USING ERRCODE = 'SC403';
    END IF;
    RETURN u;
END $$;

CREATE OR REPLACE FUNCTION fn_user_create(p_ctx jsonb, p_data jsonb, p_hash text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; v_id bigint; v_flat bigint := NULLIF(p_data->>'flat_id', '')::bigint; v_res bigint := NULLIF(p_data->>'resident_id', '')::bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    PERFORM fn_require(a.role, 'admin');
    PERFORM fn_require_society(a.sid);
    IF EXISTS (SELECT 1 FROM users WHERE lower(email) = lower(p_data->>'email') AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'An account with this email already exists.' USING ERRCODE = 'SC409';
    END IF;
    IF v_res IS NOT NULL AND NOT EXISTS (SELECT 1 FROM residents WHERE id = v_res AND society_id = a.sid AND user_id IS NULL AND deleted_at IS NULL) THEN
        RAISE EXCEPTION 'This resident already has a login or was not found.' USING ERRCODE = 'SC409';
    END IF;
    PERFORM fn_check_refs('residents', jsonb_strip_nulls(jsonb_build_object('flat_id', v_flat)), a.sid, a.uid, a.role);

    INSERT INTO users (role_code, full_name, email, phone, password_hash)
    VALUES (p_data->>'role_code', p_data->>'full_name', lower(p_data->>'email'), p_data->>'phone', p_hash) RETURNING id INTO v_id;
    INSERT INTO user_societies VALUES (v_id, a.sid);

    IF v_res IS NOT NULL THEN
        UPDATE residents SET user_id = v_id WHERE id = v_res;
    ELSIF v_flat IS NOT NULL THEN
        INSERT INTO residents (society_id, flat_id, user_id, full_name, email, phone, resident_type)
        VALUES (a.sid, v_flat, v_id, p_data->>'full_name', lower(p_data->>'email'), p_data->>'phone',
                COALESCE(NULLIF(p_data->>'resident_type', ''), 'owner'));
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'create', 'users', v_id, p_data);
    RETURN jsonb_build_object('id', v_id);
END $$;

CREATE OR REPLACE FUNCTION fn_user_update(p_ctx jsonb, p_id bigint, p_data jsonb, p_hash text DEFAULT NULL) RETURNS jsonb
LANGUAGE plpgsql AS $$
DECLARE a record; u users; v_status text := NULLIF(p_data->>'status', ''); v_role text := NULLIF(p_data->>'role_code', '');
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    u := fn_user_guard(p_ctx, p_id);
    IF p_id = a.uid AND ((v_role IS NOT NULL AND v_role <> u.role_code) OR (v_status IS NOT NULL AND v_status <> u.status)) THEN
        RAISE EXCEPTION 'You cannot change your own role or status.' USING ERRCODE = 'SC409';
    END IF;
    UPDATE users SET full_name = COALESCE(NULLIF(p_data->>'full_name', ''), full_name),
                     phone = CASE WHEN p_data ? 'phone' THEN p_data->>'phone' ELSE phone END,
                     role_code = COALESCE(v_role, role_code),
                     status = COALESCE(v_status, status),
                     password_hash = COALESCE(p_hash, password_hash),
                     failed_attempts = 0, locked_until = NULL
     WHERE id = p_id;
    IF u.status = 'pending' AND v_status = 'active' THEN
        UPDATE residents SET status = 'active' WHERE user_id = p_id AND status = 'pending' AND deleted_at IS NULL;
        PERFORM fn_notify(a.sid, ARRAY[p_id], 'Registration approved', 'Welcome to SocietyConnect.', 'registration', '/dashboard');
    END IF;
    IF v_status = 'disabled' OR p_hash IS NOT NULL THEN
        UPDATE refresh_tokens SET revoked_at = now() - interval '1 minute' WHERE user_id = p_id AND revoked_at IS NULL;
    END IF;
    PERFORM fn_audit(p_ctx, a.sid, 'update', 'users', p_id, p_data);
    RETURN jsonb_build_object('id', p_id);
END $$;

CREATE OR REPLACE FUNCTION fn_user_delete(p_ctx jsonb, p_id bigint) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; u users;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    u := fn_user_guard(p_ctx, p_id);
    IF p_id = a.uid THEN RAISE EXCEPTION 'You cannot delete your own account.' USING ERRCODE = 'SC409'; END IF;
    UPDATE users SET deleted_at = now(), status = 'disabled' WHERE id = p_id;
    UPDATE refresh_tokens SET revoked_at = now() - interval '1 minute' WHERE user_id = p_id AND revoked_at IS NULL;
    -- a rejected registration leaves no resident record behind; approved residents keep their history without a login
    UPDATE residents SET deleted_at = now() WHERE user_id = p_id AND status = 'pending';
    UPDATE residents SET user_id = NULL WHERE user_id = p_id AND status <> 'pending';
    PERFORM fn_audit(p_ctx, a.sid, 'delete', 'users', p_id, jsonb_build_object('email', u.email));
    RETURN jsonb_build_object('deleted', true);
END $$;

-- Gives an existing user (for example an administrator) access to the current society.
CREATE OR REPLACE FUNCTION fn_user_grant_society(p_ctx jsonb, p_email text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE a record; v_id bigint;
BEGIN
    SELECT * INTO a FROM fn_actor(p_ctx);
    IF NOT a.is_super THEN RAISE EXCEPTION 'Only the super administrator can share users between societies.' USING ERRCODE = 'SC403'; END IF;
    SELECT id INTO v_id FROM users WHERE lower(email) = lower(p_email) AND deleted_at IS NULL;
    IF v_id IS NULL THEN RAISE EXCEPTION 'User not found.' USING ERRCODE = 'SC404'; END IF;
    INSERT INTO user_societies VALUES (v_id, a.sid) ON CONFLICT DO NOTHING;
    PERFORM fn_audit(p_ctx, a.sid, 'grant_access', 'users', v_id);
    RETURN jsonb_build_object('id', v_id);
END $$;

-- First-run bootstrap of the super administrator.
CREATE OR REPLACE FUNCTION fn_bootstrap_needed() RETURNS jsonb LANGUAGE sql STABLE AS $$
    SELECT to_jsonb(NOT EXISTS (SELECT 1 FROM users));
$$;

CREATE OR REPLACE FUNCTION fn_bootstrap_super(p_name text, p_email text, p_hash text) RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE v_id bigint;
BEGIN
    IF EXISTS (SELECT 1 FROM users) THEN
        RAISE EXCEPTION 'Users already exist.' USING ERRCODE = 'SC409';
    END IF;
    INSERT INTO users (role_code, full_name, email, password_hash, is_super)
    VALUES ('admin', p_name, lower(p_email), p_hash, true) RETURNING id INTO v_id;
    RETURN to_jsonb(v_id);
END $$;
