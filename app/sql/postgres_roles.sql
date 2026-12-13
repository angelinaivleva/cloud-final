-- Least-privilege roles for the helpdesk database (PostgreSQL 18).
-- This is exactly what terraform/templates/postgres.sh.tftpl runs on a new
-- primary at first boot. Passwords are never in this file: they are read
-- from SSM Parameter Store into environment variables and pulled in with
-- \getenv, so they do not appear in the process list or in git.
--   sudo -u postgres --preserve-env=ADMIN_PW,RW_PW,RO_PW,REPL_PW,MON_PW psql -f postgres_roles.sql
-- Server-side password policy (variant: min 15 chars + symbol) is enforced by
-- the credcheck extension (shared_preload_libraries):
--   credcheck.password_min_length = 15, credcheck.password_min_special = 1
\getenv admin_pw ADMIN_PW
\getenv rw_pw RW_PW
\getenv ro_pw RO_PW
\getenv repl_pw REPL_PW
\getenv mon_pw MON_PW
SET password_encryption = 'scram-sha-256';

CREATE ROLE admin      LOGIN CREATEROLE CREATEDB PASSWORD :'admin_pw';  -- DBA / migrations
CREATE ROLE app_rw     LOGIN CONNECTION LIMIT 50 PASSWORD :'rw_pw';     -- the app
CREATE ROLE app_ro     LOGIN CONNECTION LIMIT 10 PASSWORD :'ro_pw';     -- reports, read replica
CREATE ROLE replicator LOGIN REPLICATION         PASSWORD :'repl_pw';   -- streaming replication only
CREATE ROLE monitor    LOGIN CONNECTION LIMIT 5  PASSWORD :'mon_pw';    -- postgres_exporter
GRANT pg_monitor TO monitor;

CREATE DATABASE helpdesk OWNER admin;
\c helpdesk
REVOKE ALL ON DATABASE helpdesk FROM PUBLIC;
GRANT CONNECT ON DATABASE helpdesk TO admin, app_rw, app_ro;
REVOKE ALL ON SCHEMA public FROM PUBLIC;
GRANT USAGE, CREATE ON SCHEMA public TO admin;
-- the app creates its tickets table ("items") on startup, so app_rw needs CREATE
GRANT USAGE, CREATE ON SCHEMA public TO app_rw;
GRANT USAGE ON SCHEMA public TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE app_rw IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;
ALTER DEFAULT PRIVILEGES FOR ROLE admin  IN SCHEMA public GRANT SELECT, INSERT, UPDATE, DELETE ON TABLES TO app_rw;
ALTER DEFAULT PRIVILEGES FOR ROLE admin  IN SCHEMA public GRANT SELECT ON TABLES TO app_ro;

-- Denied by design (checked by ops/db-check-roles.sh):
--   app_ro: INSERT/UPDATE/DELETE  -> permission denied
--   app_rw: CREATE ROLE, DROP DATABASE -> permission denied
--   anyone: a password shorter than 15 chars or without a symbol -> rejected by credcheck
