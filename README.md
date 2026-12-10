# Self-hosted stack: Caddy + Vaultwarden + Uptime Kuma + restic backups

A small Docker Compose setup for one Linux server:

- **Vaultwarden**, a lightweight Bitwarden-compatible password manager
- **Uptime Kuma**, uptime monitoring with alerts
- **Caddy** in front of both, with automatic HTTPS from Let's Encrypt
- **restic** for encrypted, deduplicated backups, with a daily systemd timer

Only Caddy publishes ports. The apps live on an internal Docker network and can't be reached directly.

```
Internet ──443──> Caddy ──┬──> vaultwarden:80      vault.example.com
                          └──> uptime-kuma:3001    status.example.com

./data ──(backup.sh, daily)──> restic repository (local disk, SFTP, S3, B2...)
```

## How it was tested

The whole stack was run on a Debian 13 server (Docker 29, Compose 5.8) with these checks:

| Check | Result |
|---|---|
| HTTP redirects to HTTPS | 308 to `https://` |
| Security headers | HSTS and `nosniff` present, `Server` and `Via` removed |
| Vaultwarden signups | refused ("Registration not allowed") |
| Admin panel `/admin` | 401 with a wrong token, 200 with the right one (argon2 hash) |
| Two backups in a row | second one added only 3 KiB (deduplication works) |
| Apps after a backup | running again |
| Restore after deleting `./data` | same SHA-256 for the database and keys, all services back up |
| `restic check` | no errors |
| Memory use (idle) | Caddy ~24 MB, Vaultwarden ~15 MB, Uptime Kuma ~150 MB |

## Requirements

- A Linux server (tested on Debian 13; Ubuntu 22.04+ works the same) with Docker Engine and the Compose plugin
- Two DNS records (A/AAAA) pointing to the server, for example `vault.example.com` and `status.example.com`
- Ports **80** and **443** (TCP, plus 443/UDP for HTTP/3) open in the firewall. Port 80 is needed for the Let's Encrypt challenge and the redirect.

With UFW:

```bash
sudo ufw allow 80/tcp
sudo ufw allow 443/tcp
sudo ufw allow 443/udp
```

## Deploy

```bash
sudo git clone https://github.com/grymm-sys/selfhosted-stack.git /opt/selfhosted-stack
sudo chown -R "$USER": /opt/selfhosted-stack
cd /opt/selfhosted-stack

cp .env.example .env
chmod 600 .env
nano .env        # domains, email, restic repository and password
```

Create the Vaultwarden admin token. The command asks for a password twice and prints an argon2 hash:

```bash
docker run --rm -it vaultwarden/server:1.37.5 /vaultwarden hash
```

Paste the hash in `.env` **inside single quotes**, so Docker Compose doesn't try to expand the `$` signs:

```
VW_ADMIN_TOKEN='$argon2id$v=19$m=65540,t=3,p=4$...'
```

Start everything:

```bash
docker compose up -d
docker compose logs -f caddy     # wait for "certificate obtained successfully"
```

### First login

1. **Uptime Kuma:** open `https://status.example.com` right away and create the admin account. Until you do, anyone who opens the page first can create it.
2. **Vaultwarden:** signups are closed by default. Either set `VW_SIGNUPS_ALLOWED=true`, run `docker compose up -d`, create your account and set it back to `false`, or invite users from the admin panel at `https://vault.example.com/admin` (inviting by email needs SMTP settings, see the [Vaultwarden wiki](https://github.com/dani-garcia/vaultwarden/wiki)).

### Testing without a domain

Set these in `.env` to try the stack on a LAN or a VM without exposing anything:

```
CADDY_TLS="tls internal"
BIND_ADDR=127.0.0.1
VAULT_DOMAIN=vault.example.test
KUMA_DOMAIN=status.example.test
```

Then test with `curl -k --resolve vault.example.test:443:127.0.0.1 https://vault.example.test/alive`.

## Backups

`backup.sh` runs restic inside a container, so you don't have to install it on the host. It:

1. stops Vaultwarden and Uptime Kuma for a few seconds, so their SQLite databases are copied in a consistent state
2. backs up `./data` (app data and Caddy certificates)
3. starts the apps again, even if the backup failed
4. keeps 7 daily, 4 weekly and 6 monthly snapshots and prunes the rest

The repository is created on the first run. `RESTIC_REPOSITORY` can be a local path or any backend restic supports (`sftp:`, `s3:`, `b2:`, ...). Put the provider credentials in `.env` too; the script only passes `RESTIC_*`, `AWS_*`, `B2_*`, `AZURE_*`, `GOOGLE_*` and `OS_*` variables to restic.

> Keep a copy of `RESTIC_PASSWORD` somewhere outside this server. Without it the backups can't be decrypted.

```bash
./backup.sh              # back up now
./backup.sh snapshots    # list snapshots
./backup.sh check        # verify the repository
```

A backup on the same disk doesn't protect you if the disk dies. Use a second machine or cloud storage for the real thing.

### Run it every day

```bash
sudo cp systemd/selfhosted-backup.* /etc/systemd/system/
# edit ExecStart in the .service file if you cloned somewhere other than /opt/selfhosted-stack
sudo systemctl daemon-reload
sudo systemctl enable --now selfhosted-backup.timer
systemctl list-timers selfhosted-backup.timer
journalctl -u selfhosted-backup.service     # logs of the last runs
```

The timer runs at 03:30 (plus up to 15 minutes of random delay). With `Persistent=true`, a run missed while the server was off happens at the next boot.

## Restore

```bash
cd /opt/selfhosted-stack
docker compose down
sudo mv data data.old                        # keep the broken copy until you're sure
./backup.sh snapshots                        # pick a snapshot, or use "latest"
./backup.sh restic restore latest --target /
docker compose up -d
```

The snapshot stores the path `/data`, which is mounted at `./data` inside the restic container, so `--target /` puts the files back where they were. Once everything works, delete the old copy with `sudo rm -rf data.old`.

## Updates

The images are pinned to exact versions on purpose. To update, read the release notes, change the tag in `compose.yml`, back up, then:

```bash
./backup.sh
docker compose pull
docker compose up -d
docker image prune -f
```

## Files

| File | What it is |
|---|---|
| `compose.yml` | The three services and the internal network |
| `Caddyfile` | HTTPS, security headers and reverse proxy rules |
| `.env.example` | All settings, with comments. Copy it to `.env` |
| `backup.sh` | Backup, retention, snapshots, check and restore helper |
| `systemd/` | Daily backup timer |

`.env` and `data/` are in `.gitignore`. Don't commit them.

## License

MIT
