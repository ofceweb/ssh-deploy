# ssh-deploy

Action GitHub qui publie un dossier sur l'hébergement de l'OFCE par SSH. Elle supprime sur le serveur les fichiers que la publication précédente du dépôt avait envoyés et qui ont disparu du dossier local, puis envoie avec `rsync` les fichiers dont le contenu a changé. Les autres fichiers du dossier distant ne sont jamais touchés.

## Usage

```yaml
- name: Publication
  uses: ofceweb/ssh-deploy@v1
  with:
    username: ${{ secrets.WP_USER }}
    ssh-key: ${{ secrets.WP_SSH_KEY }}
    local-dir: ./
    server-dir: ${{ vars.FTP_SERVER_DIR }}
```

La clé publique du compte doit figurer dans le fichier `.ssh/authorized_keys` du compte sur l'hébergement, et la clé privée dans un secret GitHub, de l'organisation ou du dépôt.

## Entrées

| Entrée | Défaut | Rôle |
|---|---|---|
| `username` | | Compte SSH de l'hébergement |
| `ssh-key` | | Clé privée SSH du compte |
| `local-dir` | `./` | Dossier local à publier |
| `server-dir` | | Dossier de publication, relatif au dossier d'arrivée du compte. `./` désigne le dossier d'arrivée lui-même |
| `exclude` | `.git*` et `node_modules/` | Motifs des fichiers à ne pas publier, un par ligne, dans la syntaxe des filtres de `rsync` |
| `dry-run` | `false` | `true` affiche ce qui serait envoyé et supprimé, sans rien changer sur le serveur |
| `host` | `ssh.cluster106.hosting.ovh.net` | Serveur SSH |
| `port` | `22` | Port SSH |
| `known-hosts` | Clés de `ssh.cluster106.hosting.ovh.net` | Lignes `known_hosts` du serveur |

Un motif d'exclusion sans `/` initial s'applique à tous les niveaux : `.git*` exclut `.git`, `.github` et `.gitignore` partout. Un motif qui commence par `/` ne s'applique qu'à la racine du dossier local, comme `/CNAME`.

## Règle de suppression

Après chaque publication, l'action écrit dans le dossier de publication le fichier `.ssh-deploy-files.txt`, qui liste les fichiers envoyés. À la publication suivante, un fichier de cette liste absent du dossier local est supprimé sur le serveur. Un fichier absent de la liste n'est jamais supprimé. Un chemin de la liste devenu un dossier sur le serveur reste en place, même si le journal l'annonce parmi les fichiers à supprimer. Un dossier vidé par ces suppressions est supprimé à son tour, alors qu'un dossier vide que la publication n'a pas vidé reste en place.

Cette règle protège les fichiers des autres dépôts qui publient dans le même dossier ou dans ses sous-dossiers. Par exemple, `webhome` publie à la racine du site, où se trouvent aussi les dossiers `wp`, `pb` et `prev` publiés par d'autres dépôts.

À la première publication d'un dépôt par cette action, la liste précédente est tirée du fichier `.ftp-deploy-sync-state.json` laissé sur le serveur par l'action `SamKirkland/FTP-Deploy-Action`. Les fichiers retirés du site depuis la dernière publication par FTP sont donc supprimés. Le fichier d'état FTP reste sur le serveur, pour que le dépôt puisse revenir à une publication par FTP. Dans un dossier qui n'a ni l'une ni l'autre de ces listes, la première publication envoie les fichiers sans rien supprimer.

## Garde-fous

- Une publication sans `server-dir` échoue avant toute connexion, avec le message « server-dir n'est pas défini : rien n'est envoyé ni supprimé ». Un `server-dir` qui contient `..` ou une apostrophe est refusé de la même façon.
- Une liste `.ssh-deploy-files.txt` qui contient un chemin absolu ou un segment `..` arrête la publication avant toute suppression.
- Une liste précédente illisible, par exemple après une coupure de la connexion, arrête la publication avant tout envoi et toute suppression.
- L'action affiche le chemin absolu du dossier de publication sur le serveur.
- Le mode à blanc (`dry-run: true`) affiche les fichiers à envoyer et à supprimer sans rien changer sur le serveur. Il s'utilise avant la première publication d'un dépôt.
- La clé d'hôte du serveur est fixée dans `known-hosts` : un serveur qui présente une autre clé fait échouer la publication.

## Tests

```bash
bash test/test.sh
```

Les tests lancent un serveur SSH dans Docker, sous Debian comme l'hébergement, puis publient dans ce serveur. Ils demandent Docker, `rsync` et `jq`. La CI les lance à chaque push.

## Publication d'une version

Les workflows appellent l'action par l'étiquette `v1` : déplacer cette étiquette change donc la publication de tous les dépôts à la fois. Une nouvelle version suit ces étapes.

1. Les tests passent, en local et dans la CI.
2. Le commit reçoit une étiquette `v1.x.y`, poussée seule :

   ```bash
   git tag v1.0.1
   git push origin v1.0.1
   ```

3. Un dépôt appelle `ofceweb/ssh-deploy@v1.0.1` avec `dry-run: true`, et la liste des fichiers à envoyer et à supprimer est relue.
4. Les changements du script sont relus par une seconde personne.
5. L'étiquette `v1` est déplacée sur le même commit :

   ```bash
   git tag -f v1
   git push -f origin v1
   ```

Un changement incompatible avec les workflows existants reçoit une étiquette `v2`.
