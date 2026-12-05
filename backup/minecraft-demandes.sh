#!/bin/sh
# Demandes de la page Minecraft du Hub (table mc_demandes de la base hub) :
# le cron en prend une par minute, l'applique et écrit le résultat.
# Changer de profil, de monde ou de joueurs = refusé si quelqu'un joue, sauvegarde d'abord,
# minecraft/appliquer puis « docker compose up -d minecraft ».
set -u
export PATH=/usr/local/bin:/usr/bin:/bin:$PATH

DEPOT=/volume1/docker/dromnas
DONNEES=/volume1/applis/minecraft
ARCHIVES=/volume1/backup/minecraft/archives
IMPORTS=$DONNEES/imports

sql() { docker exec -i db psql -U drom -d hub -v ON_ERROR_STOP=1 -AtX "$@"; }

# zips envoyés dont l'import n'a jamais été demandé
find "$IMPORTS" -maxdepth 1 -name '*.zip' -mtime +1 -delete 2>/dev/null

ligne=$(echo "select id, action, coalesce(profil, ''), coalesce(monde, ''), coalesce(graine, ''), coalesce(pseudo, ''), coalesce(reglages::text, '') from mc_prendre();" | sql -F '|') || exit 1
[ -n "$ligne" ] || exit 0
IFS='|' read -r id action profil monde graine pseudo reglages <<FIN
$ligne
FIN

terminer() {
  echo "$(date '+%F %T') demande $id ($action) : $1 : $2"
  sql -v id="$id" -v r="$1" -v m="$2" >/dev/null <<'FIN'
select mc_terminer(:id, :'r', :'m');
FIN
  exit 0
}
refuser() { terminer refusee "$1"; }
echouer() { terminer erreur "$1"; }

# mêmes formats que la base, ces valeurs deviennent des noms de dossiers
valide() { printf '%s' "$2" | grep -Eq "$1"; }
[ -z "$profil" ] || valide '^[a-z0-9][a-z0-9-]{0,39}$' "$profil" || refuser "Profil invalide."
[ -z "$monde" ] || valide '^[A-Za-z0-9][A-Za-z0-9_-]{0,39}$' "$monde" || refuser "Nom de monde invalide."
[ -z "$graine" ] || valide '^-?[A-Za-z0-9_]{1,32}$' "$graine" || refuser "Graine invalide."
[ -z "$pseudo" ] || valide '^[A-Za-z0-9_]{3,16}$' "$pseudo" || refuser "Pseudo invalide."

# choix en service
actif_profil=$(sed -n 's/^MC_PROFIL=//p' "$DONNEES/actif.env" 2>/dev/null)
actif_monde=$(sed -n 's/^LEVEL=//p' "$DONNEES/actif.env" 2>/dev/null)
[ -n "$actif_profil" ] && [ -n "$actif_monde" ] || echouer "actif.env illisible : relancer minecraft/appliquer à la main."

# personne en ligne ? (serveur endormi = personne)
occupe() {
  if liste=$(docker exec minecraft rcon-cli list 2>/dev/null) && printf '%s' "$liste" | grep -q 'players online'; then
    n=$(printf '%s' "$liste" | sed -n 's/^There are \([0-9]*\) of.*/\1/p')
    if [ "${n:-0}" -gt 0 ]; then
      refuser "$(printf '%s' "$liste" | sed -n 's/.*players online: *//p' | tr -d '\r') en jeu : réessaie quand plus personne n'est connecté."
    fi
  elif docker exec minecraft sh -c 'grep -qx java /proc/[0-9]*/comm' 2>/dev/null; then
    refuser "Le serveur est en train de démarrer : réessaie dans 2 minutes."
  fi
}

sauvegarder() {
  sh /backup/minecraft.sh 2>>/volume1/backup/minecraft/minecraft.log || echouer "La sauvegarde a échoué, rien n'a été changé (voir minecraft.log)."
}

# droits du conteneur (uid 1000), sans les ACL d'UGOS
droits() {
  chown -R 1000:1000 "$1"
  command -v setfacl >/dev/null && setfacl -R -b "$1"
  chmod 755 "$1"
}

relancer() {
  sh "$DEPOT/minecraft/appliquer" "$1" "$2" ${3:+"$3"} >/dev/null || echouer "minecraft/appliquer a refusé : rien n'a été relancé."
  docker compose --project-directory "$DEPOT" -f "$DEPOT/compose.yml" up -d minecraft >/dev/null 2>&1 \
    || echouer "docker compose n'a pas pu relancer minecraft."
}

pseudo_autorise() { grep -qix "$1" "$DONNEES/joueurs.txt" 2>/dev/null; }
est_op() { grep -qix "$1" "$DONNEES/ops.txt" 2>/dev/null; }
# ops.txt n'existe qu'une fois les opérateurs gérés par la page : on part des ops actuels
ops_init() {
  [ -f "$DONNEES/ops.txt" ] && return
  jq -r '.[].name' "$DONNEES/$actif_profil/ops.json" 2>/dev/null | grep -E '^[A-Za-z0-9_]{3,16}$' > "$DONNEES/ops.txt" || true
}

case "$action" in
  sauvegarder)
    sauvegarder
    terminer faite "$(tail -n 1 /volume1/backup/minecraft/minecraft.log | cut -c21-)" ;;

  joueur_ajouter)
    pseudo_autorise "$pseudo" && refuser "$pseudo est déjà autorisé."
    # même vérification qu'itzg au démarrage : un pseudo inconnu bloquerait le serveur
    rep=$(curl -sS -m 15 -A dromnas "https://playerdb.co/api/player/minecraft/$pseudo" 2>/dev/null) \
      || echouer "Impossible de vérifier le pseudo (playerdb ne répond pas) : réessaie plus tard."
    nom=$(printf '%s' "$rep" | jq -r 'if .success then .data.player.username else empty end' 2>/dev/null)
    valide '^[A-Za-z0-9_]{3,16}$' "$nom" || refuser "Pseudo introuvable chez Mojang : $pseudo."
    occupe
    echo "$nom" >> "$DONNEES/joueurs.txt"
    relancer "$actif_profil" "$actif_monde"
    terminer faite "$nom ajouté, serveur relancé." ;;

  joueur_retirer)
    pseudo_autorise "$pseudo" || refuser "$pseudo n'est pas dans la liste."
    [ "$(grep -civx "$pseudo" "$DONNEES/joueurs.txt")" -gt 0 ] || refuser "Il faut garder au moins un joueur."
    occupe
    grep -vix "$pseudo" "$DONNEES/joueurs.txt" > "$DONNEES/joueurs.txt.tmp" && mv "$DONNEES/joueurs.txt.tmp" "$DONNEES/joueurs.txt"
    if est_op "$pseudo"; then
      grep -vix "$pseudo" "$DONNEES/ops.txt" > "$DONNEES/ops.txt.tmp" || true
      mv "$DONNEES/ops.txt.tmp" "$DONNEES/ops.txt"
    fi
    relancer "$actif_profil" "$actif_monde"
    terminer faite "$pseudo retiré, serveur relancé." ;;

  op_ajouter)
    pseudo_autorise "$pseudo" || refuser "$pseudo n'est pas un joueur autorisé."
    ops_init
    est_op "$pseudo" && refuser "$pseudo est déjà op."
    occupe
    nom=$(grep -ix "$pseudo" "$DONNEES/joueurs.txt" | head -1)
    echo "$nom" >> "$DONNEES/ops.txt"
    relancer "$actif_profil" "$actif_monde"
    terminer faite "$nom est op, serveur relancé." ;;

  op_retirer)
    ops_init
    est_op "$pseudo" || refuser "$pseudo n'est pas op."
    occupe
    grep -vix "$pseudo" "$DONNEES/ops.txt" > "$DONNEES/ops.txt.tmp" || true
    mv "$DONNEES/ops.txt.tmp" "$DONNEES/ops.txt"
    relancer "$actif_profil" "$actif_monde"
    terminer faite "$pseudo n'est plus op, serveur relancé." ;;

  icone)
    [ -f "$DEPOT/minecraft/profils/$profil.env" ] || refuser "Pas de profil $profil dans le dépôt."
    src=
    for e in png jpg; do [ -f "$IMPORTS/$profil--icone.$e" ] && src="$IMPORTS/$profil--icone.$e" && ext=$e; done
    [ -n "$src" ] || refuser "L'icône n'est pas arrivée sur le NAS : renvoie-la."
    [ "$profil" != "$actif_profil" ] || occupe
    mkdir -p "$DONNEES/$profil"
    rm -f "$DONNEES/$profil/icone.png" "$DONNEES/$profil/icone.jpg"
    mv "$src" "$DONNEES/$profil/icone.$ext"
    chown 1000:1000 "$DONNEES/$profil/icone.$ext"
    if [ "$profil" = "$actif_profil" ]; then
      relancer "$actif_profil" "$actif_monde"
      terminer faite "Nouvelle icône pour $profil, serveur relancé."
    fi
    terminer faite "Nouvelle icône pour $profil : elle servira au prochain démarrage de ce profil." ;;

  icone_retirer)
    [ -f "$DEPOT/minecraft/profils/$profil.env" ] || refuser "Pas de profil $profil dans le dépôt."
    [ "$profil" != "$actif_profil" ] || occupe
    rm -f "$DONNEES/$profil/icone.png" "$DONNEES/$profil/icone.jpg" "$DONNEES/$profil/server-icon.png"
    if [ "$profil" = "$actif_profil" ]; then
      relancer "$actif_profil" "$actif_monde"
      terminer faite "Icône retirée de $profil, serveur relancé."
    fi
    terminer faite "Icône retirée de $profil." ;;

  reglages)
    [ -f "$DEPOT/minecraft/profils/$profil.env" ] || refuser "Pas de profil $profil dans le dépôt."
    # valeurs connues seulement, la base les a déjà vérifiées
    mode=$(printf '%s' "$reglages" | jq -r '.mode // empty')
    difficulte=$(printf '%s' "$reglages" | jq -r '.difficulte // empty')
    imposer=$(printf '%s' "$reglages" | jq -r '.imposer | tostring')
    pvp=$(printf '%s' "$reglages" | jq -r '.pvp | tostring')
    vol=$(printf '%s' "$reglages" | jq -r '.vol | tostring')
    valide '^(survival|creative|adventure|spectator)$' "$mode" || refuser "Mode de jeu inconnu."
    valide '^(peaceful|easy|normal|hard)$' "$difficulte" || refuser "Difficulté inconnue."
    for b in "$imposer" "$pvp" "$vol"; do valide '^(true|false)$' "$b" || refuser "Réglage invalide."; done
    [ "$profil" != "$actif_profil" ] || occupe
    mkdir -p "$DONNEES/$profil"
    printf 'MODE=%s\nDIFFICULTY=%s\nFORCE_GAMEMODE=%s\nPVP=%s\nALLOW_FLIGHT=%s\n' "$mode" "$difficulte" "$imposer" "$pvp" "$vol" > "$DONNEES/$profil/reglages.env"
    if [ "$profil" = "$actif_profil" ]; then
      relancer "$actif_profil" "$actif_monde"
      terminer faite "Réglages de $profil appliqués, serveur relancé."
    fi
    terminer faite "Réglages de $profil enregistrés : ils serviront au prochain démarrage de ce profil." ;;

  monde_jouer)
    [ "$monde" != "$actif_monde" ] || refuser "$monde est déjà le monde en service."
    [ -f "$DONNEES/$actif_profil/$monde/level.dat" ] || refuser "Pas de monde $monde dans ce profil."
    occupe
    sauvegarder
    droits "$DONNEES/$actif_profil/$monde"
    relancer "$actif_profil" "$monde"
    terminer faite "Le serveur joue maintenant sur $monde (sauvegarde faite avant)." ;;

  monde_nouveau)
    [ ! -e "$DONNEES/$actif_profil/$monde" ] || refuser "Un dossier $monde existe déjà dans ce profil."
    occupe
    sauvegarder
    relancer "$actif_profil" "$monde" "$graine"
    terminer faite "Nouveau monde $monde : il sera créé à la première connexion${graine:+ (graine $graine)}." ;;

  monde_archiver)
    [ "$monde" != "$actif_monde" ] || refuser "Le monde en service ne s'archive pas : joue d'abord sur un autre."
    [ -f "$DONNEES/$actif_profil/$monde/level.dat" ] || refuser "Pas de monde $monde dans ce profil."
    mkdir -p "$ARCHIVES"
    archive="$ARCHIVES/$actif_profil-$monde-$(date +%F-%H%M).tar.gz"
    tar czf "$archive" -C "$DONNEES/$actif_profil" "$monde" || echouer "L'archive a échoué, le monde est intact."
    # le dossier ne part qu'une fois l'archive relue
    tar tzf "$archive" | grep -q "^$monde/level.dat$" || echouer "L'archive est illisible, le monde est intact."
    rm -rf "${DONNEES:?}/${actif_profil:?}/${monde:?}"
    terminer faite "$monde archivé ($(du -sh "$archive" | cut -f1)) dans backup/minecraft/archives." ;;

  monde_importer)
    zip="$IMPORTS/$profil--$monde.zip"
    [ -f "$zip" ] || refuser "Le zip de $monde n'est pas arrivé sur le NAS : renvoie-le."
    jeter() { rm -f "$zip"; refuser "$1"; }
    [ -f "$DEPOT/minecraft/profils/$profil.env" ] || jeter "Pas de profil $profil dans le dépôt."
    [ ! -e "$DONNEES/$profil/$monde" ] || jeter "Un monde $monde existe déjà dans ce profil."
    liste=$(unzip -Z1 "$zip" 2>/dev/null) || jeter "Zip illisible."
    # chemins piégés (absolus, remontées, antislashs) et liens symboliques
    printf '%s\n' "$liste" | grep -Eq '^/|(^|/)\.\.(/|$)|\\' && jeter "Zip refusé : il contient des chemins dangereux."
    unzip -Z "$zip" | grep -q '^l' && jeter "Zip refusé : il contient des liens."
    # le monde = le dossier du level.dat le moins profond
    niveau=$(printf '%s\n' "$liste" | grep -E '(^|/)level\.dat$' | awk -F/ '{ print NF "\t" $0 }' | sort -n | head -1 | cut -f2)
    [ -n "$niveau" ] || jeter "Pas de level.dat dans ce zip : ce n'est pas un monde Minecraft."
    prefixe=${niveau%level.dat}
    total=$(unzip -Zt "$zip" | sed -n 's/.*files*, \([0-9]*\) bytes uncompressed.*/\1/p')
    libre=$(df -Pk "$DONNEES" | awk 'NR == 2 { print $4 }')
    [ $(( ${total:-0} / 1024 * 2 + 1048576 )) -lt "${libre:-0}" ] || jeter "Pas assez de place sur le SSD pour ce monde."
    tmp="$IMPORTS/.import-$id"
    mkdir -p "$tmp"
    if ! unzip -q "$zip" -d "$tmp" || [ ! -f "$tmp/${prefixe}level.dat" ]; then
      rm -rf "${tmp:?}"
      jeter "Décompression ratée, rien n'a été changé."
    fi
    if [ ! -d "$DONNEES/$profil" ]; then mkdir -p "$DONNEES/$profil"; droits "$DONNEES/$profil"; fi
    if [ -z "$prefixe" ]; then
      mv "$tmp" "$DONNEES/$profil/$monde"
    else
      mv "$tmp/${prefixe%/}" "$DONNEES/$profil/$monde"
      rm -rf "${tmp:?}"
    fi
    rm -f "$DONNEES/$profil/$monde/session.lock"
    droits "$DONNEES/$profil/$monde"
    rm -f "$zip"
    terminer faite "Monde $monde importé dans $profil ($(du -sh "$DONNEES/$profil/$monde" | cut -f1)) : « Jouer dessus » pour l'utiliser." ;;

  profil)
    [ "$profil" != "$actif_profil" ] || refuser "$profil est déjà le profil en service."
    [ -f "$DEPOT/minecraft/profils/$profil.env" ] || refuser "Pas de profil $profil dans le dépôt."
    occupe
    sauvegarder
    nouveau=non
    if [ ! -d "$DONNEES/$profil" ]; then nouveau=oui; mkdir -p "$DONNEES/$profil"; droits "$DONNEES/$profil"; fi
    relancer "$profil" "${monde:-world}"
    if [ "$nouveau" = oui ]; then
      terminer faite "Profil $profil activé : le pack se télécharge au premier démarrage (plusieurs minutes)."
    fi
    terminer faite "Profil $profil activé, monde ${monde:-world}." ;;

  *)
    refuser "Action inconnue." ;;
esac
