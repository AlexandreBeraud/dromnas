#!/bin/sh
# Copie de chaque profil Minecraft (mondes, réglages, listes), sans les mods
# qu'itzg retélécharge. Un dossier par jour : les fichiers inchangés sont des liens
# vers la copie de la veille, un gros monde ne prend donc de la place qu'une fois.
# 14 jours gardés. Lancé avant la copie Maxtor de 4 h, et par « Sauvegarder maintenant ».
# Restaurer un monde : cp -a /volume1/backup/minecraft/<date>/<profil>/<monde> à sa place.
set -eu
export PATH=/usr/local/bin:/usr/bin:/bin:$PATH

SRC=/volume1/applis/minecraft
DEST=/volume1/backup/minecraft
JOUR=$(date +%F)
LOG=$DEST/minecraft.log
mkdir -p "$DEST/$JOUR"
PREC=$(ls -1d "$DEST"/20??-??-?? 2>/dev/null | grep -v "/$JOUR$" | tail -1 || true)

# profil monté dans le conteneur, le seul qui peut tourner
actif=$(docker inspect minecraft --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}' 2>/dev/null || true)
actif=$(readlink -f "$actif" 2>/dev/null || echo "$actif")
actif=${actif##*/}

# serveur réveillé ? on suspend l'écriture du monde le temps de la copie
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
  # le lien actif mène à un profil déjà copié
  [ -L "${dossier%/}" ] && continue
  profil=$(basename "$dossier")
  # ce qu'on garde : les mondes (dossiers avec un level.dat), les réglages et les listes
  set --
  for m in "$dossier"*/level.dat; do
    [ -f "$m" ] && set -- "$@" "--include=/$(basename "$(dirname "$m")")/***"
  done
  [ $# -gt 0 ] || continue
  for f in config server.properties whitelist.json ops.json banned-players.json banned-ips.json; do
    [ -d "$dossier$f" ] && set -- "$@" "--include=/$f/***"
    [ -f "$dossier$f" ] && set -- "$@" "--include=/$f"
  done
  lien=
  [ -n "$PREC" ] && [ -d "$PREC/$profil" ] && lien="--link-dest=$PREC/$profil"
  mkdir -p "$DEST/$JOUR/$profil"
  # shellcheck disable=SC2086
  if rsync -a --delete $lien "$@" --exclude='*' "$dossier" "$DEST/$JOUR/$profil/"; then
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
  echo "$(date '+%F %T') erreur : $erreurs copie(s) ratée(s)" >> "$LOG"
  exit 1
fi
# taille du jour, puis ce qui a vraiment été ajouté (les fichiers liés à la veille ne comptent qu'une fois)
taille=$(du -sh "$DEST/$JOUR" | cut -f1)
nouveau=$taille
[ -n "$PREC" ] && nouveau=$(du -sh "$PREC" "$DEST/$JOUR" | tail -1 | cut -f1)
echo "$(date '+%F %T') ok ($total profil(s), $taille, nouveau $nouveau, serveur réveillé : $eveille)" >> "$LOG"
