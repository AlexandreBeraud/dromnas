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
  "memoire": { "utilise": $mem_util, "limite": $mem_lim }
}
FIN
mv "$DEST/minecraft.json.tmp" "$DEST/minecraft.json"
