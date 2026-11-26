#!/usr/bin/env bash
# Konfigurace Zabbixu 8.0 pres JSON-RPC API:
#   - mistni Debian 13 jako host se sablonou "Linux by Zabbix agent" (Agent 2)
#   - import hosta sposdk.cz (monitoring TLS certifikatu) z Zabbix/export
#   - zmena vychoziho hesla uzivatele Admin na nahodne heslo ulozene ve VM
set -euo pipefail
trap 'echo "CHYBA: configure-zabbix-hosts.sh selhal na radku $LINENO" >&2' ERR

API="http://127.0.0.1/zabbix/api_jsonrpc.php"
SECRET_DIR=/var/lib/zabbix-install
ADMIN_FILE="${SECRET_DIR}/admin-password"
AGENT_HOSTNAME="jirmank-zbx8-debian13"
EXPORT_FILE=/tmp/sposdk.cz_hosts.yaml
CERT_TEMPLATE="Website certificate by Zabbix agent 2"
LINUX_TEMPLATE="Linux by Zabbix agent"
TOKEN=""

log() { printf '\n==> %s\n' "$*"; }

# api <metoda> <params-json>  -> vypise .result (JSON), pri chybe vraci 1
api() {
    local method="$1" params="$2" body resp
    local -a hdr=(-H "Content-Type: application/json-rpc")
    if [ -n "${TOKEN}" ]; then
        hdr+=(-H "Authorization: Bearer ${TOKEN}")
    fi
    body="$(jq -nc --arg m "${method}" --argjson p "${params}" \
        '{jsonrpc:"2.0", method:$m, params:$p, id:1}')"
    resp="$(curl -fsS --max-time 60 "${hdr[@]}" --data-binary @- "${API}" <<<"${body}")" || return 1
    if jq -e 'has("error")' >/dev/null <<<"${resp}"; then
        echo "API ${method}: $(jq -c '.error' <<<"${resp}")" >&2
        return 1
    fi
    jq -c '.result' <<<"${resp}"
}

[ -f "${EXPORT_FILE}" ] || { echo "Chybi ${EXPORT_FILE} (file provisioner)" >&2; exit 1; }

# ---------------------------------------------------------------------------
log "Prihlaseni do Zabbix API"
if [ -s "${ADMIN_FILE}" ]; then
    ADMIN_PASSWORD="$(cat "${ADMIN_FILE}")"
else
    ADMIN_PASSWORD="zabbix"     # vychozi heslo po importu schematu, hned se meni
fi
LOGIN_PARAMS="$(jq -nc --arg p "${ADMIN_PASSWORD}" '{username:"Admin", password:$p}')"
for i in $(seq 1 30); do
    if RESULT="$(api user.login "${LOGIN_PARAMS}" 2>/dev/null)"; then
        TOKEN="$(jq -r '.' <<<"${RESULT}")"
        break
    fi
    echo "API zatim neodpovida (pokus ${i}/30)..."
    sleep 2
done
[ -n "${TOKEN}" ] || { echo "Nepodarilo se prihlasit do Zabbix API" >&2; exit 1; }
echo "Verze API: $(api apiinfo.version '{}' 2>/dev/null || true)"

# ---------------------------------------------------------------------------
log "Mistni host ${AGENT_HOSTNAME}"
GROUP_ID="$(api hostgroup.get '{"filter":{"name":["Linux servers"]},"output":["groupid"]}' | jq -r '.[0].groupid // empty')"
if [ -z "${GROUP_ID}" ]; then
    GROUP_ID="$(api hostgroup.create '{"name":"Linux servers"}' | jq -r '.groupids[0]')"
fi
LINUX_TPL_ID="$(api template.get "$(jq -nc --arg t "${LINUX_TEMPLATE}" '{filter:{host:[$t]},output:["templateid"]}')" \
    | jq -r '.[0].templateid // empty')"
[ -n "${LINUX_TPL_ID}" ] || { echo "Chybi sablona ${LINUX_TEMPLATE}" >&2; exit 1; }

HOST_ID="$(api host.get "$(jq -nc --arg h "${AGENT_HOSTNAME}" '{filter:{host:[$h]},output:["hostid"]}')" \
    | jq -r '.[0].hostid // empty')"
if [ -z "${HOST_ID}" ]; then
    PARAMS="$(jq -nc --arg h "${AGENT_HOSTNAME}" --arg g "${GROUP_ID}" --arg t "${LINUX_TPL_ID}" '{
        host: $h,
        name: "Debian 13 - Zabbix server (jirmank)",
        groups: [{groupid: $g}],
        templates: [{templateid: $t}],
        tags: [{tag: "skola", value: "SPOS DK"}],
        interfaces: [{type: 1, main: 1, useip: 1, ip: "127.0.0.1", dns: "", port: "10050"}]
    }')"
    HOST_ID="$(api host.create "${PARAMS}" | jq -r '.hostids[0]')"
    echo "Vytvoren host ${AGENT_HOSTNAME} (hostid ${HOST_ID})"
else
    echo "Host ${AGENT_HOSTNAME} uz existuje (hostid ${HOST_ID})"
fi

# ---------------------------------------------------------------------------
log "Import hosta sposdk.cz z exportu"
CERT_TPL_ID="$(api template.get "$(jq -nc --arg t "${CERT_TEMPLATE}" '{filter:{host:[$t]},output:["templateid"]}')" \
    | jq -r '.[0].templateid // empty')"
[ -n "${CERT_TPL_ID}" ] || { echo "Chybi sablona ${CERT_TEMPLATE}" >&2; exit 1; }

CERT_HOST_ID="$(api host.get '{"filter":{"host":["sposdk.cz"]},"output":["hostid"]}' | jq -r '.[0].hostid // empty')"
if [ -z "${CERT_HOST_ID}" ]; then
    PARAMS="$(jq -nc --rawfile src "${EXPORT_FILE}" '{
        format: "yaml",
        source: $src,
        rules: {
            host_groups:     {createMissing: true,  updateExisting: false},
            hosts:           {createMissing: true,  updateExisting: false},
            templateLinkage: {createMissing: true,  deleteMissing: false}
        }
    }')"
    api configuration.import "${PARAMS}" >/dev/null
    echo "Host sposdk.cz importovan"
else
    echo "Host sposdk.cz uz existuje (hostid ${CERT_HOST_ID}) - import preskakuji"
fi

# ---------------------------------------------------------------------------
log "Kontrola agenta"
zabbix_agent2 -t agent.ping || true
zabbix_agent2 -t 'web.certificate.get[sposdk.cz,443]' | head -c 400 || true
echo

# ---------------------------------------------------------------------------
# Zmena hesla az na konec: user.update vlastniho hesla ukonci aktivni session.
if [ ! -s "${ADMIN_FILE}" ]; then
    log "Zmena vychoziho hesla uzivatele Admin"
    ADMIN_ID="$(api user.get '{"filter":{"username":["Admin"]},"output":["userid"]}' | jq -r '.[0].userid // empty')"
    [ -n "${ADMIN_ID}" ] || { echo "Uzivatel Admin nenalezen" >&2; exit 1; }
    NEW_PASSWORD="$(openssl rand -base64 18 | tr -d '/+=')Zx9!"
    PARAMS="$(jq -nc --arg id "${ADMIN_ID}" --arg n "${NEW_PASSWORD}" --arg o "${ADMIN_PASSWORD}" \
        '{userid:$id, passwd:$n, current_passwd:$o}')"
    api user.update "${PARAMS}" >/dev/null
    ( umask 077; printf '%s\n' "${NEW_PASSWORD}" > "${ADMIN_FILE}" )
    echo "Nove heslo je ve VM v ${ADMIN_FILE} (jen root)."
else
    api user.logout '[]' >/dev/null || true
fi

log "Hotovo: web je na http://127.0.0.1:8080/zabbix/ (uzivatel Admin)"
echo "Heslo zobrazite:  vagrant ssh -c 'sudo cat ${ADMIN_FILE}'"
