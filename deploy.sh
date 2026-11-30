#!/usr/bin/env bash
# Publie un dossier par SSH avec rsync. Les entrées sont décrites dans action.yml.
# Sur le serveur, l'action ne supprime que les fichiers que la publication
# précédente avait envoyés, listés dans .ssh-deploy-files.txt.
set -euo pipefail
export LC_ALL=C

# Dossier distant : obligatoire, et sans « .. » ni apostrophe, parce qu'il est
# inséré entre apostrophes dans les commandes lancées sur le serveur
case "${INPUT_SERVER_DIR:-}" in
  "") echo "server-dir n'est pas défini : rien n'est envoyé ni supprimé" >&2; exit 1 ;;
  *..*|*\'*) echo "server-dir contient « .. » ou une apostrophe : rien n'est envoyé ni supprimé" >&2; exit 1 ;;
esac

dir="${INPUT_SERVER_DIR%/}"
list="$dir/.ssh-deploy-files.txt"
ftp_state="$dir/.ftp-deploy-sync-state.json"
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT

# Connexion : clé du compte, et clé du serveur vérifiée
echo "$INPUT_SSH_KEY" > "$tmp/key"
chmod 600 "$tmp/key"
echo "$INPUT_KNOWN_HOSTS" > "$tmp/known_hosts"
ssh="ssh -i $tmp/key -p $INPUT_PORT -o UserKnownHostsFile=$tmp/known_hosts -o StrictHostKeyChecking=yes -o BatchMode=yes"
server="$INPUT_USERNAME@$INPUT_HOST"
$ssh "$server" "echo Dossier de publication : \"\$(pwd)\"/'$dir'"

unreadable() {
  echo "Lecture de la liste précédente impossible : rien n'est envoyé ni supprimé" >&2
  exit 1
}

# Présence d'un fichier sur le serveur. Seul le code 1 de « test -f » dit qu'il
# est absent : une connexion en échec ne doit pas passer pour une absence.
remote_file() {
  local code=0
  $ssh "$server" "test -f '$1'" || code=$?
  [ "$code" -le 1 ] || unreadable
  return "$code"
}

# Fichiers envoyés par la publication précédente. À la première publication
# par SSH, ce sont ceux du fichier d'état laissé par l'action FTP. Ce fichier
# se liste lui-même : il est écarté, pour rester sur le serveur. jq -s : un
# fichier d'état vide est une erreur.
if remote_file "$list"; then
  $ssh "$server" "cat '$list'" > "$tmp/old" || unreadable
elif remote_file "$ftp_state"; then
  $ssh "$server" "cat '$ftp_state'" | jq -rs '.[0].data[] | select(.type == "file" and .name != ".ftp-deploy-sync-state.json") | .name' > "$tmp/old" || unreadable
else
  touch "$tmp/old"
fi
sort -o "$tmp/old" "$tmp/old"

# Une entrée de la liste qui sort du dossier de publication arrête tout
if grep -qE '^/|(^|/)\.\.(/|$)' "$tmp/old"; then
  echo "La liste des fichiers publiés contient un chemin hors du dossier de publication : rien n'est envoyé ni supprimé" >&2
  exit 1
fi

# Fichiers à publier : ceux que rsync enverrait dans un dossier vide. Sans -8,
# rsync remplace les accents d'un nom par des codes.
printf '%s\n' "$INPUT_EXCLUDE" .ssh-deploy-files.txt .ftp-deploy-sync-state.json > "$tmp/exclude"
mkdir "$tmp/empty"
rsync -rl -8 --dry-run --out-format='%n' --exclude-from="$tmp/exclude" "$INPUT_LOCAL_DIR/" "$tmp/empty/" \
  | sed '/\/$/d' | sort > "$tmp/new"

# Fichiers retirés du site depuis la publication précédente
comm -23 "$tmp/old" "$tmp/new" > "$tmp/deleted"
echo "Fichiers à supprimer :"
cat "$tmp/deleted"

if [ "$INPUT_DRY_RUN" = true ]; then
  echo "Mode à blanc : rien n'est changé sur le serveur."
  rsync -rl -8 --checksum --itemize-changes --dry-run --exclude-from="$tmp/exclude" -e "$ssh" "$INPUT_LOCAL_DIR/" "$server:$dir/"
  exit 0
fi

# Une entrée devenue un dossier sur le serveur n'est plus un fichier publié :
# elle reste en place. Toute autre suppression impossible arrête tout.
$ssh "$server" "mkdir -p '$dir' && cd '$dir' && xargs -d '\n' sh -c '
  for f; do if [ ! -d \"\$f\" ] || [ -L \"\$f\" ]; then rm -f -- \"\$f\" || code=1; fi; done
  exit \${code:-0}' sh" < "$tmp/deleted"
# Dossiers vidés par ces suppressions. Un dossier encore occupé, ou un dossier
# vide que la publication n'a pas vidé, reste en place.
sed -n 's|/[^/]*$||p' "$tmp/deleted" | sort -u \
  | $ssh "$server" "cd '$dir' && xargs -d '\n' -r rmdir -p --ignore-fail-on-non-empty -- 2>/dev/null || true"
rsync -rl -8 --checksum --itemize-changes --exclude-from="$tmp/exclude" -e "$ssh" "$INPUT_LOCAL_DIR/" "$server:$dir/"
$ssh "$server" "cat > '$list'" < "$tmp/new"
