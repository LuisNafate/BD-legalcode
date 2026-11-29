-- Run separately as a deployment administrator after all business migrations.
-- Credentials and LOGIN grants are configured by the environment administrator.
DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='legalcode_owner') THEN
        CREATE ROLE legalcode_owner NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='legalcode_app') THEN
        CREATE ROLE legalcode_app NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='legalcode_readonly') THEN
        CREATE ROLE legalcode_readonly NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname='legalcode_migrator') THEN
        CREATE ROLE legalcode_migrator NOLOGIN;
    END IF;
END;
$$;

REVOKE CREATE ON SCHEMA public FROM PUBLIC;
REVOKE ALL ON ALL TABLES IN SCHEMA public FROM PUBLIC;
REVOKE EXECUTE ON ALL FUNCTIONS IN SCHEMA public FROM PUBLIC;
GRANT USAGE ON SCHEMA public TO legalcode_app,legalcode_readonly;
GRANT USAGE,CREATE ON SCHEMA public TO legalcode_migrator;
GRANT SELECT,INSERT,UPDATE ON ALL TABLES IN SCHEMA public TO legalcode_app;
DO $$ BEGIN
    IF to_regclass('public.django_session') IS NOT NULL THEN
        GRANT DELETE ON public.django_session TO legalcode_app;
    END IF;
END $$;
GRANT USAGE,SELECT ON ALL SEQUENCES IN SCHEMA public TO legalcode_app;
REVOKE UPDATE ON attempt_answer,attempt_item,document_acceptance,suppression_ledger,admin_audit_log,security_event FROM legalcode_app;
REVOKE ALL ON schema_migration FROM legalcode_app;
GRANT SELECT ON learning_metrics TO legalcode_readonly;
GRANT EXECUTE ON ALL FUNCTIONS IN SCHEMA public TO legalcode_app;
GRANT legalcode_owner TO legalcode_migrator;
-- The API enforces per-owner authorization for every request. Clients never connect as legalcode_app.
-- Supabase RLS without policies would block this non-owner runtime role. Use explicit
-- policies for this role if enabling RLS, then test the role before deployment.
