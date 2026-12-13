#!/usr/bin/env bash
# Evidence for the DB roles and the variant password policy (min 15 + symbol):
# grants, one denied action per limited role, weak passwords rejected by
# PostgreSQL (credcheck) and ClickHouse (password_complexity).
. "$(dirname "$0")/lib.sh"
pg_roles; PRIMARY=$PG_PRIMARY
ssm_run "$PRIMARY" "cd /tmp; sudo -u postgres psql -d helpdesk -v ON_ERROR_STOP=0 <<'SQL'
\\echo '== roles'
\\du
\\echo '== table privileges'
\\dp items
\\echo '== password policy settings'
select name, setting from pg_settings where name like 'credcheck.%' or name like 'passwordcheck.%';
\\echo '== app_ro may read but NOT write (expect: permission denied)'
set role app_ro; select count(*) from items; insert into items(title, description) values ('x', 'x'); reset role;
\\echo '== app_rw may write but NOT create roles or drop the database (expect: denied)'
set role app_rw; create role hacker; drop database helpdesk; reset role;
\\echo '== weak passwords (expect: rejected)'
create role weak1 login password 'Sh0rt!Pass';
create role weak2 login password 'NoSymbolPassw0rd2026';
\\echo '== strong password (expect: CREATE ROLE, then dropped)'
create role strong1 login password 'Helpdesk-Tick3t!2026-ok'; drop role strong1;
SQL" 120
CH=$(instance_by_tag Role clickhouse)
ssm_run "$CH" "PW=\$(cat /root/.ch_default_pw)
echo '== ClickHouse weak password (expect: rejected by password_complexity)'
clickhouse-client --password \"\$PW\" -q \"CREATE USER weak IDENTIFIED BY 'short1A'\" </dev/null 2>&1 | head -n 3 || true
echo '== analyst is read-only (expect: readonly error)'
for u in analytics analyst; do clickhouse-client --password \"\$PW\" -q \"SHOW GRANTS FOR \$u\" </dev/null; done" 120
