#!/bin/sh
# État du serveur Minecraft pour le Hub, relevé chaque minute par le conteneur cron
# dans /volume1/backup/etat/minecraft.json (servi par Caddy sur hub.dromnas.win/minecraft.json).
# Lecture seule : le serveur n'est ni réveillé ni modifié.
set -u
export PATH=/usr/local/bin:/usr/bin:/bin:$PATH
DEST=/volume1/backup/etat
mkdir -p "$DEST"

j() { printf '"%s"' "$(printf '%s' "$1" | tr -d '\r\n\t' | sed 's/\\/\\\\/g; s/"/\\"/g')"; }
nombre() { case "$1" in ''|*[!0-9]*) echo null ;; *) echo "$1" ;; esac; }

# "3.6GiB" (docker stats) → en ko
en_ko() {
  printf '%s' "$1" | awk '{
    v = $0; sub(/[A-Za-z]+$/, "", v); u = $0; sub(/^[0-9.]+/, "", u)
    f = 1 / 1024
    if (u == "KiB" || u == "kB") f = 1
    else if (u == "MiB" || u == "MB") f = 1024
    else if (u == "GiB" || u == "GB") f = 1048576
    printf "%d", v * f
  }'
}

etat=arrete; profil=""; monde=""; max=null; echecs=0; depuis=null
joueurs=""; mem_util=null; mem_lim=null

statut=$(docker inspect minecraft --format '{{.State.Status}}' 2>/dev/null || true)
if [ -n "$statut" ]; then
  source_data=$(docker inspect minecraft --format '{{range .Mounts}}{{if eq .Destination "/data"}}{{.Source}}{{end}}{{end}}')
  source_data=$(readlink -f "$source_data" 2>/dev/null || echo "$source_data")
  profil=${source_data##*/}
  env_mc=$(docker inspect minecraft --format '{{range .Config.Env}}{{println .}}{{end}}')
  monde=$(printf '%s\n' "$env_mc" | sed -n 's/^LEVEL=//p' | head -1)
  max=$(nombre "$(printf '%s\n' "$env_mc" | sed -n 's/^MAX_PLAYERS=//p' | head -1)")
  echecs=$(cat "$source_data/.echecs" 2>/dev/null || echo 0)
  [ "$(nombre "$echecs")" = null ] && echecs=0
fi

if [ "$statut" = running ]; then
  # quels programmes tournent dans le conteneur : java (le serveur), lazymc, sleep (minecraft/demarrer qui patiente)
  procs=$(docker exec minecraft sh -c 'for p in /proc/[0-9]*; do printf "%s %s\n" "${p#/proc/}" "$(cat $p/comm 2>/dev/null)"; done' 2>/dev/null || true)
  pid_java=$(printf '%s\n' "$procs" | awk '$2 == "java" { print $1; exit }')
  lazymc=$(printf '%s\n' "$procs" | awk '$2 == "lazymc" { print "oui"; exit }')
  attend=$(printf '%s\n' "$procs" | awk '$2 == "sleep" { print "oui"; exit }')

  if [ -n "$pid_java" ]; then
    depuis=$(nombre "$(docker exec minecraft stat -c %Y "/proc/$pid_java" 2>/dev/null)")
    # « There are 2 of a max of 4 players online: Arekiyoh, CrazyTuf »
    if liste=$(docker exec minecraft rcon-cli list 2>/dev/null) && printf '%s' "$liste" | grep -q 'players online'; then
      etat=eveille
      joueurs=$(printf '%s' "$liste" | sed -n 's/.*players online: *//p' | tr ',' '\n' \
        | sed 's/^ *//; s/ *$//' | grep -E '^[A-Za-z0-9_]{1,16}$' \
        | awk 'NR > 1 { printf "," } { printf "\"%s\"", $0 }')
    else
      etat=demarrage
    fi
  elif [ -n "$lazymc" ]; then
    etat=endormi
  elif [ -n "$attend" ] && [ "$echecs" -gt 0 ]; then
    etat=attente
  else
    # installation du pack par itzg, avant lazymc
    etat=demarrage
  fi

  usage=$(docker stats --no-stream --format '{{.MemUsage}}' minecraft 2>/dev/null | tr -d ' ')
  if [ -n "$usage" ]; then
    mem_util=$(nombre "$(en_ko "${usage%%/*}")")
    mem_lim=$(nombre "$(en_ko "${usage#*/}")")
  fi
elif [ -n "$statut" ]; then
  etat=arrete
fi

# pour la page Minecraft : choix en service, profils du dépôt et leurs mondes, joueurs autorisés, archives
DONNEES=/volume1/applis/minecraft
liste() { awk 'NR > 1 { printf "," } { printf "%s", $0 }'; }
choix_profil=$(sed -n 's/^MC_PROFIL=//p' "$DONNEES/actif.env" 2>/dev/null)
choix_monde=$(sed -n 's/^LEVEL=//p' "$DONNEES/actif.env" 2>/dev/null)
profils=$(for f in /volume1/docker/dromnas/minecraft/profils/*.env; do
  [ -f "$f" ] || continue
  p=$(basename "$f" .env)
  printf '%s' "$p" | grep -Eq '^[a-z0-9][a-z0-9-]{0,39}$' || continue
  mondes=$(for l in "$DONNEES/$p"/*/level.dat; do
    [ -f "$l" ] || continue
    d=${l%/level.dat}; m=${d##*/}
    printf '%s' "$m" | grep -Eq '^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$' || continue
    printf '{"nom":"%s","taille":%s,"modifie":%s}\n' "$m" "$(du -sk "$d" | cut -f1)" "$(stat -c %Y "$l")"
  done | liste)
  # réglages : ceux choisis sur la page, sinon ceux du server.properties
  r=$DONNEES/$p/reglages.env; sp=$DONNEES/$p/server.properties
  val() { v=$(sed -n "s/^$1=//p" "$r" 2>/dev/null | tr -d '\r'); [ -n "$v" ] || v=$(sed -n "s/^$2=//p" "$sp" 2>/dev/null | tr -d '\r'); printf '%s' "$v"; }
  reglages=$(printf '{"mode":%s,"difficulte":%s,"imposer":%s,"pvp":%s,"vol":%s}' \
    "$(j "$(val MODE gamemode)")" "$(j "$(val DIFFICULTY difficulty)")" "$(j "$(val FORCE_GAMEMODE force-gamemode)")" "$(j "$(val PVP pvp)")" "$(j "$(val ALLOW_FLIGHT allow-flight)")")
  # icône : celle choisie sur la page, sinon celle du serveur ; copiée là où Caddy la sert
  icone=null
  for src in "$DONNEES/$p/icone.png" "$DONNEES/$p/icone.jpg" "$DONNEES/$p/server-icon.png"; do
    [ -f "$src" ] || continue
    copie="$DEST/mc-icone-$p.${src##*.}"
    cmp -s "$src" "$copie" || cp "$src" "$copie"
    icone=$(j "/mc-icone-$p.${src##*.}?v=$(stat -c %Y "$src")")
    break
  done
  printf '{"id":"%s","version":%s,"memoire":%s,"motd":%s,"icone":%s,"reglages":%s,"mondes":[%s]}\n' "$p" \
    "$(j "$(sed -n 's/^LAZYMC_VERSION=//p' "$f" | tr -d '\r')")" "$(j "$(sed -n 's/^MEMORY=//p' "$f" | tr -d '\r')")" \
    "$(j "$(sed -n 's/^MOTD=//p' "$f" | tr -d '\r')")" "$icone" "$reglages" "$mondes"
done | liste)
autorises=$(sed 's/\r$//' "$DONNEES/joueurs.txt" 2>/dev/null | grep -E '^[A-Za-z0-9_]{3,16}$' | sed 's/.*/"&"/' | liste)
# ops.txt s'il existe, sinon les ops actuels du profil en service
if [ -f "$DONNEES/ops.txt" ]; then
  ops=$(sed 's/\r$//' "$DONNEES/ops.txt" | grep -E '^[A-Za-z0-9_]{3,16}$' | sed 's/.*/"&"/' | liste)
else
  ops=$(jq -r '.[].name' "$DONNEES/$choix_profil/ops.json" 2>/dev/null | grep -E '^[A-Za-z0-9_]{3,16}$' | sed 's/.*/"&"/' | liste)
fi
archives=$(for a in /volume1/backup/minecraft/archives/*.tar.gz; do
  [ -f "$a" ] || continue
  n=${a##*/}
  printf '%s' "$n" | grep -Eq '^[A-Za-z0-9_.-]+$' || continue
  printf '{"fichier":"%s","taille":%s,"date":%s}\n' "$n" "$(du -sk "$a" | cut -f1)" "$(stat -c %Y "$a")"
done | liste)

cat > "$DEST/minecraft.json.tmp" <<FIN
{
  "maj": $(date +%s),
  "etat": "$etat",
  "conteneur": $(j "$statut"),
  "profil": $(j "$profil"),
  "monde": $(j "$monde"),
  "depuis": $depuis,
  "joueurs": [$joueurs],
  "max": $max,
  "echecs": $echecs,
  "memoire": { "utilise": $mem_util, "limite": $mem_lim },
  "choix": { "profil": $(j "$choix_profil"), "monde": $(j "$choix_monde") },
  "profils": [$profils],
  "autorises": [$autorises],
  "ops": [$ops],
  "archives": [$archives]
}
FIN
mv "$DEST/minecraft.json.tmp" "$DEST/minecraft.json"
