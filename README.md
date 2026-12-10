# n8n-server

Vlastní (self-hosted) instance [n8n](https://n8n.io) na cloudovém serveru: běží nonstop na vlastní doméně s HTTPS, databáze se každou noc zálohují mimo server a o výpadku nebo chybějící záloze přijde upozornění.

Na serveru běží moje automatizace, například příjem objednávek přes webhook do Postgresu a ranní e-mailový souhrn.

## Architektura

```mermaid
flowchart LR
    U[Prohlížeč / webhook klienta] -- HTTPS 443 --> C[Caddy<br/>reverse proxy + certifikát Let's Encrypt]
    C --> N[n8n]
    N --> P[(Postgres 16<br/>DB n8n + DB objednavky)]
    CR[cron 3:00] --> B[backup.sh]
    B -- pg_dump --> P
    B -- rclone --> G[(Google Drive<br/>zálohy 30 dní)]
    B -- zápis o úspěchu --> M[(DB monitoring)]
    H[n8n workflow Health check<br/>denně 3:30] -- SELECT --> M
    H -- GET /healthz --> C
    H -- při problému --> T[Telegram]
    UR[UptimeRobot<br/>každých 5 min] -- GET /healthz --> C
    UR -- při výpadku --> E[E-mail]
```

| Část | Co dělá |
| --- | --- |
| **AWS EC2** | Ubuntu 24.04, t3.small (2 vCPU, 2 GB RAM + 2 GB swap), Frankfurt, pevná IP (Elastic IP) |
| **Caddy** | jediná služba dostupná z internetu (porty 80/443), sám získává a obnovuje HTTPS certifikát |
| **n8n** | z internetu dostupné jen přes Caddy, data v Postgresu |
| **Postgres** | databáze `n8n` (workflows, credentials, executions), `objednavky` (data workflow) a `monitoring` (záznamy o zálohách) |
| **backup.sh + cron** | každou noc `pg_dump` obou databází → Google Drive přes rclone, po úspěchu zápis do `monitoring` |
| **Health check (n8n)** | denně ověří, že odpovídá Postgres, že záloha proběhla za posledních 24 h a že je n8n dostupné zvenku; při problému Telegram |
| **UptimeRobot** | zvenku každých 5 minut hlídá `https://n8n.catchlyai.com/healthz`, při výpadku e-mail |

## Rozhodnutí a proč

- **Docker Compose** – celý server je popsaný třemi soubory a jde postavit znovu za pár minut.
- **Postgres místo výchozího SQLite** – spolehlivější pro produkční běh a stejná databáze slouží i workflows.
- **Caddy** – HTTPS bez ruční správy certifikátů, n8n samotné není z internetu vidět.
- **Zálohy nezávislé na n8n** – zálohuje cron na úrovni serveru, ne workflow v n8n. Když n8n spadne, zálohy běží dál.
- **Obnova otestovaná** – záloha byla obnovena do dočasné databáze a počty záznamů seděly.
- **Úklid záloh** – na serveru 7 dní, na Drive 30 dní (místo + GDPR: v datech jsou osobní údaje).
- **Hesla mimo Git** – `.env` je v `.gitignore`, v repozitáři je jen vzor `.env.example`.
- **Dvě úrovně hlídání** – health check v n8n kontroluje věci uvnitř (zálohy, databázi) a cestu zvenku přes HTTPS. Když ale spadne celé n8n, nemá ho kdo spustit, proto navíc hlídá externí UptimeRobot. Výpadek byl otestovaný (n8n zastavené na 8 minut → e-mail „down“ a „up“).
- **Kontrola záloh přes databázi** – `backup.sh` po úspěšné záloze zapíše čas do tabulky `zalohy`. Health check jedním dotazem ověří, že Postgres odpovídá i že poslední záloha není starší než 24 hodin.

## Postavení serveru od nuly

Předpoklady: server s Ubuntu, Docker + Docker Compose, doména s A záznamem na IP serveru, otevřené porty 22, 80, 443.

```bash
git clone https://github.com/daniel-becher/n8n-server.git ~/n8n
cd ~/n8n
cp .env.example .env        # doplnit doménu a vygenerovat hesla (openssl rand -hex 24 / -hex 32)
chmod 600 .env
# v Caddyfile nastavit svou doménu
docker compose up -d
docker compose ps
```

Pak otevřít `https://<doména>` a vytvořit owner účet.

## Zálohy

Jednorázové nastavení:

```bash
curl https://rclone.org/install.sh | sudo bash
rclone config                       # remote "googledrive", typ drive, vlastní OAuth client, scope drive.file
chmod +x ~/n8n/backup.sh
(crontab -l 2>/dev/null; echo "0 3 * * * /home/ubuntu/n8n/backup.sh >> /home/ubuntu/backups/cron.log 2>&1") | crontab -
```

Databáze pro hlídání záloh (jednou):

```bash
docker compose exec -T postgres psql -U n8n -d n8n -c "CREATE DATABASE monitoring;"
docker compose exec -T postgres psql -U n8n -d monitoring -c "CREATE TABLE zalohy (id SERIAL PRIMARY KEY, cas TIMESTAMPTZ NOT NULL DEFAULT now(), zdroj TEXT NOT NULL DEFAULT 'db');"
```

Obnova databáze ze zálohy:

```bash
docker compose exec -T postgres createdb -U n8n objednavky
gunzip -c objednavky_DATUM.sql.gz | docker compose exec -T postgres psql -U n8n -d objednavky
```

## Užitečné příkazy

| Co | Příkaz |
| --- | --- |
| stav kontejnerů | `docker compose ps` |
| logy n8n | `docker compose logs --tail 50 n8n` |
| aktualizace n8n | `docker compose pull && docker compose up -d && docker image prune -f` |
| ruční záloha | `~/n8n/backup.sh` |
| zálohy na Drive | `rclone ls googledrive:n8n-backups` |
