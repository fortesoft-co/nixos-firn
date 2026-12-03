# The firn-users command. FIRN_USERS_RUN runs users-cli.py inside Authentik;
# its lines for the person at the terminal start with "FIRN ".
set -euo pipefail

usage() {
  cat >&2 <<'EOF'
usage: firn-users list             people: who owns them, and whether they're active
       firn-users show <user>      print someone as a services.firn.authentik.users entry
       firn-users show-group <group>  print a group as a services.firn.authentik.groups entry
       firn-users unlock <user>    undo a deactivation, whoever did it
EOF
  exit 2
}

action=${1:-}
case "$action" in
  list) [ $# -eq 1 ] || usage ;;
  show | show-group | unlock) [ $# -eq 2 ] || usage ;;
  *) usage ;;
esac
[ "$(id -u)" -eq 0 ] || { echo "run as root" >&2; exit 1; }

FIRN_ACTION="$action" FIRN_USER="${2:-}" "$FIRN_USERS_RUN" 2>/dev/null | sed -n 's/^FIRN //p'
