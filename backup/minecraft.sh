#!/bin/sh
# Archive de chaque profil Minecraft (mondes, réglages, liste blanche), sans les mods
# qu'itzg retélécharge ; 14 jours gardés. Lancé avant la copie Maxtor de 4 h.
set -eu
export PATH=/usr/local/bin:/usr/bin:/bin:$PATH

SRC=/volume1/applis/minecraft
DEST=/volume1/backup/minecraft
JOUR=$(date +%F)
LOG=$DEST/minecraft.log
mkdir -p "$DEST/$JOUR"

# profil monté dans le conteneur, le seul qui peut tourner
actif=$(docker inspect minecraft --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)
actif=$(readlink -f "$actif" 2>/dev/null || echo "$actif")
actif=${actif##*/}

# serveur réveillé ? on suspend l'écriture du monde le temps de l'archive
eveille=non
if [ -n "$actif" ] && docker exec minecraft mc-monitor status --host 127.0.0.1 --port 25566 >/dev/null 2>&1; then
  eveille=oui
  docker exec minecraft rcon-cli save-off >/dev/null || true
  docker exec minecraft rcon-cli save-all flush >/dev/null || true
  sleep 5
fi

erreurs=0
total=0
for dossier in "$SRC"/*/; do
  [ -d "$dossier" ] || continue
  # le lien actif mène à un profil déjà archivé
  [ -L "${dossier%/}" ] && continue
  profil=$(basename "$dossier")
  # un monde = un dossier avec un level.dat
  elements=
  for m in "$dossier"*/level.dat; do
    [ -f "$m" ] && elements="$elements $(basename "$(dirname "$m")")"
  done
  for f in config server.properties whitelist.json ops.json banned-players.json banned-ips.json; do
    [ -e "$dossier$f" ] && elements="$elements $f"
  done
  [ -n "$elements" ] || continue
  # shellcheck disable=SC2086
  if tar czf "$DEST/$JOUR/$profil.tar.gz" -C "$dossier" $elements; then
    total=$((total + 1))
  else
    erreurs=$((erreurs + 1))
  fi
done

if [ "$eveille" = oui ]; then
  docker exec minecraft rcon-cli save-on >/dev/null || true
fi

find "$DEST" -mindepth 1 -maxdepth 1 -type d -name '20*' -mtime +14 -exec rm -rf {} +

if [ "$erreurs" -gt 0 ]; then
  echo "$(date '+%F %T') erreur : $erreurs archive(s) ratée(s)" >> "$LOG"
  exit 1
fi
echo "$(date '+%F %T') ok ($total profil(s), $(du -sh "$DEST/$JOUR" | cut -f1), serveur réveillé : $eveille)" >> "$LOG"
