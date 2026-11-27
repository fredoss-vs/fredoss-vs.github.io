<div align="center">

<img src="https://raw.githubusercontent.com/go-gitea/gitea/main/assets/logo.svg" alt="Logo Gitea" width="110">

# Gitea sur Raspberry Pi

**Une forge Git auto-hébergée, légère et prête pour la production.**

Gitea, PostgreSQL, Traefik et Gitea Actions dans une seule stack Docker Compose, avec sauvegardes automatiques, healthchecks et une procédure de mise à jour éprouvée.

![Gitea](https://img.shields.io/badge/Gitea-28.4.0-609926?logo=gitea&logoColor=white)
![Gitea Runner](https://img.shields.io/badge/Gitea%20Runner-6.0.1-609926?logo=gitea&logoColor=white)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-16-4169E1?logo=postgresql&logoColor=white)
![Docker Compose](https://img.shields.io/badge/Docker%20Compose-v2-2496ED?logo=docker&logoColor=white)
![Traefik](https://img.shields.io/badge/Traefik-reverse%20proxy-24A1C1?logo=traefikproxy&logoColor=white)
![Raspberry Pi](https://img.shields.io/badge/Raspberry%20Pi-arm64-A22846?logo=raspberrypi&logoColor=white)

[Démarrage rapide](#-démarrage-rapide) · [Architecture](#-architecture) · [Configuration](#-configuration) · [Gitea Actions](#-gitea-actions) · [Sauvegarde](#-sauvegarde--restauration) · [Mise à jour](#-mise-à-jour) · [Dépannage](#-dépannage) · [Sécurité](#-sécurité)

</div>

---

## ✨ Fonctionnalités

- **Gitea + PostgreSQL 16** — base de données robuste plutôt que SQLite
- **Publication sous un sous-chemin** (`https://<hôte>/gitea/`) derrière Traefik, TLS géré par le proxy
- **Gitea Actions** — runner intégré, jobs exécutés dans des conteneurs Docker arm64
- **Sauvegarde automatique** de la base chaque jour, avec rotation (7 jours, 4 semaines, 3 mois)
- **Réseau base de données isolé** (`internal: true`) — PostgreSQL n'a aucun accès sortant
- **Healthchecks** sur chaque service et limites CPU / mémoire adaptées à un Raspberry Pi
- **Instance privée par défaut** — inscriptions fermées, connexion obligatoire

---

## 🚀 Démarrage rapide

> [!NOTE]
> Prérequis : Docker Engine et Docker Compose v2, un Traefik déjà en place sur le réseau Docker externe `proxy`, avec un point d'entrée `websecure`.

```bash
# 1. Récupérer la stack
git clone <url-de-ce-depot> gitea && cd gitea

# 2. Renseigner les variables (mots de passe, domaine)
cp .env.example .env
vi .env

# 3. Démarrer
./deploy.sh            # ou ./deploy.sh --pull pour télécharger les images d'abord
```

`deploy.sh` vérifie `.env`, génère les secrets Gitea, crée le réseau `proxy` et `runner/config.yaml` s'ils manquent, puis démarre les services dans l'ordre en attendant que chacun soit sain. Au premier démarrage, PostgreSQL crée automatiquement la base et l'utilisateur Gitea.

Ouvrez ensuite `https://<IP_SERVEUR>/gitea/`, créez le compte administrateur, puis appliquez la section [Limiter l'accès](#limiter-laccès).

**Activer le runner** : adaptez les labels dans `runner/config.yaml` ([Gitea Actions](#-gitea-actions)), générez un jeton, placez-le dans `RUNNER_REGISTRATION_TOKEN`, puis relancez `./deploy.sh`.

> [!IMPORTANT]
> Ne lancez pas `docker compose up` avant `./deploy.sh` : si `runner/config.yaml` n'existe pas, Docker crée un **dossier** à sa place et le runner ne démarre jamais. Voir [Dépannage](#-dépannage).

---

## 🧭 Architecture

```mermaid
flowchart LR
    client["Navigateur / client Git"]
    traefik["Traefik<br/>TLS + strip /gitea"]
    gitea["Gitea<br/>:3000 / :22"]
    pg[("PostgreSQL 16")]
    backup["pgbackup<br/>dump quotidien"]
    runner["Gitea Runner"]
    jobs[["Conteneurs de jobs"]]

    client -- "HTTPS /gitea" --> traefik
    client -- "SSH :2222" --> gitea
    traefik -- "HTTP" --> gitea
    gitea --> pg
    backup --> pg
    runner -- "récupère les jobs" --> gitea
    runner -- "docker.sock" --> jobs
```

| Service | Conteneur | Image | Rôle |
|---|---|---|---|
| `postgres` | `prod_gitea_postgres` | `postgres:16-alpine` | Base de données |
| `gitea` | `prod_gitea` | `docker.gitea.com/gitea:28.4.0` | Forge Git (web + SSH) |
| `runner` | `prod_gitea_runner` | `docker.io/gitea/runner:6.0.1` | Exécution des workflows Gitea Actions |
| `pgbackup` | `prod_gitea_pgbackup` | `prodrigestivill/postgres-backup-local:16-alpine` | Dump PostgreSQL planifié |

| Réseau | Type | Membres |
|---|---|---|
| `proxy` | externe | Traefik, `gitea` |
| `gitea_app` | bridge | `gitea`, `runner`, `postgres` |
| `gitea_db` | **internal** | `gitea`, `postgres`, `pgbackup` |

<details>
<summary><b>Arborescence du projet</b></summary>

```text
.
├── compose.yml
├── .env.example            # modèle des variables (copier en .env)
├── deploy.sh               # déploiement ordonné et idempotent
├── import-github-repos.sh  # import en masse de dépôts GitHub
├── github-repos.txt        # liste des dépôts à importer
├── postgres/init/
│   └── 01-gitea.sh         # crée l'utilisateur et la base Gitea (1er démarrage)
├── runner/config.yaml      # configuration du runner (labels, cache…)
└── gitea/                  # monté sur /data dans le conteneur
    ├── git/repositories/   # dépôts (bare)
    ├── git/lfs/            # objets LFS
    ├── gitea/conf/app.ini  # configuration Gitea
    └── gitea/indexers/     # index de recherche (reconstructibles)
```

</details>

---

## ⚙️ Configuration

### Variables d'environnement (`.env`)

| Variable | Description |
|---|---|
| `POSTGRES_PASSWORD` | Mot de passe du super-utilisateur `postgres` |
| `GITEA_DB_NAME` | Nom de la base Gitea (ex. `gitea`) |
| `GITEA_DB_USER` | Utilisateur PostgreSQL de Gitea (ex. `gitea`) |
| `GITEA_DB_PASSWORD` | Mot de passe de cet utilisateur |
| `GITEA_DOMAIN` | Nom d'hôte ou IP du serveur |
| `GITEA_SSH_PORT` | Port SSH publié sur l'hôte (ex. `2222`) |
| `GITEA_SECRET_KEY` | Généré par `deploy.sh` s'il vaut `replace_with_generated_secret` |
| `GITEA_INTERNAL_TOKEN` | Généré par `deploy.sh` s'il vaut `replace_with_generated_token` |
| `RUNNER_REGISTRATION_TOKEN` | Jeton d'enregistrement du runner — voir [Gitea Actions](#-gitea-actions) |

### Création de la base

Le script `postgres/init/01-gitea.sh` crée l'utilisateur `GITEA_DB_USER` et la base `GITEA_DB_NAME` (UTF-8, propriété de cet utilisateur) à partir des valeurs de `.env`.

> [!NOTE]
> L'image PostgreSQL n'exécute ce script **qu'une seule fois**, à l'initialisation d'un volume de données vide. Modifier `.env` ensuite ne change ni l'utilisateur ni le mot de passe existants.

### `app.ini`

Le fichier se trouve dans `gitea/gitea/conf/app.ini` (`/data/gitea/conf/app.ini` dans le conteneur). Les paramètres de base de données et les secrets sont injectés par les variables `GITEA__…` du `compose.yml`.

```ini
[server]
DOMAIN               = <IP_SERVEUR>
ROOT_URL             = https://<IP_SERVEUR>/gitea/
PUBLIC_URL_DETECTION = legacy
PROTOCOL             = http
HTTP_PORT            = 3000
SSH_DOMAIN           = <IP_SERVEUR>
SSH_PORT             = 2222
START_SSH_SERVER     = false
LFS_START_SERVER     = true
OFFLINE_MODE         = true

[security]
INSTALL_LOCK                  = true
REVERSE_PROXY_LIMIT           = 1
REVERSE_PROXY_TRUSTED_PROXIES = *

[git.timeout]
DEFAULT = 3600
MIGRATE = 3600
MIRROR  = 3600
CLONE   = 3600
PULL    = 3600
GC      = 3600
```

> [!WARNING]
> `PUBLIC_URL_DETECTION = legacy` est **indispensable** avec un sous-chemin. Depuis Gitea 1.26, la valeur par défaut est `auto`, ce qui peut produire des liens sans le préfixe `/gitea/`.

### Limiter l'accès

À appliquer **une fois le compte administrateur créé**, puis `docker compose restart gitea` :

```ini
[service]
DISABLE_REGISTRATION = true
REQUIRE_SIGNIN_VIEW  = true

[openid]
ENABLE_OPENID_SIGNIN = false
ENABLE_OPENID_SIGNUP = false
```

> [!TIP]
> Vérification : en navigation privée, `https://<IP_SERVEUR>/gitea/explore/repos` doit rediriger vers la page de connexion.

### Traefik

Gitea n'expose pas son port HTTP sur l'hôte : tout le trafic web passe par Traefik, qui retire le préfixe `/gitea` avant de transmettre la requête.

```yaml
labels:
  - "traefik.enable=true"
  - "traefik.docker.network=proxy"
  - "traefik.http.routers.gitea.rule=PathPrefix(`/gitea`)"
  - "traefik.http.routers.gitea.entrypoints=websecure"
  - "traefik.http.routers.gitea.tls=true"
  - "traefik.http.middlewares.gitea-stripprefix.stripprefix.prefixes=/gitea"
  - "traefik.http.routers.gitea.middlewares=gitea-stripprefix"
  - "traefik.http.services.gitea.loadbalancer.server.port=3000"
```

Avec un certificat auto-signé, désactivez la vérification TLS **par dépôt** côté client (`git config http.sslVerify false`) ou utilisez SSH.

### Healthcheck

```yaml
healthcheck:
  test: ["CMD-SHELL", "wget -q -O /dev/null http://127.0.0.1:3000/api/healthz || exit 1"]
```

L'endpoint `/api/healthz` vérifie aussi la connexion à la base. Évitez `wget --spider` sur `/` : la connexion est coupée avant la fin du rendu et Gitea journalise une erreur à chaque contrôle.

---

## 🤖 Gitea Actions

Le runner récupère les jobs auprès de Gitea et lance chacun d'eux dans un conteneur Docker, via le socket Docker de l'hôte.

> [!NOTE]
> Le projet `gitea/act_runner` a été renommé **`gitea/runner`** : image `docker.io/gitea/runner`, binaire `gitea-runner`, versions 6.x. Les versions 6.x exigent Gitea 1.26.2 ou plus récent.

**1. Définir les labels dans `runner/config.yaml`**

Quand `config.yaml` définit des labels, la variable `GITEA_RUNNER_LABELS` est ignorée : configurez-les ici.

```yaml
runner:
  envs: {}
  labels:
    - "debian-trixie:docker://node:24-trixie"
    - "ubuntu-latest:docker://node:24-trixie"

container:
  force_pull: false   # réutilise l'image locale au lieu de la retélécharger à chaque job
```

| Partie | Rôle |
|---|---|
| `debian-trixie` / `ubuntu-latest` | Nom du label, à mettre dans `runs-on:` |
| `docker://node:24-trixie` | Image du job — Node.js et Git requis par la plupart des actions |

Le label `ubuntu-latest` permet aux workflows écrits pour GitHub de fonctionner sans modification.

**2. Obtenir un jeton d'enregistrement**

```bash
docker exec -u git prod_gitea gitea actions generate-runner-token
```

Ou dans l'interface : **Administration du site → Actions → Runners → Créer un nouveau runner**. Placez le jeton dans `RUNNER_REGISTRATION_TOKEN` (`.env`).

**3. Démarrer et vérifier**

```bash
docker compose up -d --force-recreate runner
docker logs -f prod_gitea_runner
# … Runner registered successfully.
# … with labels: [debian-trixie ubuntu-latest], declare successfully
```

<details>
<summary><b>Workflow de test</b></summary>

`.gitea/workflows/test.yml` :

```yaml
name: test-runner
on: [push]
jobs:
  test:
    runs-on: debian-trixie
    steps:
      - run: |
          cat /etc/os-release | head -2
          uname -m
```

Après un push, le run doit apparaître en vert dans l'onglet **Actions** du dépôt.

</details>

---

## 💾 Sauvegarde & restauration

### Sauvegarde automatique

Le service `pgbackup` effectue un dump quotidien de la base dans le volume `gitea_postgres_backup`.

```bash
docker exec prod_gitea_pgbackup ls -lh /backups/last/ /backups/daily/
```

> [!WARNING]
> Ce dump ne contient **que la base de données**. Les dépôts (`gitea/git/repositories`) doivent être sauvegardés séparément, idéalement sur un autre disque.

### Sauvegarde manuelle complète

```bash
BK=~/backup-gitea-$(date +%Y%m%d) && mkdir -p "$BK"
docker compose stop runner gitea

# Base de données
docker exec prod_gitea_postgres pg_dump -U postgres -Fc gitea > "$BK/gitea.dump"

# Données — sans compression (les objets Git sont déjà compressés),
# sans les index ni le cache d'archives (reconstruits automatiquement)
sudo tar cf "$BK/gitea-data.tar" \
  --exclude=./gitea/gitea/indexers \
  --exclude=./gitea/gitea/repo-archive \
  ./gitea

cp compose.yml .env runner/config.yaml "$BK/"
docker compose up -d gitea runner
```

<details>
<summary><b>Restauration</b></summary>

```bash
docker compose stop runner gitea

# Base (dump manuel au format -Fc)
docker exec -i prod_gitea_postgres \
  pg_restore -U postgres -d gitea --clean --if-exists < "$BK/gitea.dump"

# Données
sudo tar xf "$BK/gitea-data.tar" -C .

docker compose up -d gitea runner
```

Depuis un dump `pgbackup` (SQL compressé) :

```bash
docker exec prod_gitea_pgbackup cat /backups/daily/<fichier>.sql.gz \
  | gunzip | docker exec -i prod_gitea_postgres psql -U postgres -d gitea
```

</details>

---

## ⬆️ Mise à jour

> [!CAUTION]
> Gitea **ne permet pas de revenir à une version antérieure** une fois la base migrée. Faites toujours une sauvegarde complète avant de changer de version.

| Étape | Action |
|---|---|
| 1 | Lire les sections **BREAKING** des [notes de version](https://github.com/go-gitea/gitea/releases) entre votre version et la version cible |
| 2 | Faire une [sauvegarde manuelle complète](#sauvegarde-manuelle-complète) |
| 3 | Pour un grand saut, passer par la **dernière version de chaque branche intermédiaire** |
| 4 | Changer l'image, puis redémarrer |
| 5 | Vérifier, puis mettre à jour le runner |

```bash
sed -i 's|docker.gitea.com/gitea:<ANCIENNE>|docker.gitea.com/gitea:<NOUVELLE>|' compose.yml
docker compose pull gitea && docker compose up -d gitea
docker logs -f prod_gitea   # migrations puis "Starting new Web server"
```

**Après chaque étape**, vérifiez :

- [ ] `docker ps` affiche `prod_gitea` en `(healthy)`
- [ ] `docker logs prod_gitea 2>&1 | grep -E "\[(W|E|F)\]"` ne montre rien de bloquant
- [ ] L'interface s'affiche, avec la nouvelle version dans le pied de page
- [ ] Les liens commencent bien par `https://<IP_SERVEUR>/gitea/`
- [ ] Un clone SSH fonctionne
- [ ] Un workflow Actions passe

> [!NOTE]
> Après une mise à jour majeure, Gitea peut reconstruire ses index de recherche (`Found older bleve index … rebuild`). La recherche de code reste incomplète tant que la reconstruction n'est pas terminée.

---

## 🩺 Dépannage

| Symptôme | Cause | Solution |
|---|---|---|
| Runner : `read /config.yaml: is a directory` | Docker a créé un dossier à la place du fichier | Voir ci-dessous |
| Runner : `runner registration token not found` | Jeton invalide ou réinitialisé | Générer un nouveau jeton, mettre à jour `.env`, `--force-recreate` |
| Runner : `Labels from command will be ignored` | `config.yaml` définit déjà des labels | Modifier `runner.labels` dans `config.yaml` |
| Runner : `fetching a task timed out after 5s` | Gitea lent à répondre (réindexation, charge) | Ignorer si ponctuel, sinon `fetch_timeout: 10s` |
| Gitea : `Render failed … connection reset by peer` toutes les 15 s | Healthcheck `wget --spider` sur `/` | Utiliser `/api/healthz` |
| Liens sans `/gitea/` | `PUBLIC_URL_DETECTION` à `auto` | `PUBLIC_URL_DETECTION = legacy` |
| `Permission denied` avec `sudo cmd > fichier` | La redirection n'est pas exécutée en root | `cmd \| sudo tee fichier > /dev/null` |
| Dépôts sur le disque mais absents de l'interface | Dépôts non adoptés | **Administration du site → Dépôts → Dépôts non adoptés** |

<details>
<summary><b>Réparer <code>runner/config.yaml</code> transformé en dossier</b></summary>

```bash
docker compose stop runner
sudo rmdir runner/config.yaml
docker run --rm --entrypoint gitea-runner docker.io/gitea/runner:6.0.1 \
  config generate | sudo tee runner/config.yaml > /dev/null
docker compose up -d --force-recreate runner
```

`--force-recreate` est nécessaire : l'ancien conteneur conserve un montage de type dossier.

</details>

---

## 🔐 Sécurité

- **Ne committez jamais** `.env`, `gitea/gitea/conf/app.ini` ni `gitea/gitea/jwt/` : ils contiennent `SECRET_KEY`, `INTERNAL_TOKEN`, `JWT_SECRET` et les mots de passe. Ils sont exclus par le `.gitignore`.
- Les jetons du runner et les jetons d'accès personnels donnent accès à l'instance : ne les partagez pas.
- `postgres` et `pgbackup` sont sur un réseau `internal` sans accès sortant.
- Le `compose.yml` publie le port PostgreSQL sur l'hôte : retirez la section `ports` du service `postgres` si vous n'en avez pas besoin, ou limitez-le à votre réseau local avec un pare-feu.
- Les limites `mem_limit` et `cpus` protègent l'hôte si un service s'emballe.

---

## 📚 Références

- [Documentation Gitea](https://docs.gitea.com/)
- [Configuration `app.ini` (cheat sheet)](https://docs.gitea.com/administration/config-cheat-sheet)
- [Gitea derrière un reverse proxy](https://docs.gitea.com/administration/reverse-proxies)
- [Gitea Actions](https://docs.gitea.com/usage/actions/overview)
- [Notes de version de Gitea](https://github.com/go-gitea/gitea/releases) · [Notes de version de Gitea Runner](https://gitea.com/gitea/runner/releases)
- [postgres-backup-local](https://github.com/prodrigestivill/docker-postgres-backup-local)

<div align="center">
<sub>Projet communautaire, non affilié à Gitea. Gitea est une marque de ses détenteurs respectifs.</sub>
</div>
