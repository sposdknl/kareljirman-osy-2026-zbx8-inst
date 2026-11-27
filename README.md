# OSY: Zabbix 8.0 LTS server na Debianu 13 (Vagrant + shell)

Vagrant vytvoří virtuální stroj s **Debianem 13** (`bento/debian-13`) a shell skripty na něj automaticky nainstalují **Zabbix server 8.0 LTS** s databází **MariaDB**, webové rozhraní na **Apache**, a **Zabbix Agent 2**, který monitoruje místní server. Přes Zabbix API se pak založí místní host a naimportuje host `sposdk.cz` pro monitoring TLS certifikátu.

![Vlastní tematický obrázek vytvořený pomocí AI](Images/cangaroo-zabbix.png)

**Webové rozhraní:** <http://127.0.0.1:8080/zabbix/> (adresa `http://127.0.0.1:8080/` přesměruje tamtéž), uživatel `Admin`.

## Soubory

| Soubor | Popis |
| --- | --- |
| `Vagrantfile` | Debian 13, VirtualBox, 2 CPU / 2 GB RAM, porty 80 → 8080 a 22 → 2206 jen na `127.0.0.1` |
| `scripts/install-zabbix-server.sh` | Repozitář Zabbix 8.0, balíčky, MariaDB, import schématu, konfigurace serveru, agenta a frontendu, služby |
| `scripts/configure-zabbix-hosts.sh` | Zabbix API: místní host, import `sposdk.cz`, změna hesla `Admin` |
| `Zabbix/export/sposdk.cz_hosts.yaml` | Export hosta `sposdk.cz` upravený pro Zabbix 8.0 |
| `Images/` | Snímky obrazovky |

## Předpoklady

- [Vagrant](https://developer.hashicorp.com/vagrant/install) a [VirtualBox](https://www.virtualbox.org/) (otestováno s Vagrantem 2.4.9 a VirtualBoxem 7.1 na Windows 11),
- přístup k internetu (balíčky Debianu a `repo.zabbix.com`),
- volné 2 GB RAM pro VM a volné porty `8080` a `2206` na hostiteli.

2 GB RAM a 2 CPU je minimum ze zadání a pro server + MariaDB + Apache s jedním až dvěma hosty stačí.

## Spuštění

V kořeni repozitáře:

```powershell
vagrant validate
vagrant up
```

Provisioning proběhne automaticky (nic se ve VM nespouští ručně). Přihlášení do VM:

```powershell
vagrant ssh
```

Po změně skriptů lze provisioning zopakovat; existující databáze se nesmaže ani znovu neimportuje:

```powershell
vagrant provision
```

Vypnutí a úplné smazání VM: `vagrant halt`, `vagrant destroy -f`.

## Postup řešení

### 1. Vagrantfile

Ze vzoru `Vagrant/Vagrantfile-debian` ze zadání jsem vytvořil `Vagrantfile`: box `bento/debian-13`, 2 CPU, 2 GB RAM, přesměrování HTTP `80 → 127.0.0.1:8080` a SSH `22 → 127.0.0.1:2206`. Export hosta se do VM nahraje `file` provisionerem do `/tmp`, takže instalace nezávisí na sdílené složce `/vagrant`. Potom běží dva `shell` provisionery. Hostname `zbx8-debian13` nastavuje až instalační skript (viz Řešení potíží).

### 2. Instalace (`install-zabbix-server.sh`)

1. Stáhne a nainstaluje oficiální balíček repozitáře `zabbix-release_latest_8.0+debian13_all.deb` z `repo.zabbix.com` (podle [zabbix.com/download](https://www.zabbix.com/download)). Přes `/etc/apt/preferences.d/zabbix` jsou balíčky `zabbix*` připnuté na `repo.zabbix.com`, takže se nikdy nepoužijí balíčky Zabbixu z repozitáře Debianu. Skript na konci kontroluje, že `zabbix_server -V` je opravdu verze 8.0.
2. Nainstaluje `mariadb-server`, `zabbix-server-mysql`, `zabbix-frontend-php`, `zabbix-apache-conf`, `zabbix-sql-scripts` a `zabbix-agent2`.
3. Vytvoří databázi `zabbix` (`utf8mb4`, `utf8mb4_bin`) a uživatele `zabbix@localhost` s právy **jen** na `zabbix.*`.
4. Schéma `/usr/share/zabbix/sql-scripts/mysql/server.sql.gz` importuje **jen tehdy, když je databáze prázdná** (0 tabulek). Při importu dočasně zapne `log_bin_trust_function_creators` a pak ho zase vypne.
5. Do `/etc/zabbix/zabbix_server.conf` doplní `DBHost`, `DBName`, `DBUser`, `DBPassword`. Původní soubor zůstává jako `.orig`.
6. Agent 2 (`/etc/zabbix/zabbix_agent2.conf`): `Server=127.0.0.1`, `ServerActive=127.0.0.1`, `Hostname=jirmank-zbx8-debian13`.
7. Vygeneruje `/etc/zabbix/web/zabbix.conf.php` (frontend na něj odkazuje symlinkem z `/usr/share/zabbix/ui/conf/`), takže se **PHP wizard neprochází**. V záhlaví webu je název serveru **`jirmank · SPOS DK · Zabbix 8.0`**.
8. Nastaví PHP časovou zónu `Europe/Prague`, vygeneruje locale `en_US.UTF-8` a přesměruje `/` na `/zabbix/`.
9. Povolí a spustí `mariadb`, `zabbix-server`, `zabbix-agent2`, `apache2` a ověří je přes `systemctl is-active`.

### 3. Konfigurace přes API (`configure-zabbix-hosts.sh`)

Skript volá JSON-RPC API `http://127.0.0.1/zabbix/api_jsonrpc.php` pomocí `curl` a `jq`:

1. Přihlásí se jako `Admin`.
2. Vytvoří host **`jirmank-zbx8-debian13`** (rozhraní agenta `127.0.0.1:10050`, skupina `Linux servers`) se šablonou **`Linux by Zabbix agent`**, kterou obsluhuje Zabbix Agent 2.
3. Naimportuje `Zabbix/export/sposdk.cz_hosts.yaml`: host **`sposdk.cz`** ve skupině `Web Certificate` se šablonou **`Website certificate by Zabbix agent 2`** a makrem `{$CERT.WEBSITE.HOSTNAME}=sposdk.cz`. Kontrolu certifikátu provádí místní Agent 2 položkou `web.certificate.get`.
4. Nakonec změní výchozí heslo `Admin` / `zabbix` na náhodné.

Hosty se zakládají jen tehdy, když ještě neexistují, takže opakovaný `vagrant provision` nic neduplikuje.

### Úprava exportu pro Zabbix 8.0

Původní export v `Zabbix/export` byl z verze 7.0 (`version: '7.0'`) a rozhraní hosta obsahovalo jen `interface_ref: if1`, takže se spoléhalo na výchozí hodnoty. Upravený `sposdk.cz_hosts.yaml` má:

- `version: '8.0'`,
- rozhraní zapsané explicitně: `type: ZABBIX`, `ip: 127.0.0.1`, `dns: ''`, `port: '10050'`. Agent 2 na Zabbix serveru tak kontroluje certifikát `https://sposdk.cz` za tento host.

Šablona, skupina a makro zůstaly stejné. Při importu musí být zapnuté pravidlo `templateLinkage.createMissing`, jinak se šablona k hostu nepřipojí. Soubory JSON a XML se stejným obsahem jsem odstranil.

## Hesla

V Gitu, README ani na snímcích nejsou žádná hesla. Všechna vznikají až ve VM:

| Heslo | Kde vzniká | Kde je uložené |
| --- | --- | --- |
| Databáze (`zabbix@localhost`) | `openssl rand -hex 24` při prvním provisioningu | `/var/lib/zabbix-install/db-password` (adresář `700`, jen root) a odtud v `zabbix_server.conf` (`640 root:zabbix`) a `zabbix.conf.php` (`640 root:www-data`) |
| Web `Admin` | náhodné, nastaví ho `configure-zabbix-hosts.sh` přes `user.update` | `/var/lib/zabbix-install/admin-password` (`600`, jen root) |

Při opakovaném provisioningu se hesla znovu načtou z těchto souborů, takže se nic nerozbije. Heslo pro přihlášení do webu zobrazíte takto:

```powershell
vagrant ssh -c "sudo cat /var/lib/zabbix-install/admin-password"
```

## Ověření

Ve VM (`vagrant ssh`):

```bash
systemctl is-active mariadb zabbix-server zabbix-agent2 apache2
systemctl status zabbix-server zabbix-agent2 --no-pager
sudo zabbix_server -V | head -1
sudo zabbix_agent2 -V | head -1
sudo zabbix_agent2 -t agent.ping
sudo zabbix_agent2 -t 'web.certificate.get[sposdk.cz,443]'
sudo mysql -e "SHOW DATABASES; SELECT user,host FROM mysql.user;"
```

V prohlížeči na hostiteli:

1. Otevřete <http://127.0.0.1:8080/zabbix/> a přihlaste se jako `Admin`. V záhlaví je název `jirmank · SPOS DK · Zabbix 8.0`.
2. **Data collection → Hosts**: `Debian 13 - Zabbix server (jirmank)` (technický název `jirmank-zbx8-debian13`) a `sposdk.cz` mají zelenou ikonu `ZBX`. Výchozí host `Zabbix server` vytváří samotný Zabbix při importu schématu.
3. **Monitoring → Latest data**, host `jirmank-zbx8-debian13`: hodnoty z agenta (CPU, paměť, souborové systémy…).
4. **Monitoring → Latest data**, host `sposdk.cz`: položky šablony certifikátu (`[sposdk.cz]: Expires on`, `Validation result`, `Last validation status`, `Issuer`…). Data se objeví po prvním sběru (výchozí interval šablony je 15 minut).

### Snímky obrazovky

Web s mým názvem serveru:

![Web s názvem serveru](Images/web-nazev-serveru.png)

Místní host a jeho aktuální data:

![Místní host](Images/lokalni-host.png)

![Latest data místního hosta](Images/latest-data-lokalni.png)

Monitoring certifikátu `sposdk.cz`:

![Certifikát sposdk.cz](Images/certifikat-sposdk.png)

Ověření běhu služeb (výpis příkazů ve VM přes `vagrant ssh`):

![systemctl is-active](Images/sluzby.png)

## Řešení potíží

- **Port 8080 nebo 2206 je obsazený**: `vagrant up` skončí chybou kolize portů. Změňte `host:` ve `Vagrantfile`, nebo ukončete program, který port používá.
- **Chyba při `apt-get` nebo `wget`**: VM nemá síť nebo DNS. Po opravě stačí `vagrant provision`, VM není nutné ničit.
- **Hrozilo nainstalování Zabbixu 7.0 z Debianu**: Debian 13 má vlastní balíčky Zabbixu 7.0. Proto je v `/etc/apt/preferences.d/zabbix` pin na `repo.zabbix.com` a skript kontroluje verzi 8.0.
- **Import schématu skončí chybou o triggerech/funkcích**: chybí `log_bin_trust_function_creators=1`. Skript ho nastaví jen po dobu importu.
- **`vagrant up` skončil chybou „The SSH connection was unexpectedly closed by the remote end“ u kroku `Setting hostname...`**: u boxu `bento/debian-13` nastavení `config.vm.hostname` restartovalo síť a shodilo SSH, takže se provisioning vůbec nespustil. Řešení: hostname jsem z `Vagrantfile` odstranil a nastavuje ho `install-zabbix-server.sh` přes `hostnamectl` a `/etc/hosts`. Rozbitou VM opraví `vagrant reload --provision`.
- **Konce řádků na Windows**: Git na Windows (`core.autocrlf=true`) by skripty převedl na CRLF a bash ve VM by selhal (`$'\r': command not found`). Proto `.gitattributes` vynucuje pro `*.sh`, `*.yaml` a `Vagrantfile` konce řádků LF.
- **Web hlásí chybu připojení k databázi**: zkontrolujte `sudo systemctl status mariadb` a práva `/etc/zabbix/web/zabbix.conf.php` (`root:www-data 640`).
- **Host `sposdk.cz` nemá data**: ověřte ve VM `sudo zabbix_agent2 -t 'web.certificate.get[sposdk.cz,443]'`, že VM vidí `sposdk.cz:443`. První hodnoty přijdou po intervalu šablony.
- **Neznám heslo do webu**: `vagrant ssh -c "sudo cat /var/lib/zabbix-install/admin-password"`.

## Zdroje

- [Zabbix download (Debian 13, MySQL, Apache)](https://www.zabbix.com/download)
- [Zabbix 8.0: instalace z balíčků](https://www.zabbix.com/documentation/8.0/en/manual/installation/install/packages)
- [Zabbix 8.0: požadavky](https://www.zabbix.com/documentation/8.0/en/manual/installation/requirements)
- [Zabbix 8.0: API](https://www.zabbix.com/documentation/8.0/en/manual/api)
- [Zabbix 8.0: configuration.import](https://www.zabbix.com/documentation/8.0/en/manual/api/reference/configuration/import)
- Ukázka zadání na FreeBSD: [sposdknl/smejdil-osy-2026-zbx8-inst](https://github.com/sposdknl/smejdil-osy-2026-zbx8-inst)
