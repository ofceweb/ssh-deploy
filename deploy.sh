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
$ssh "$server" "echo Dossier de publication : \$(pwd)/$dir"

# Fichiers envoyés par la publication précédente. À la première publication
# par SSH, ce sont ceux du fichier d'état laissé par l'action FTP. Ce fichier
# se liste lui-même : il est écarté, pour rester sur le serveur.
if $ssh "$server" "test -f '$list'"; then
  $ssh "$server" "cat '$list'" > "$tmp/old"
elif $ssh "$server" "test -f '$ftp_state'"; then
  $ssh "$server" "cat '$ftp_state'" | jq -r '.data[] | select(.type == "file" and .name != ".ftp-deploy-sync-state.json") | .name' > "$tmp/old"
else
  touch "$tmp/old"
fi
sort -o "$tmp/old" "$tmp/old"

# Une entrée de la liste qui sort du dossier de publication arrête tout
if grep -qE '^/|(^|/)\.\.(/|$)' "$tmp/old"; then
  echo "La liste des fichiers publiés contient un chemin hors du dossier de publication : rien n'est envoyé ni supprimé" >&2
  exit 1
fi

# Fichiers à publier : ceux que rsync enverrait dans un dossier vide
printf '%s\n' "$INPUT_EXCLUDE" .ssh-deploy-files.txt .ftp-deploy-sync-state.json > "$tmp/exclude"
mkdir "$tmp/empty"
rsync -rl --dry-run --out-format='%n' --exclude-from="$tmp/exclude" "$INPUT_LOCAL_DIR/" "$tmp/empty/" \
  | sed '/\/$/d' | sort > "$tmp/new"

# Fichiers retirés du site depuis la publication précédente
comm -23 "$tmp/old" "$tmp/new" > "$tmp/deleted"
echo "Fichiers à supprimer :"
cat "$tmp/deleted"

if [ "$INPUT_DRY_RUN" = true ]; then
  echo "Mode à blanc : rien n'est changé sur le serveur."
  rsync -rl --checksum --itemize-changes --dry-run --exclude-from="$tmp/exclude" -e "$ssh" "$INPUT_LOCAL_DIR/" "$server:$dir/"
  exit 0
fi

$ssh "$server" "mkdir -p '$dir' && cd '$dir' && xargs -d '\n' rm -f --" < "$tmp/deleted"
# Dossiers vidés par ces suppressions. Un dossier encore occupé, ou un dossier
# vide que la publication n'a pas vidé, reste en place.
sed -n 's|/[^/]*$||p' "$tmp/deleted" | sort -u \
  | $ssh "$server" "cd '$dir' && xargs -d '\n' -r rmdir -p --ignore-fail-on-non-empty -- 2>/dev/null || true"
rsync -rl --checksum --itemize-changes --exclude-from="$tmp/exclude" -e "$ssh" "$INPUT_LOCAL_DIR/" "$server:$dir/"
$ssh "$server" "cat > '$list'" < "$tmp/new"
