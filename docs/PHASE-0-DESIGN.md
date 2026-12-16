# FormFlow: Phase 0 Design Worksheet

Prepared by Kelvin. Project: Dockerized 3-Tier App with Full CI/CD (continuous integration and continuous delivery).

**Status column key used below:** *Built* means it exists in the repository today. *Planned* means it is part of the design and will be built in the build tasks. Nothing marked *Planned* is claimed as working.

## The problem this design answers

FormFlow must ship changes often, right up to the investor demo. A previous contractor deployed by logging in and copying files by hand, so nobody could say which version was running. The founder also will not pay for a second full staging environment. That gives four requirements that pull against each other:

| Requirement | Pull |
|---|---|
| Ship often | Pushes toward speed |
| Know the exact running version with certainty | Pushes toward traceability |
| Fast, reliable way back to the last good version | Pushes toward keeping old versions available |
| No second paid staging environment | Removes the usual safety net |

The design below resolves this by making every deployment a **named, immutable version** and by making going back to an old version a single, rehearsed command.

---

## 2.1 Tier boundaries

### What belongs in each container

| Tier | Container | Belongs inside | Does NOT belong inside | Port | Reachable from the internet? |
|---|---|---|---|---|---|
| Frontend | `react-frontend` | The built React files (static HTML, JavaScript, CSS) served by Nginx. Nginx also forwards any request starting with `/api/` to the backend. | Business logic, database credentials, any secret | 80 | **Yes, the only one** |
| Backend | `flask-backend` | The Flask application: the rules for adding, listing and deleting to-do items, and the database connection code | Static web files, the database itself | 5000 | No, only reachable by other containers |
| Database | `postgres-db` | PostgreSQL 17 and its data directory, kept on a named volume (`postgres_data`) | Application code | 5432 | No, only reachable by the backend |

### Diagram

```
 Internet (browser)
        |
        |  port 80 only  (the single published port)
        v
+-------------------------------+
|  react-frontend  (Nginx)      |   serves the web page
|  forwards /api/* ----------+  |
+----------------------------|--+
                             |   private Docker network (no outside access)
                             v
                  +---------------------+
                  |  flask-backend      |   port 5000, unpublished
                  +---------------------+
                             |
                             v
                  +---------------------+
                  |  postgres-db        |   port 5432, unpublished
                  |  volume: postgres_data
                  +---------------------+
```

### Why each tier is its own container instead of combined

I reached this by starting from the brief's requirement (go back quickly to a known-good version) and asking: *what is the smallest thing I would want to roll back?* The answer decides the container boundary. Anything that changes at a different speed or carries a different risk gets its own container.

1. **Independent rollback.** A bad change in the Flask code should be undone without touching the web page or the data. If the tiers shared one container, one bad line would force a rollback of everything.
2. **Different rates of change.** The frontend and backend change many times a week. The database software changes rarely. Separate containers mean a frequent deploy does not restart the database.
3. **Different lifetimes.** The frontend and backend are disposable: delete the container, recreate it from the image, nothing is lost. The database holds the only irreplaceable thing, the customers' data. It sits on a volume that survives container replacement, so replacing the application containers never touches the data.
4. **Smallest exposure.** Only the frontend is published. The backend and database have no route from the internet at all. If the tiers were combined, publishing the web page would publish the database with it.
5. **Smaller images.** The frontend image carries Nginx and static files, with no Python. The backend image carries Python, with no Node.

**Trade-off I accept:** running the database in a container on the same virtual machine is cheaper than a managed database service, which fits the founder's budget. The cost is that backups and failover are my job. See the reflection in the incident report.

---

## 2.2 Versioning and tagging strategy

### How images are tagged

Every image is named `<dockerhub-user>/formflow-<tier>:<tag>`.

| Tag type | Example | When it is created | Purpose |
|---|---|---|---|
| **Commit tag** (short Git commit identifier) | `formflow-backend:a1b2c3d` | Automatically, on every push to `main` | Ties a running image to the exact code that built it. `git show a1b2c3d` displays that code. |
| **Release tag** (semantic version) | `formflow-backend:v1.0.0` | Manually, when I mark a version as demo-ready | A human-readable name for the versions worth remembering |

Rules, with the reason for each:

- **The tag `latest` is never pushed and never deployed.** `latest` is a label that moves. Two people asking "which version is `latest`?" on different days get different answers, so it cannot answer the brief's question. It is also unsafe for rollback, because "go back to latest" means nothing.
- **A tag is never overwritten.** Once `a1b2c3d` is pushed it always means the same image. A version name that can change meaning is no longer a version.
- **Old tags are never deleted from Docker Hub.** Rollback works by pulling an old image that already exists. Deleting it would delete the way back.
- **The commit tag is the primary identity.** Compose uses `${TAG}` (the deployed commit tag), so a deploy is "set `TAG`, pull, restart".

### How anyone can tell which version is live (with certainty)

Three independent checks, so one failing does not leave the team guessing:

| # | Check | Command or action | Status |
|---|---|---|---|
| 1 | What the containers are actually running | On the virtual machine: `docker ps --format 'table {{.Names}}\t{{.Image}}'`. The image column shows the full name including the tag. | Built (needs no code) |
| 2 | What the application says about itself | The address `/api/version` returns the commit tag that was baked into the image when it was built (`/api/health` returns it too, together with whether the database answers) | Built (tested with a test database; to be confirmed inside the containers) |
| 3 | The deployment history | A file `deploy.log` on the virtual machine. The pipeline adds one line per deploy: time, tag, who triggered it. The newest line is the live version, the line above it is the rollback target. | Planned |

Check 1 reads the running system, so it cannot be out of date. Checks 2 and 3 make it answerable without logging in.

### Deployment flow (what the pipeline does on every push to `main`)

1. Check out the code.
2. Work out the tag: the first 7 characters of the commit identifier.
3. Build the frontend and backend images with that tag.
4. **Test on the pipeline's temporary machine:** start all three containers there and check that the application answers. This is the substitute for the staging environment the founder will not pay for. It costs nothing because the machine is discarded afterwards.
5. Log in to Docker Hub with the access token and push both images with the tag.
6. Connect to the virtual machine over SSH, set `TAG` to the new tag, run `docker compose pull` then `docker compose up -d`.
7. Check that `/api/health` answers `200` on port 80. That one request travels through Nginx, the backend and the database, so a pass proves all three tiers work together. If it fails, the pipeline fails and the previous version is restored (see rollback).
8. Only after step 7 succeeds, add the line to `deploy.log`.

Step 8 happens last on purpose: a version appears in the log only if it passed the check, so the log lists only versions that worked.

### Rollback procedure, step by step

**When to roll back:** the post-deploy check fails, or someone reports the live site is broken. The rule is **roll back first, investigate after**, because the founder's priority is a working demo.

| Step | Action | Why |
|---|---|---|
| 1 | Run `tail -n 3 deploy.log` on the virtual machine. The line above the newest is the last known-good tag. | Only versions that passed the check are in the log, so that tag is trustworthy. |
| 2 | Set `TAG=<that tag>` in the Compose environment file on the virtual machine. | Compose reads the version from `TAG`, so changing one value selects the whole version. |
| 3 | Run `docker compose pull`. | The old images still exist on Docker Hub because tags are never deleted. |
| 4 | Run `docker compose up -d`. | Compose replaces only the containers whose image changed. The database container and its volume are left alone. |
| 5 | Verify with `docker ps --format 'table {{.Names}}\t{{.Image}}'` and a request to port 80. | Confirms both which version runs and that it works. |
| 6 | Add a line to `deploy.log` marking the rollback. | Keeps the history truthful. |

A GitHub Actions workflow with a manual trigger and one input (the tag) will run steps 2 to 6, so rollback is one click rather than typing on a server at the worst moment. *Status: Planned.*

**Limit of this rollback:** it restores *code*, not *data*. Data added while the bad version ran stays in the database. Because of that, database changes must be additive (new tables or columns, never removing or renaming), so an older version can still read a newer database. The current application has one table (`todos`) and creates it only when it does not exist, so this holds today.

### How the design copes without a second staging environment

- Step 4 above tests every change on a free, temporary machine before it reaches production.
- Rollback is rehearsed, fast, and needs no rebuild.
- **What this does not cover:** the temporary machine has no production data and a different size, so a failure that only appears with real data or load can still reach production. Rollback is the safety net for that case.

---

## 2.3 Secrets handling plan

### Every secret the application and pipeline need

| Secret | Used by | Where it lives | Why there |
|---|---|---|---|
| **Database password** | Backend (to connect) and database (to set its password) | A file named `.env` on the machine that runs the containers, readable only by its owner (permissions 600). Compose reads it and passes it to the containers as environment variables at start. | Kept out of the image and out of Git. Each machine has its own `.env`. |
| **Docker Hub access token** | The pipeline, to push images | GitHub Actions encrypted secret `DOCKERHUB_TOKEN` | A token can be revoked on its own, unlike the account password, which is never used here. |
| **Docker Hub username** | The pipeline and the image names | GitHub Actions secret `DOCKERHUB_USER` | Not sensitive, stored beside the token so the pair stay together. |
| **Virtual machine SSH private key** | The pipeline, to connect and deploy | GitHub Actions encrypted secret `VM_SSH_KEY`. The matching *public* key is stored on the virtual machine. | The private half never leaves GitHub's secret store. A leaked public key is harmless. |
| **Virtual machine address and login name** | The pipeline | GitHub Actions secrets `VM_HOST`, `VM_USER` | Keeps the address out of the public repository. |

**Not secret, so allowed in the repository:** the database name and database user name, and the file `.env.example`, which lists variable *names* with placeholder values (`change-me`) so a new person knows what to create.

### Explicit statement

**No secret is hardcoded in a Dockerfile, and none is committed to the repository.** Specifically:

- The Dockerfiles contain no password, token or key. Secrets reach containers only at start time, through environment variables.
- **No secret is passed with a Dockerfile `ARG` or `ENV` instruction.** Those values are stored in the image's layers and can be read by anyone who pulls the image.
- Each tier has a `.dockerignore` file that excludes `.env`, so even a stray secrets file in a project folder cannot be copied into an image by `COPY . .`.
- `.env` is listed in `.gitignore` (verified with `git check-ignore -v .env`). Compose is written to refuse to start if the database password is missing (`${DB_PASSWORD:?...}`), so a missing secret fails loudly rather than silently using a default.
- The backend code reads the password with `os.environ['DB_PASSWORD']`, which stops with an error if it is missing, instead of falling back to a built-in default.
- The application no longer prints the database address (which contained the password) to its logs.

### A past mistake:

The repository I started from had a committed `backend/.env` containing the password `secret_pass`, and printed the full database address to the logs. That file was removed from tracking, but **it remains in the repository's Git history, which is public.** That password is treated as compromised and is never reused. Every password in this project is freshly generated (`openssl rand -hex 24`).

### Limit of this plan

This protects against secrets leaking through the repository, the images or the pipeline logs. It does **not** protect against someone who already has a shell on the virtual machine, because they can read `.env`. A stronger design would fetch the password from a secrets service (Azure Key Vault) at start time using the virtual machine's own identity. *Status: optional upgrade, not part of the baseline build.*

---

## Build divergences

- **The frontend container waits until the backend reports healthy** (Compose `depends_on` with `condition: service_healthy`), and the backend waits for the database. Reason: Nginx looks up the name `backend` when it starts and stops with "host not found" if the backend is not ready, which happened during the first run.
- **Both containers' base images are pinned to exact versions** (`node:22-slim`, `nginx:1.27-alpine`, `python:3.13.3-alpine`). Reason: an unpinned tag such as `node:slim` can change between two builds of the same commit, which would break the promise that a tag always means the same thing.
- **The backend runs as a non-root user.** Reason: if the application were compromised, the attacker would not be the administrator of the container.

Any further difference between this worksheet and the build will be added here with a one-line reason.
