-- Execute under a maintenance role. Record backup/restore evidence separately.
DELETE FROM security_event WHERE created_at < statement_timestamp() - interval '90 days';

-- The worker sends notices and sets inactivity_notice_at atomically with outbox.
SELECT public_uuid FROM user_account
WHERE status IN ('ACTIVE','INACTIVE') AND inactivity_notice_at IS NULL
  AND coalesce(last_activity_at,created_at) < statement_timestamp() - interval '12 months';

-- The suppression worker executes the three-store saga after this deadline.
SELECT public_uuid,deletion_scheduled_at FROM user_account
WHERE status='PENDING_DELETION' AND deletion_scheduled_at<=statement_timestamp();
