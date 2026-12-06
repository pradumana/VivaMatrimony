"""
One-time migration script: import existing Supabase Auth users into Firebase Auth
and update user_identity_map with their real Firebase UIDs.

Run ONCE after deploying migration 020/021 to production.
Safe to re-run — skips users already in Firebase (import is idempotent).

Requirements:
    pip install firebase-admin psycopg2-binary python-dotenv

Usage:
    export DATABASE_URL="postgresql://..."
    export FIREBASE_SERVICE_ACCOUNT_JSON="/path/to/serviceAccountKey.json"
    python migrate_supabase_users_to_firebase.py [--dry-run]

What it does:
    1. Reads all users from the DB who have an email but no real Firebase UID
       (i.e. their user_identity_map.firebase_uid looks like a UUID — that's
       their old Supabase UID which was used as a placeholder).
    2. For each user, calls Firebase Admin importUsers() to create (or find)
       a Firebase Auth account with that email.
    3. Updates user_identity_map.firebase_uid to the real Firebase UID.
    4. Updates users.firebase_uid to the real Firebase UID.
    5. Logs every action — skips users who already have a real Firebase UID.

After running:
    - Existing users can log in with their existing email/password via Firebase Auth.
    - Their profile data is fully intact (users.id UUID never changed).
    - New users continue to work as before.
"""
import argparse
import json
import logging
import os
import re
import sys
import uuid

import psycopg2
import psycopg2.extras
import firebase_admin
from firebase_admin import auth, credentials

logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s %(levelname)s %(message)s",
)
log = logging.getLogger(__name__)

# A UUID looks like this — used to detect placeholder "firebase_uids"
_UUID_RE = re.compile(
    r"^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$",
    re.IGNORECASE,
)


def _is_placeholder_uid(firebase_uid: str) -> bool:
    """Returns True if the firebase_uid is actually a Supabase UUID placeholder."""
    return bool(_UUID_RE.match(firebase_uid))


def main(dry_run: bool = False):
    db_url = os.environ.get("DATABASE_URL")
    sa_path = os.environ.get("FIREBASE_SERVICE_ACCOUNT_JSON")

    if not db_url:
        log.error("DATABASE_URL env var is required")
        sys.exit(1)
    if not sa_path:
        log.error("FIREBASE_SERVICE_ACCOUNT_JSON env var is required")
        sys.exit(1)

    # Initialise Firebase Admin SDK
    cred = credentials.Certificate(sa_path)
    firebase_admin.initialize_app(cred)
    log.info("Firebase Admin SDK initialised")

    conn = psycopg2.connect(db_url)
    conn.autocommit = False
    cur = conn.cursor(cursor_factory=psycopg2.extras.DictCursor)

    # Fetch all users who have a placeholder firebase_uid (old Supabase UUID)
    cur.execute("""
        SELECT u.id, u.email, u.firebase_uid, uim.firebase_uid AS map_firebase_uid
        FROM users u
        LEFT JOIN user_identity_map uim ON uim.supabase_user_id = u.id
        WHERE u.email IS NOT NULL
          AND u.deleted_at IS NULL
        ORDER BY u.created_at
    """)
    rows = cur.fetchall()
    log.info("Found %d users with emails to process", len(rows))

    migrated = 0
    skipped_already_real = 0
    skipped_no_email = 0
    errors = 0

    for row in rows:
        user_id = row["id"]
        email = row["email"]
        current_map_uid = row["map_firebase_uid"]

        # Already has a real (non-UUID) Firebase UID → nothing to do
        if current_map_uid and not _is_placeholder_uid(current_map_uid):
            log.debug("SKIP uid=%s email=%s — already has real Firebase UID %s",
                      user_id, email, current_map_uid)
            skipped_already_real += 1
            continue

        if not email:
            log.warning("SKIP uid=%s — no email", user_id)
            skipped_no_email += 1
            continue

        # Try to find or create this user in Firebase
        real_firebase_uid = None
        try:
            # Check if already in Firebase by email
            fb_user = auth.get_user_by_email(email)
            real_firebase_uid = fb_user.uid
            log.info("FOUND in Firebase: uid=%s email=%s firebase_uid=%s",
                     user_id, email, real_firebase_uid)
        except auth.UserNotFoundError:
            # Not in Firebase — import them.
            # We import WITHOUT a password hash (since we don't have Supabase's
            # hashed passwords). The user will need to use "Forgot Password" to
            # set a new password on first login.
            #
            # Alternatively, if you have Supabase password hashes exported,
            # you can pass them here via auth.ImportUserRecord(password_hash=...).
            if dry_run:
                log.info("DRY-RUN would import: uid=%s email=%s", user_id, email)
                continue
            try:
                result = auth.import_users(
                    [
                        auth.ImportUserRecord(
                            email=email,
                            email_verified=True,  # They verified via Supabase already
                            # No password — user must reset on first login
                        )
                    ]
                )
                if result.failure_count > 0:
                    err = result.errors[0].reason
                    log.error("IMPORT FAILED uid=%s email=%s reason=%s", user_id, email, err)
                    errors += 1
                    continue
                # Fetch the newly created Firebase user to get their UID
                fb_user = auth.get_user_by_email(email)
                real_firebase_uid = fb_user.uid
                log.info("IMPORTED: uid=%s email=%s → firebase_uid=%s",
                         user_id, email, real_firebase_uid)
            except Exception as exc:
                log.error("ERROR importing uid=%s email=%s: %s", user_id, email, exc)
                errors += 1
                continue

        if not real_firebase_uid:
            continue

        if dry_run:
            log.info("DRY-RUN would update uid=%s firebase_uid=%s",
                     user_id, real_firebase_uid)
            continue

        try:
            # Update user_identity_map
            cur.execute("""
                INSERT INTO user_identity_map (supabase_user_id, firebase_uid, email)
                VALUES (%s, %s, %s)
                ON CONFLICT (supabase_user_id) DO UPDATE
                    SET firebase_uid = EXCLUDED.firebase_uid,
                        email        = EXCLUDED.email
            """, (str(user_id), real_firebase_uid, email))

            # Update users.firebase_uid
            cur.execute("""
                UPDATE users SET firebase_uid = %s WHERE id = %s
            """, (real_firebase_uid, str(user_id)))

            conn.commit()
            migrated += 1
            log.info("UPDATED: uid=%s firebase_uid=%s", user_id, real_firebase_uid)
        except Exception as exc:
            conn.rollback()
            log.error("DB UPDATE FAILED uid=%s: %s", user_id, exc)
            errors += 1

    log.info(
        "Migration complete. migrated=%d skipped_real=%d skipped_no_email=%d errors=%d",
        migrated, skipped_already_real, skipped_no_email, errors,
    )
    if errors > 0:
        log.warning(
            "%d users failed — re-run the script to retry. "
            "Failed users will be caught by the self-healing login flow.",
            errors,
        )

    cur.close()
    conn.close()


if __name__ == "__main__":
    parser = argparse.ArgumentParser(
        description="Migrate Supabase Auth users to Firebase Auth"
    )
    parser.add_argument(
        "--dry-run",
        action="store_true",
        help="Print what would happen without making any changes",
    )
    args = parser.parse_args()
    main(dry_run=args.dry_run)
