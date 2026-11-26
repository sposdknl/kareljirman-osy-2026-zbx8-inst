#!/usr/bin/env bash
# Instalace Zabbix serveru 8.0 LTS + MariaDB + Apache + Zabbix Agent 2 na Debian 13.
# Spousti Vagrant jako root (config.vm.provision "shell").
set -euo pipefail
trap 'echo "CHYBA: install-zabbix-server.sh selhal na radku $LINENO" >&2' ERR
export DEBIAN_FRONTEND=noninteractive

ZBX_VERSION="8.0"
RELEASE_DEB="zabbix-release_latest_${ZBX_VERSION}+debian13_all.deb"
RELEASE_URL="https://repo.zabbix.com/zabbix/${ZBX_VERSION}/release/debian/pool/main/z/zabbix-release/${RELEASE_DEB}"

SECRET_DIR=/var/lib/zabbix-install          # hesla vznikaji az ve VM, nejsou v Gitu
DB_PASS_FILE="${SECRET_DIR}/db-password"
SERVER_NAME="jirmank · SPOS DK · Zabbix 8.0"
AGENT_HOSTNAME="jirmank-zbx8-debian13"
VM_HOSTNAME="zbx8-debian13"

log() { printf '\n==> %s\n' "$*"; }

# ---------------------------------------------------------------------------
log "Hostname ${VM_HOSTNAME}"
hostnamectl set-hostname "${VM_HOSTNAME}"
sed -i -E '/^127\.0\.1\.1[[:space:]]/d' /etc/hosts
echo "127.0.1.1 ${VM_HOSTNAME}" >> /etc/hosts

# ---------------------------------------------------------------------------
log "Zakladni balicky"
apt-get update
apt-get install -y wget ca-certificates curl jq openssl locales

# ---------------------------------------------------------------------------
log "Oficialni repozitar Zabbix ${ZBX_VERSION} pro Debian 13"
if ! dpkg -s zabbix-release >/dev/null 2>&1; then
    wget -q -O "/tmp/${RELEASE_DEB}" "${RELEASE_URL}"
    dpkg -i "/tmp/${RELEASE_DEB}"
    rm -f "/tmp/${RELEASE_DEB}"
fi
# Balicky zabbix* bereme jen z repo.zabbix.com, nikdy z repozitare Debianu
cat > /etc/apt/preferences.d/zabbix <<'EOF'
Package: zabbix*
Pin: origin repo.zabbix.com
Pin-Priority: 1001
EOF
apt-get update

# ---------------------------------------------------------------------------
log "Instalace MariaDB, Zabbix serveru, frontendu, Apache, SQL schematu a Agenta 2"
apt-get install -y mariadb-server \
    zabbix-server-mysql zabbix-frontend-php zabbix-apache-conf \
    zabbix-sql-scripts zabbix-agent2

zabbix_server -V | head -1
zabbix_server -V | head -1 | grep -q " ${ZBX_VERSION}\." || {
    echo "Nainstalovany Zabbix server neni verze ${ZBX_VERSION}" >&2; exit 1; }

# Locale pro webove rozhrani (jinak frontend hlasi chybejici en_US)
sed -i -E 's/^# *(en_US\.UTF-8 UTF-8)/\1/; s/^# *(cs_CZ\.UTF-8 UTF-8)/\1/' /etc/locale.gen
locale-gen

# ---------------------------------------------------------------------------
log "MariaDB: databaze zabbix a uzivatel"
systemctl enable --now mariadb

install -d -m 700 -o root -g root "${SECRET_DIR}"
if [ ! -s "${DB_PASS_FILE}" ]; then
    ( umask 077; openssl rand -hex 24 > "${DB_PASS_FILE}" )
fi
DB_PASSWORD="$(cat "${DB_PASS_FILE}")"

mysql -uroot <<SQL
CREATE DATABASE IF NOT EXISTS zabbix CHARACTER SET utf8mb4 COLLATE utf8mb4_bin;
CREATE USER IF NOT EXISTS 'zabbix'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';
ALTER USER 'zabbix'@'localhost' IDENTIFIED BY '${DB_PASSWORD}';
GRANT ALL PRIVILEGES ON zabbix.* TO 'zabbix'@'localhost';
FLUSH PRIVILEGES;
SQL

# Import schematu prave jednou - jen kdyz je databaze prazdna
TABLES="$(mysql -uroot -N -B -e "SELECT COUNT(*) FROM information_schema.tables WHERE table_schema='zabbix'")"
if [ "${TABLES}" = "0" ]; then
    SCHEMA=""
    for f in /usr/share/zabbix/sql-scripts/mysql/server.sql.gz \
             /usr/share/zabbix-sql-scripts/mysql/server.sql.gz; do
        [ -f "$f" ] && { SCHEMA="$f"; break; }
    done
    [ -n "${SCHEMA}" ] || { echo "Nenalezeno SQL schema server.sql.gz" >&2; exit 1; }

    log "Prvni import schematu z ${SCHEMA}"
    mysql -uroot -e "SET GLOBAL log_bin_trust_function_creators = 1;"
    zcat "${SCHEMA}" | MYSQL_PWD="${DB_PASSWORD}" mysql --default-character-set=utf8mb4 -uzabbix zabbix
    mysql -uroot -e "SET GLOBAL log_bin_trust_function_creators = 0;"
else
    echo "Databaze zabbix uz obsahuje ${TABLES} tabulek - import preskakuji."
fi

# ---------------------------------------------------------------------------
log "Konfigurace Zabbix serveru"
SERVER_CONF=/etc/zabbix/zabbix_server.conf
[ -f "${SERVER_CONF}.orig" ] || cp -a "${SERVER_CONF}" "${SERVER_CONF}.orig"
sed -i -E '/^[[:space:]]*(DBHost|DBName|DBUser|DBPassword)=/d' "${SERVER_CONF}"
cat >> "${SERVER_CONF}" <<EOF
DBHost=localhost
DBName=zabbix
DBUser=zabbix
DBPassword=${DB_PASSWORD}
EOF
chown root:zabbix "${SERVER_CONF}"
chmod 640 "${SERVER_CONF}"

# ---------------------------------------------------------------------------
log "Konfigurace Zabbix Agenta 2 (monitoruje mistni server)"
AGENT_CONF=/etc/zabbix/zabbix_agent2.conf
[ -f "${AGENT_CONF}.orig" ] || cp -a "${AGENT_CONF}" "${AGENT_CONF}.orig"
sed -i -E '/^[[:space:]]*(Server|ServerActive|Hostname)=/d' "${AGENT_CONF}"
cat >> "${AGENT_CONF}" <<EOF
Server=127.0.0.1
ServerActive=127.0.0.1
Hostname=${AGENT_HOSTNAME}
EOF

# ---------------------------------------------------------------------------
log "Webove rozhrani: zabbix.conf.php (bez PHP wizardu)"
cat > /etc/zabbix/web/zabbix.conf.php <<EOF
<?php
// Vygenerovano scriptem install-zabbix-server.sh - heslo neni v Gitu.
\$DB['TYPE']        = 'MYSQL';
\$DB['SERVER']      = 'localhost';
\$DB['PORT']        = '0';
\$DB['DATABASE']    = 'zabbix';
\$DB['USER']        = 'zabbix';
\$DB['PASSWORD']    = '${DB_PASSWORD}';
\$DB['SCHEMA']      = '';
\$DB['ENCRYPTION']  = false;
\$DB['KEY_FILE']    = '';
\$DB['CERT_FILE']   = '';
\$DB['CA_FILE']     = '';
\$DB['VERIFY_HOST'] = false;
\$DB['CIPHER_LIST'] = '';
\$DB['VAULT']       = '';
\$DB['VAULT_URL']   = '';
\$DB['VAULT_PREFIX']  = '';
\$DB['VAULT_DB_PATH'] = '';
\$DB['VAULT_TOKEN']   = '';
\$DB['VAULT_CERT_FILE'] = '';
\$DB['VAULT_KEY_FILE']  = '';

\$ZBX_SERVER      = 'localhost';
\$ZBX_SERVER_PORT = '10051';
\$ZBX_SERVER_NAME = '${SERVER_NAME}';

\$IMAGE_FORMAT_DEFAULT = IMAGE_FORMAT_PNG;
EOF
chown root:www-data /etc/zabbix/web/zabbix.conf.php
chmod 640 /etc/zabbix/web/zabbix.conf.php

# PHP casova zona pro Apache
for d in /etc/php/*/apache2/conf.d; do
    [ -d "$d" ] && printf 'date.timezone = Europe/Prague\n' > "$d/99-zabbix.ini"
done

# http://127.0.0.1:8080/ presmeruje rovnou na /zabbix/
cat > /etc/apache2/conf-available/zabbix-redirect.conf <<'EOF'
RedirectMatch ^/$ /zabbix/
EOF
a2enconf -q zabbix-redirect
apache2ctl configtest

# ---------------------------------------------------------------------------
log "Spusteni a povoleni sluzeb"
systemctl enable mariadb zabbix-server zabbix-agent2 apache2
systemctl restart zabbix-server zabbix-agent2 apache2

for svc in mariadb zabbix-server zabbix-agent2 apache2; do
    printf '%-15s %s\n' "$svc" "$(systemctl is-active "$svc")"
    systemctl is-active --quiet "$svc"
done

log "Instalace dokoncena"
