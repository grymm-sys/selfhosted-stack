#!/usr/bin/env bash
# Back up ./data with restic. The apps are stopped for a few seconds so their
# SQLite databases are copied in a consistent state.
#
#   ./backup.sh            run a backup and apply the retention policy
#   ./backup.sh snapshots  list snapshots
#   ./backup.sh check      verify the repository
#   ./backup.sh restic ... run any restic command (e.g. restore)
set -euo pipefail
cd "$(dirname "$(readlink -f "$0")")"

[[ -f .env ]] || { echo "Missing .env (copy .env.example)" >&2; exit 1; }
# Read only the restic/provider variables from .env (it's written for Docker Compose, not for bash).
ENV_VARS='^(RESTIC_|AWS_|B2_|AZURE_|GOOGLE_|OS_)'
while IFS='=' read -r key value; do
  [[ $key =~ $ENV_VARS ]] || continue
  value=${value%$'\r'}; value=${value#[\"\']}; value=${value%[\"\']}
  export "$key=$value"
done < .env
: "${RESTIC_REPOSITORY:?set RESTIC_REPOSITORY in .env}" "${RESTIC_PASSWORD:?set RESTIC_PASSWORD in .env}"

RESTIC_IMAGE=restic/restic:0.20.0
restic() {
  local mounts=(-v "$PWD/data:/data")
  # A local repository has to be mounted into the container at the same path.
  if [[ $RESTIC_REPOSITORY == /* ]]; then
    mkdir -p "$RESTIC_REPOSITORY"
    mounts+=(-v "$RESTIC_REPOSITORY:$RESTIC_REPOSITORY")
  fi
  # Pass only restic and storage-provider variables (not the rest of .env).
  local envs=()
  for v in $(compgen -e | grep -E "$ENV_VARS"); do envs+=(-e "$v"); done
  docker run --rm -i --hostname "$(hostname)" "${envs[@]}" "${mounts[@]}" "$RESTIC_IMAGE" "$@"
}

case "${1:-backup}" in
  snapshots) restic snapshots; exit ;;
  check)     restic check; exit ;;
  restic)    shift; restic "$@"; exit ;;
  backup)    ;;
  *) echo "Unknown command: $1" >&2; exit 1 ;;
esac

restic cat config >/dev/null 2>&1 || restic init

# Always start the apps again, even if the backup fails.
trap 'docker compose start vaultwarden uptime-kuma >/dev/null' EXIT
docker compose stop vaultwarden uptime-kuma >/dev/null
restic backup /data --tag selfhosted
docker compose start vaultwarden uptime-kuma >/dev/null
trap - EXIT

restic forget --prune --keep-daily 7 --keep-weekly 4 --keep-monthly 6
echo "Backup finished: $(date -Is)"
