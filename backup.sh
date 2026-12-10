#!/bin/bash
# Nocni zaloha databazi n8n a objednavky na Google Drive
set -euo pipefail

cd /home/ubuntu/n8n
DATUM=$(date +%F_%H%M)
SLOZKA=/home/ubuntu/backups
mkdir -p "$SLOZKA"

# 1) dump obou databazi do komprimovanych souboru
for DB in n8n objednavky; do
  docker compose exec -T postgres pg_dump -U n8n -d "$DB" | gzip > "$SLOZKA/${DB}_${DATUM}.sql.gz"
done

# 2) nahrani dnesnich zaloh na Google Drive
rclone copy "$SLOZKA" googledrive:n8n-backups --include "*_${DATUM}.sql.gz"

# 3) uklid: na serveru drzime 7 dni, na Drive 30 dni
find "$SLOZKA" -name "*.sql.gz" -mtime +7 -delete
rclone delete googledrive:n8n-backups --min-age 30d

# 4) zaznam o uspechu (pozdeji ho bude hlidat health check)
echo "$(date -Iseconds) OK" >> "$SLOZKA/backup.log"

# 5) zapis uspesne zalohy do DB monitoring (hlida health check v n8n)
docker compose exec -T postgres psql -U n8n -d monitoring -c "INSERT INTO zalohy DEFAULT VALUES;"
