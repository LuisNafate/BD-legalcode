BEGIN;

ALTER TABLE user_account ADD COLUMN email_verified_at timestamptz;

COMMIT;
