#!/usr/bin/env bash
# Tests de bout en bout de deploy.sh contre un serveur SSH dans Docker.
# Usage : bash test/test.sh  (demande Docker, rsync et jq)
set -euo pipefail

ROOT=$(cd "$(dirname "$0")/.." && pwd)
WORK=$(mktemp -d)
IMAGE=ssh-deploy-test
CTR=ssh-deploy-test-$$
FAILED=0

cleanup() {
  docker rm -f "$CTR" >/dev/null 2>&1 || true
  rm -rf "$WORK"
}
trap cleanup EXIT

# --- Serveur de test ---------------------------------------------------------

ssh-keygen -q -t ed25519 -N '' -C test -f "$WORK/key"
docker build -q -t "$IMAGE" "$ROOT/test" >/dev/null
docker run -d --name "$CTR" -p 127.0.0.1::22 \
  -e AUTHORIZED_KEY="$(cat "$WORK/key.pub")" "$IMAGE" >/dev/null
PORT=$(docker port "$CTR" 22/tcp | head -n1 | sed 's/.*://')

for _ in $(seq 1 30); do
  ssh-keyscan -p "$PORT" 127.0.0.1 2>/dev/null > "$WORK/known_hosts" || true
  [ -s "$WORK/known_hosts" ] && break
  sleep 1
done
[ -s "$WORK/known_hosts" ] || { echo "Le serveur de test ne répond pas"; exit 1; }

# Exécute une commande sur le serveur, dans le dossier du compte.
srv() { docker exec -u deploy "$CTR" bash -c "cd /home/deploy && $1"; }
# Idem, en transmettant l'entrée standard.
srv_in() { docker exec -i -u deploy "$CTR" bash -c "cd /home/deploy && $1"; }

# Lance deploy.sh. Variables : LOCAL, DIR, DRY, HOSTS, EXCL.
deploy() {
  INPUT_USERNAME=deploy \
  INPUT_SSH_KEY="$(cat "$WORK/key")" \
  INPUT_HOST=127.0.0.1 \
  INPUT_PORT="$PORT" \
  INPUT_KNOWN_HOSTS="${HOSTS:-$(cat "$WORK/known_hosts")}" \
  INPUT_LOCAL_DIR="${LOCAL:-$WORK/site}" \
  INPUT_SERVER_DIR="${DIR-site}" \
  INPUT_EXCLUDE="${EXCL-.git*}" \
  INPUT_DRY_RUN="${DRY:-false}" \
  bash "$ROOT/deploy.sh" > "$WORK/out" 2>&1
}

check() {
  local desc=$1; shift
  if "$@"; then echo "ok   - $desc"; else echo "ÉCHEC - $desc"; FAILED=1; fi
}
exists()  { srv "test -e '$1' || test -L '$1'"; }
absent()  { ! exists "$1"; }
out_has() { grep -q -- "$1" "$WORK/out"; }

# --- 1. Première publication dans un dossier vide ----------------------------

mkdir -p "$WORK/site/sub/deep" "$WORK/site/.git" "$WORK/site/.github"
echo index > "$WORK/site/index.html"
echo a > "$WORK/site/sub/a.html"
echo b > "$WORK/site/sub/deep/b.html"
echo git > "$WORK/site/.git/config"
echo ci > "$WORK/site/.github/ci.yml"

deploy
check "première publication : fichiers envoyés" exists site/sub/deep/b.html
check "première publication : liste écrite" \
  srv "grep -qx 'sub/deep/b.html' site/.ssh-deploy-files.txt"
check "exclusions : .git et .github non envoyés" \
  bash -c "! docker exec -u deploy $CTR test -e /home/deploy/site/.git -o -e /home/deploy/site/.github"
check "le journal donne le dossier absolu" out_has "/home/deploy/site"

# --- 2. Fichier inchangé non renvoyé -----------------------------------------

srv "touch -d '2001-01-01' site/index.html"
deploy
check "fichier inchangé non renvoyé" \
  srv "[ \"\$(date -r site/index.html +%Y)\" = 2001 ]"
check "journal : aucun fichier envoyé" bash -c "! grep -q '^<f' $WORK/out"

# --- 3. Suppression limitée aux fichiers publiés -----------------------------

srv "echo autre > site/etranger.html && mkdir -p site/autre-depot && echo x > site/autre-depot/x.html && ln -s autre-depot site/lien && mkdir site/vide-etranger"
rm -r "$WORK/site/sub/deep"
deploy
check "fichier retiré du site supprimé" absent site/sub/deep/b.html
check "dossier devenu vide supprimé" absent site/sub/deep
check "dossier vide étranger gardé" exists site/vide-etranger
check "dossier parent non vide gardé" exists site/sub/a.html
check "fichier étranger gardé" exists site/etranger.html
check "dossier d'un autre dépôt gardé" exists site/autre-depot/x.html
check "lien symbolique étranger gardé" srv "test -L site/lien"

# --- 4. Fichier remplacé par un dossier, et inversement ----------------------

rm "$WORK/site/sub/a.html"; mkdir "$WORK/site/sub/a.html"; echo n > "$WORK/site/sub/a.html/n.html"
deploy
check "fichier remplacé par un dossier" exists site/sub/a.html/n.html
rm -r "$WORK/site/sub/a.html"; echo a > "$WORK/site/sub/a.html"
deploy
check "dossier remplacé par un fichier" srv "test -f site/sub/a.html"

# --- 5. Mode à blanc ---------------------------------------------------------

echo nouveau > "$WORK/site/nouveau.html"
rm "$WORK/site/sub/a.html"
before=$(srv "md5sum site/.ssh-deploy-files.txt")
DRY=true deploy
check "à blanc : rien d'envoyé" absent site/nouveau.html
check "à blanc : rien de supprimé" exists site/sub/a.html
check "à blanc : liste inchangée" \
  bash -c "[ \"$before\" = \"\$(docker exec -u deploy $CTR bash -c 'cd /home/deploy && md5sum site/.ssh-deploy-files.txt')\" ]"
check "à blanc : la suppression est annoncée" out_has "sub/a.html"
deploy

# --- 6. Première publication depuis un fichier d'état FTP --------------------

srv "mkdir -p ftp/img && echo 1 > ftp/garde.html && echo 2 > ftp/retire.html && echo 3 > ftp/img/retire.png && echo 4 > ftp/etranger.html"
srv_in "cat > ftp/.ftp-deploy-sync-state.json" <<'EOF'
{"description": "test", "version": "1.0.0", "data": [
  {"type": "file", "name": ".ftp-deploy-sync-state.json", "size": 1, "hash": "x"},
  {"type": "folder", "name": "img", "size": 0},
  {"type": "file", "name": "img/retire.png", "size": 1, "hash": "x"},
  {"type": "file", "name": "garde.html", "size": 1, "hash": "x"},
  {"type": "file", "name": "retire.html", "size": 1, "hash": "x"}
]}
EOF
mkdir -p "$WORK/ftp"; echo 1 > "$WORK/ftp/garde.html"
LOCAL=$WORK/ftp DIR=ftp deploy
check "état FTP : fichier retiré supprimé" absent ftp/retire.html
check "état FTP : fichier d'un sous-dossier supprimé" absent ftp/img/retire.png
check "état FTP : fichier étranger gardé" exists ftp/etranger.html
check "état FTP : dossier devenu vide supprimé" absent ftp/img
check "état FTP : fichier d'état gardé" exists ftp/.ftp-deploy-sync-state.json
check "état FTP : liste écrite" srv "test -f ftp/.ssh-deploy-files.txt"

# --- 7. Dossier non vide sans liste ----------------------------------------

srv "mkdir -p inconnu && echo z > inconnu/z.html"
mkdir -p "$WORK/inconnu"; echo y > "$WORK/inconnu/y.html"
LOCAL=$WORK/inconnu DIR=inconnu deploy
check "dossier non vide sans liste : fichiers envoyés" exists inconnu/y.html
check "dossier non vide sans liste : rien de supprimé" exists inconnu/z.html

# --- 8. Clé d'hôte inconnue --------------------------------------------------

ssh-keygen -q -t ed25519 -N '' -f "$WORK/other"
fake="[127.0.0.1]:$PORT $(cut -d' ' -f1,2 "$WORK/other.pub")"
if HOSTS=$fake DIR=autre deploy; then spoof=accepted; else spoof=refused; fi
check "clé d'hôte inconnue : publication refusée" [ "$spoof" = refused ]
check "clé d'hôte inconnue : rien de créé" absent autre

# --- 9. Dossier distant non défini ou dangereux ------------------------------

if DIR= deploy; then r=accepted; else r=refused; fi
check "server-dir vide : publication refusée" [ "$r" = refused ]
check "server-dir vide : message clair" out_has "server-dir n'est pas défini : rien n'est envoyé ni supprimé"
check "server-dir vide : aucune connexion" bash -c "! grep -q 'Dossier de publication' $WORK/out"
check "server-dir vide : rien de créé à la racine du compte" absent index.html
if DIR=site/../autre deploy; then r=accepted; else r=refused; fi
check "server-dir avec .. : publication refusée" [ "$r" = refused ]
if DIR="a'b" deploy; then r=accepted; else r=refused; fi
check "server-dir avec apostrophe : publication refusée" [ "$r" = refused ]

# --- 10. Liste précédente qui sort du dossier de publication -----------------

srv "echo secret > secret.html && cp site/.ssh-deploy-files.txt liste.bak && echo ../secret.html >> site/.ssh-deploy-files.txt"
rm "$WORK/site/nouveau.html"
if deploy; then r=accepted; else r=refused; fi
check "entrée ../ dans la liste : publication refusée" [ "$r" = refused ]
check "entrée ../ dans la liste : fichier hors du dossier gardé" exists secret.html
check "entrée ../ dans la liste : rien de supprimé" exists site/nouveau.html
srv "cp liste.bak site/.ssh-deploy-files.txt && echo /home/deploy/secret.html >> site/.ssh-deploy-files.txt"
if deploy; then r=accepted; else r=refused; fi
check "entrée absolue dans la liste : publication refusée" [ "$r" = refused ]
check "entrée absolue dans la liste : fichier hors du dossier gardé" exists secret.html
check "entrée absolue dans la liste : rien de supprimé" exists site/nouveau.html
srv "mv liste.bak site/.ssh-deploy-files.txt"

# --- 11. Nouveau document dont les dossiers parents n'existent pas -----------

mkdir -p "$WORK/doc"; echo v1 > "$WORK/doc/index.html"
LOCAL=$WORK/doc DIR=2025/23/v1/ deploy
check "dossiers parents créés" exists 2025/23/v1/index.html

# --- 12. Publication à la racine du compte (server-dir: ./) ------------------

mkdir -p "$WORK/racine/css"; echo r > "$WORK/racine/racine.html"; echo c > "$WORK/racine/css/c.css"
LOCAL=$WORK/racine DIR=./ deploy
check "racine : fichiers envoyés" exists racine.html
check "racine : liste écrite" srv "grep -qx 'css/c.css' .ssh-deploy-files.txt"
rm -r "$WORK/racine/css"
LOCAL=$WORK/racine DIR=./ deploy
check "racine : fichier retiré supprimé" absent css
check "racine : dossiers des autres dépôts gardés" exists site/index.html
check "racine : clés du compte gardées" exists .ssh/authorized_keys

echo
if [ "$FAILED" = 0 ]; then echo "Tous les tests passent."; else echo "Des tests échouent."; exit 1; fi
