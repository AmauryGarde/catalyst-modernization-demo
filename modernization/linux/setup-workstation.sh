#!/bin/bash
# Modernization workstation bootstrap. Runs once as root through cloud-init (VM customData).
# Installs the tooling used by the GitHub Copilot modernization agent and brings up the Linux-capable
# part of the legacy Caldova estate (SQL Server 2019, Oracle XE 21c, Java "Home" app).
# Log: /var/log/cmdemo-setup.log      Status: /opt/caldova/status.txt
# __CALDOVA_REF__ is replaced by Bicep with the pinned commit of nishanil/caldova-ignite-demo.
set -euo pipefail
exec > >(tee -a /var/log/cmdemo-setup.log) 2>&1

CALDOVA_REF="__CALDOVA_REF__"
CALDOVA_URL="https://github.com/nishanil/caldova-ignite-demo.git"
ROOT=/opt/caldova
REPO=$ROOT/caldova-ignite-demo
ADMIN=$(getent passwd 1000 | cut -d: -f1)
export DEBIAN_FRONTEND=noninteractive

mkdir -p "$ROOT/bin"
status() { echo "$(date -u +%FT%TZ) $*" | tee -a "$ROOT/status.txt"; }
retry() { local n=0; until "$@"; do n=$((n + 1)); [ $n -ge 5 ] && return 1; sleep 10; done; }

status "stage 1/6: packages"
retry apt-get update -y
retry apt-get install -y ca-certificates curl gnupg git jq unzip openjdk-17-jdk maven postgresql-client

status "stage 2/6: docker, node, gh"
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu $(. /etc/os-release && echo "$VERSION_CODENAME") stable" \
  > /etc/apt/sources.list.d/docker.list
curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o /etc/apt/keyrings/githubcli.gpg
chmod go+r /etc/apt/keyrings/githubcli.gpg
echo "deb [arch=$(dpkg --print-architecture) signed-by=/etc/apt/keyrings/githubcli.gpg] https://cli.github.com/packages stable main" \
  > /etc/apt/sources.list.d/github-cli.list
retry bash -c 'curl -fsSL https://deb.nodesource.com/setup_22.x | bash -'
retry apt-get install -y docker-ce docker-ce-cli containerd.io docker-compose-plugin gh nodejs
# Azure CLI: the modernize CLI uses 'az login' to upload code insights to Catalyst
retry bash -c 'curl -fsSL https://aka.ms/InstallAzureCLIDeb | bash'
usermod -aG docker "$ADMIN"
systemctl enable --now docker

status "stage 3/6: modernize CLI"
# Official installer: https://aka.ms/ghcp-modernization-agent. Non-fatal: re-run it by hand if it fails.
curl -fsSL https://raw.githubusercontent.com/microsoft/modernize-cli/main/scripts/install.sh | sudo -u "$ADMIN" -H bash \
  || status "WARNING: modernize CLI install failed; run the installer from aka.ms/ghcp-modernization-agent"

status "stage 4/6: clone caldova-ignite-demo @ $CALDOVA_REF"
[ -d "$REPO/.git" ] || git clone --quiet "$CALDOVA_URL" "$REPO"
git -C "$REPO" fetch --quiet origin "$CALDOVA_REF" || true
git -C "$REPO" checkout --quiet "$CALDOVA_REF"

# Local-only synthetic credentials. Readable by root and the admin user, never printed in logs.
if [ ! -f "$ROOT/.env" ]; then
  gen() { echo "Aa9$(openssl rand -hex 12)"; } # alphanumeric, 27 bytes: valid for SQL Server and Oracle XE (<= 30)
  umask 077
  cat > "$ROOT/.env" <<EOF
AUTO_SQL_SA_PASSWORD=$(gen)
HOME_ORACLE_PASSWORD=$(gen)
POSTGRES_PASSWORD=$(gen)
CALDOVA_DEMO_PASSWORD=$(gen)
CALDOVA_HANDOFF_SECRET=$(gen)$(gen)
EOF
fi
chown root:"$ADMIN" "$ROOT/.env"; chmod 640 "$ROOT/.env"

# --- helper commands -------------------------------------------------------------------------------
cat > "$ROOT/bin/caldova-init-databases" <<'EOS'
#!/bin/bash
# Bash port of scripts/Initialize-LegacyDatabases.ps1 (schema + seed + routines + contract tests).
set -euo pipefail
cd /opt/caldova/caldova-ignite-demo
docker compose -p caldova-ignite-demo --env-file /opt/caldova/.env -f compose/linux/compose.yml up -d auto-sql home-oracle
for c in caldova-ignite-auto-sql caldova-ignite-home-oracle; do
  echo "waiting for $c ..."
  for _ in $(seq 1 120); do
    [ "$(docker inspect -f '{{.State.Health.Status}}' $c)" = healthy ] && break
    sleep 5
  done
  [ "$(docker inspect -f '{{.State.Health.Status}}' $c)" = healthy ] || { docker logs --tail 50 $c; exit 1; }
done

docker exec caldova-ignite-auto-sql bash -lc '
set -eu
SQLCMD="$(command -v sqlcmd || true)"
[ -z "$SQLCMD" ] && [ -x /opt/mssql-tools18/bin/sqlcmd ] && SQLCMD=/opt/mssql-tools18/bin/sqlcmd
[ -z "$SQLCMD" ] && [ -x /opt/mssql-tools/bin/sqlcmd ] && SQLCMD=/opt/mssql-tools/bin/sqlcmd
[ -n "$SQLCMD" ] || { echo "sqlcmd not found" >&2; exit 1; }
"$SQLCMD" -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -d master -b -Q "IF DB_ID('"'"'CaldovaAuto'"'"') IS NULL CREATE DATABASE CaldovaAuto"
cd /scripts
for s in 001-schema.sql 002-seed.sql 003-routines.sql validate.sql test-submit-claim.sql reset.sql validate.sql; do
  "$SQLCMD" -C -S localhost -U sa -P "$MSSQL_SA_PASSWORD" -d CaldovaAuto -b -i "$s"
done'

docker exec caldova-ignite-home-oracle bash -lc '
set -eu
cd /scripts
pw=${APP_USER_PASSWORD//\"/\"\"}
n=$(sqlplus -s / as sysdba <<SQL
SET HEADING OFF FEEDBACK OFF PAGESIZE 0 VERIFY OFF ECHO OFF
ALTER SESSION SET CONTAINER = XEPDB1;
SELECT COUNT(*) FROM DBA_USERS WHERE USERNAME = '"'"'CALDOVA_HOME'"'"';
EXIT
SQL
)
n=$(printf "%s" "$n" | tr -d "[:space:]")
if [ "$n" = "0" ]; then u="CREATE USER CALDOVA_HOME IDENTIFIED BY \"$pw\""; else u="ALTER USER CALDOVA_HOME IDENTIFIED BY \"$pw\" ACCOUNT UNLOCK"; fi
sqlplus -s / as sysdba <<SQL
WHENEVER SQLERROR EXIT SQL.SQLCODE
ALTER SESSION SET CONTAINER = XEPDB1;
$u;
GRANT CREATE SESSION, CREATE TABLE, CREATE SEQUENCE, CREATE PROCEDURE TO CALDOVA_HOME;
ALTER USER CALDOVA_HOME QUOTA UNLIMITED ON USERS;
EXIT
SQL
for s in 001-schema.sql 002-seed.sql 003-routines.sql validate.sql test-submit-claim.sql reset.sql validate.sql; do
  sqlplus -s /nolog <<SQL
WHENEVER SQLERROR EXIT SQL.SQLCODE
CONNECT CALDOVA_HOME/"$pw"@//localhost:1521/XEPDB1
SET DEFINE OFF
SET SERVEROUTPUT ON
@"$s"
EXIT
SQL
done'
echo "Both legacy database contracts passed."
EOS

cat > "$ROOT/bin/caldova-up" <<'EOS'
#!/bin/bash
# Start the Linux-capable legacy estate: SQL Server (Auto DB), Oracle XE + Java Home app.
set -euo pipefail
cd /opt/caldova/caldova-ignite-demo
/opt/caldova/bin/caldova-init-databases
docker compose -p caldova-ignite-demo --env-file /opt/caldova/.env -f compose/linux/compose.yml up -d --build home-web
for _ in $(seq 1 120); do
  [ "$(docker inspect -f '{{.State.Health.Status}}' caldova-ignite-home-web)" = healthy ] && { echo "Home is healthy: http://127.0.0.1:18091/actuator/health"; exit 0; }
  sleep 5
done
docker logs --tail 80 caldova-ignite-home-web; exit 1
EOS

cat > "$ROOT/bin/caldova-down" <<'EOS'
#!/bin/bash
# Stop containers; pass --purge to also delete the data volumes (full reset, then re-run caldova-up).
cd /opt/caldova/caldova-ignite-demo
docker compose -p caldova-ignite-demo --env-file /opt/caldova/.env -f compose/linux/compose.yml down ${1:+-v}
EOS

cat > "$ROOT/bin/caldova-status" <<'EOS'
#!/bin/bash
tail -n 20 /opt/caldova/status.txt
echo; docker ps --format 'table {{.Names}}\t{{.Status}}\t{{.Ports}}'
echo; curl -fsS http://127.0.0.1:18091/actuator/health && echo
EOS

cat > "$ROOT/bin/caldova-workcopy" <<'EOS'
#!/bin/bash
# Disposable, committed copy of the portfolio for 'modernize' (plan/execute REWRITE code).
set -euo pipefail
dest="${1:-$HOME/work/caldova}"
[ -e "$dest" ] && { echo "$dest already exists"; exit 1; }
mkdir -p "$(dirname "$dest")"
git clone --quiet /opt/caldova/caldova-ignite-demo "$dest"
git -C "$dest" checkout --quiet -b modernize-demo
python3 - "$dest" <<'PY'
import json, pathlib, sys
root = pathlib.Path(sys.argv[1])
apps = sorted(p.name for p in (root / "apps").iterdir() if p.is_dir())
cfg = [{"name": a, "path": str(root / "apps" / a)} for a in apps]
out = root / ".local"; out.mkdir(exist_ok=True)
(out / "repos.json").write_text(json.dumps(cfg, indent=2))
print(f"wrote {out/'repos.json'} ({len(apps)} apps)")
PY
echo "Work copy: $dest (branch modernize-demo). Next:  cd $dest && gh auth login && modernize"
EOS
chmod 755 "$ROOT"/bin/*
ln -sf "$ROOT"/bin/caldova-* /usr/local/bin/
echo 'export PATH="$PATH:$HOME/.local/bin"' > /etc/profile.d/cmdemo.sh

status "stage 5/6: pull images, start legacy databases + Home"
chown -R "$ADMIN":"$ADMIN" "$REPO"
retry docker pull mcr.microsoft.com/mssql/server:2019-latest
retry docker pull gvenzl/oracle-xe:21-slim-faststart
if /opt/caldova/bin/caldova-up; then
  status "stage 6/6: done (legacy stack healthy)"
else
  status "stage 6/6: FAILED to start the legacy stack; run 'caldova-status' and read /var/log/cmdemo-setup.log"
  exit 1
fi
