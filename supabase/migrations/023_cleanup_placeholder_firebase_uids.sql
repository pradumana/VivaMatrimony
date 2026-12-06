-- =============================================================================
-- Migration 023: Document placeholder firebase_uid entries
--
-- Context:
--   Migration 020 backfilled user_identity_map using the Supabase Auth UUID
--   as a placeholder firebase_uid (because the real Firebase UIDs were not yet
--   known). These look like: "a1b2c3d4-e5f6-7890-abcd-ef1234567890".
--
-- Real Firebase UIDs look like: "abc123XYZ456" (28-char alphanumeric, no dashes).
--
-- This migration adds a flag column so the backend can distinguish real UIDs
-- from placeholders, and adds an index for the email-based fallback lookup
-- used in auth_middleware.py and auth_service.py.
--
-- The placeholders are overwritten at first login (self-healing in the backend).
-- Run migrate_supabase_users_to_firebase.py to bulk-migrate all existing users.
-- =============================================================================

-- Index to speed up the email-based fallback login lookup in auth_middleware.py
-- (used when a firebase_uid has no matching user_identity_map row).
CREATE INDEX IF NOT EXISTS idx_users_email_active
    ON users (email)
    WHERE email IS NOT NULL AND deleted_at IS NULL;

-- Mark placeholder entries so monitoring can track migration progress.
-- A placeholder firebase_uid is a UUID-shaped string (36 chars with dashes).
ALTER TABLE user_identity_map
    ADD COLUMN IF NOT EXISTS is_placeholder BOOLEAN NOT NULL DEFAULT FALSE;

UPDATE user_identity_map
SET is_placeholder = TRUE
WHERE firebase_uid ~ '^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$'
  AND is_placeholder = FALSE;

COMMENT ON COLUMN user_identity_map.is_placeholder IS
    'TRUE if firebase_uid is a Supabase Auth UUID placeholder (migration 020 backfill). '
    'Set to FALSE once the real Firebase UID is written at first login or by the '
    'migrate_supabase_users_to_firebase.py script.';

-- Monitoring query: how many users still have placeholder UIDs?
-- SELECT COUNT(*) FROM user_identity_map WHERE is_placeholder = TRUE;
-- Expected: 0 after migrate_supabase_users_to_firebase.py has run successfully.
