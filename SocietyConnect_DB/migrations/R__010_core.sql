-- Shared helper functions.
-- Error codes understood by the API: SC400 invalid, SC401 unauthenticated, SC403 forbidden,
-- SC404 not found, SC409 conflict.

-- Resolves who is calling and which society they are acting in. Never trusts a role sent by the client.
CREATE OR REPLACE FUNCTION fn_actor(p_ctx jsonb)
RETURNS TABLE (uid bigint, sid bigint, role text, is_super boolean, flat_ids bigint[], building_ids bigint[])
LANGUAGE plpgsql STABLE AS $$
DECLARE
    u        users%ROWTYPE;
    v_sid    bigint := NULLIF(p_ctx->>'sid','')::bigint;
    v_allowed bigint[];
BEGIN
    SELECT * INTO u FROM users x
     WHERE x.id = NULLIF(p_ctx->>'uid','')::bigint AND x.deleted_at IS NULL AND x.status = 'active';
    IF NOT FOUND THEN
        RAISE EXCEPTION 'Your session is no longer valid. Please sign in again.' USING ERRCODE = 'SC401';
    END IF;

    IF u.is_super THEN
        SELECT COALESCE(array_agg(s.id ORDER BY s.id), '{}') INTO v_allowed FROM societies s WHERE s.deleted_at IS NULL;
    ELSE
        SELECT COALESCE(array_agg(s.id ORDER BY s.id), '{}') INTO v_allowed
          FROM user_societies us JOIN societies s ON s.id = us.society_id AND s.deleted_at IS NULL
         WHERE us.user_id = u.id;
    END IF;

    IF v_sid IS NULL THEN
        v_sid := v_allowed[1];
    ELSIF NOT (v_sid = ANY (v_allowed)) THEN
        RAISE EXCEPTION 'You do not have access to this society.' USING ERRCODE = 'SC403';
    END IF;

    uid := u.id; sid := v_sid; role := u.role_code; is_super := u.is_super;
    SELECT COALESCE(array_agg(DISTINCT r.flat_id), '{}'), COALESCE(array_agg(DISTINCT f.building_id), '{}')
      INTO flat_ids, building_ids
      FROM residents r JOIN flats f ON f.id = r.flat_id AND f.deleted_at IS NULL
     WHERE r.user_id = u.id AND r.society_id = v_sid AND r.status = 'active' AND r.deleted_at IS NULL;
    RETURN NEXT;
END $$;

CREATE OR REPLACE FUNCTION fn_require(p_role text, VARIADIC p_roles text[]) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    IF NOT (p_role = ANY (p_roles)) THEN
        RAISE EXCEPTION 'You do not have permission to perform this action.' USING ERRCODE = 'SC403';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION fn_require_society(p_sid bigint) RETURNS void
LANGUAGE plpgsql IMMUTABLE AS $$
BEGIN
    IF p_sid IS NULL THEN
        RAISE EXCEPTION 'Create or select a society first.' USING ERRCODE = 'SC400';
    END IF;
END $$;

CREATE OR REPLACE FUNCTION fn_next_number(p_sid bigint, p_key text) RETURNS bigint
LANGUAGE sql AS $$
    INSERT INTO counters AS c (society_id, key, value) VALUES (p_sid, p_key, 1)
    ON CONFLICT (society_id, key) DO UPDATE SET value = c.value + 1
    RETURNING value;
$$;

CREATE OR REPLACE FUNCTION fn_audit(p_ctx jsonb, p_sid bigint, p_action text, p_entity text, p_id bigint, p_details jsonb DEFAULT NULL)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO audit_logs (society_id, user_id, action, entity, entity_id, details, ip)
    VALUES (p_sid, NULLIF(p_ctx->>'uid','')::bigint, p_action, p_entity, p_id,
            p_details - 'password_hash' - 'id_proof_enc' - 'otp', p_ctx->>'ip');
$$;

CREATE OR REPLACE FUNCTION fn_notify(p_sid bigint, p_users bigint[], p_title text, p_body text, p_type text, p_link text)
RETURNS void LANGUAGE sql AS $$
    INSERT INTO notifications (society_id, user_id, title, body, type, link)
    SELECT p_sid, u.id, p_title, left(p_body, 500), p_type, p_link
      FROM users u
     WHERE u.id = ANY (p_users) AND u.deleted_at IS NULL AND u.status = 'active';
$$;

CREATE OR REPLACE FUNCTION fn_role_users(p_sid bigint, VARIADIC p_roles text[]) RETURNS bigint[]
LANGUAGE sql STABLE AS $$
    SELECT COALESCE(array_agg(u.id), '{}') FROM users u
      JOIN user_societies us ON us.user_id = u.id AND us.society_id = p_sid
     WHERE u.role_code = ANY (p_roles) AND u.deleted_at IS NULL AND u.status = 'active';
$$;

CREATE OR REPLACE FUNCTION fn_flat_users(p_flat bigint) RETURNS bigint[]
LANGUAGE sql STABLE AS $$
    SELECT COALESCE(array_agg(DISTINCT r.user_id), '{}') FROM residents r
     WHERE r.flat_id = p_flat AND r.user_id IS NOT NULL AND r.status = 'active' AND r.deleted_at IS NULL;
$$;

-- Residents and committee of one building, or of the whole society when p_building is null.
CREATE OR REPLACE FUNCTION fn_audience_users(p_sid bigint, p_building bigint) RETURNS bigint[]
LANGUAGE sql STABLE AS $$
    SELECT CASE WHEN p_building IS NULL THEN
        fn_role_users(p_sid, 'resident', 'committee')
    ELSE
        (SELECT COALESCE(array_agg(DISTINCT r.user_id), '{}') FROM residents r
           JOIN flats f ON f.id = r.flat_id
          WHERE f.building_id = p_building AND r.society_id = p_sid AND r.user_id IS NOT NULL
            AND r.status = 'active' AND r.deleted_at IS NULL)
    END;
$$;

CREATE OR REPLACE FUNCTION fn_user_name(p_uid bigint) RETURNS text
LANGUAGE sql STABLE AS $$ SELECT full_name FROM users WHERE id = p_uid; $$;

CREATE OR REPLACE FUNCTION fn_random_code(p_len int) RETURNS text
LANGUAGE sql VOLATILE AS $$
    SELECT upper(substr(replace(gen_random_uuid()::text || gen_random_uuid()::text, '-', ''), 1, p_len));
$$;

CREATE OR REPLACE FUNCTION fn_random_otp() RETURNS text
LANGUAGE sql VOLATILE AS $$
    SELECT lpad(((('x' || substr(replace(gen_random_uuid()::text, '-', ''), 1, 7))::bit(28)::int) % 1000000)::text, 6, '0');
$$;

CREATE OR REPLACE FUNCTION fn_mask_phone(p text) RETURNS text
LANGUAGE sql IMMUTABLE AS $$
    SELECT CASE WHEN p IS NULL OR length(p) < 6 THEN p
                ELSE left(p, 2) || repeat('•', 4) || right(p, 4) END;
$$;

-- Blocks cross-society references: every foreign key value being written must belong to the same society.
CREATE OR REPLACE FUNCTION fn_check_refs(p_table text, p_data jsonb, p_sid bigint, p_uid bigint, p_role text)
RETURNS void LANGUAGE plpgsql STABLE AS $$
DECLARE
    fk record;
    v_id bigint;
    v_ok boolean;
BEGIN
    FOR fk IN
        SELECT a.attname AS col, rt.relname AS ref_table
          FROM pg_constraint c
          JOIN pg_class t  ON t.oid = c.conrelid
          JOIN pg_class rt ON rt.oid = c.confrelid
          JOIN pg_attribute a ON a.attrelid = c.conrelid AND a.attnum = c.conkey[1]
         WHERE c.contype = 'f' AND array_length(c.conkey, 1) = 1
           AND t.relname = p_table AND t.relnamespace = quote_ident(current_schema())::regnamespace
    LOOP
        CONTINUE WHEN fk.col = 'society_id' OR NOT (p_data ? fk.col) OR p_data->>fk.col IS NULL;
        v_id := (p_data->>fk.col)::bigint;

        IF fk.ref_table = 'users' THEN
            SELECT EXISTS (SELECT 1 FROM user_societies WHERE user_id = v_id AND society_id = p_sid) INTO v_ok;
        ELSIF fk.ref_table = 'files' THEN
            -- a file can only be attached by the person who uploaded it (or an administrator)
            SELECT EXISTS (SELECT 1 FROM files WHERE id = v_id AND society_id = p_sid
                              AND (uploaded_by = p_uid OR p_role = 'admin')) INTO v_ok;
        ELSIF fk.ref_table = 'societies' OR fk.ref_table = 'roles' THEN
            v_ok := true;
        ELSE
            EXECUTE format('SELECT EXISTS (SELECT 1 FROM %I WHERE id = $1 AND society_id = $2)', fk.ref_table)
               INTO v_ok USING v_id, p_sid;
        END IF;

        IF NOT v_ok THEN
            RAISE EXCEPTION 'Selected % is not valid for this society.', replace(replace(fk.col, '_file_id', ' file'), '_id', '')
                USING ERRCODE = 'SC400';
        END IF;
    END LOOP;
END $$;
