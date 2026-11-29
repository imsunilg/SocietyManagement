-- pgcrypto ships with PostgreSQL; used to encrypt identity-proof numbers.
CREATE EXTENSION IF NOT EXISTS pgcrypto;

CREATE OR REPLACE FUNCTION fn_encrypt(p_text text, p_key text) RETURNS jsonb LANGUAGE sql AS $$
    SELECT to_jsonb(armor(pgp_sym_encrypt(p_text, p_key, 'cipher-algo=aes256')));
$$;

CREATE OR REPLACE FUNCTION fn_decrypt(p_token text, p_key text) RETURNS jsonb LANGUAGE plpgsql AS $$
BEGIN
    RETURN to_jsonb(pgp_sym_decrypt(dearmor(p_token), p_key));
EXCEPTION WHEN OTHERS THEN
    RETURN NULL;  -- wrong key or damaged value
END $$;
