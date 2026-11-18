#!/usr/bin/env bash
# Offload chat — carry out ONE request in a separate headless Claude Code process that
# authenticates with the offload token instead of the account of the session that called it.
# The request is read from stdin; a later call from the same session continues the conversation.
#
#   chat.sh [--model fable] [--effort high] [--new | --fork] [--allow RULE] <<'EOF'
#   <the request>
#   EOF
#   chat.sh --check [--model M] [--effort E]   # token file present, token accepted, model usable
#   chat.sh --status                           # the conversation this session would continue
#   chat.sh --end                              # forget it; the next request starts a new one
#
# This file only settles WHO the child is (identity.sh, shared with run.sh) and refuses to nest.
# Everything else — conversation state, the child's event stream, the summary — is chat.py.
set -euo pipefail

# One brace group, so bash has read the whole script before it runs any of it.
{
HERE="$(dirname "$(readlink -f "${BASH_SOURCE[0]}")")"

case "${1:-}" in
  -h | --help) sed -n '2,10p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
esac

# The worker inherits this variable. A worker that offloads again spends the same account twice
# and returns nothing the first one could not.
if [ -n "${CLAUDE_OFFLOAD_CHILD:-}" ]; then
  echo "offload: this process is itself an offloaded worker — do the work here, do not offload again" >&2
  exit 2
fi

command -v claude >/dev/null || { echo "offload: claude CLI not on PATH" >&2; exit 1; }
command -v python3 >/dev/null || { echo "offload: python3 not on PATH" >&2; exit 1; }

. "$HERE/identity.sh"
offload_identity

exec python3 -I "$HERE/chat.py" --envfile "$ENVFILE" "$@"
}
