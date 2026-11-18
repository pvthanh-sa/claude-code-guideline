# shellcheck shell=bash
# Offload identity — sourced by run.sh and chat.sh, never executed.
#
#   . identity.sh && offload_identity
#
# Makes the token in the offload env file the only credential a child Claude Code process can use:
# exports CLAUDE_CODE_OAUTH_TOKEN, sets ENVFILE, and removes every variable that outranks the token
# in Claude Code's authentication order. Exits 1, naming the fix, when the file is missing, empty
# or still a placeholder. The token is never printed.
#
# One copy on purpose. The runners must agree on which credential a child may use: a scrub list
# that differs between them is a child running, silently, on the caller's own credential.
offload_identity() {
  ENVFILE="${CLAUDE_OFFLOAD_ENVFILE:-$HOME/.claude-review.env}"
  local tok mode v

  _offload_refuse() {
    echo "offload: refusing to run: $1" >&2
    echo "  the token belongs in $ENVFILE as: CLAUDE_CODE_OAUTH_TOKEN=..." >&2
    echo "  chmod 600, and outside every repository. Create one with: claude setup-token" >&2
    echo "  (run setup-token signed in as the account the work should be billed to)" >&2
    exit 1
  }

  if [ ! -e "$ENVFILE" ]; then
    # A template, so the fix is "paste one value" rather than "remember the file name and mode".
    ( umask 077 && printf 'CLAUDE_CODE_OAUTH_TOKEN=PASTE_TOKEN_HERE\n' > "$ENVFILE" ) 2>/dev/null \
      || _offload_refuse "$ENVFILE does not exist and could not be created"
    _offload_refuse "$ENVFILE did not exist — a template was created (mode 600); replace the placeholder in it"
  fi
  [ -f "$ENVFILE" ] && [ -r "$ENVFILE" ] || _offload_refuse "$ENVFILE is not a readable file"

  mode="$(stat -c '%a' "$ENVFILE")"
  case "$mode" in
    600 | 400) ;;
    *) echo "offload: warning: $ENVFILE is mode $mode — should be 600" >&2 ;;
  esac

  tok="$(sed -n 's/^\(export[[:space:]]\{1,\}\)\{0,1\}CLAUDE_CODE_OAUTH_TOKEN=//p' "$ENVFILE" \
    | tail -n 1 | tr -d '"'"'"'[:space:]')"
  case "$tok" in
    "")      _offload_refuse "$ENVFILE has no CLAUDE_CODE_OAUTH_TOKEN= value" ;;
    PASTE_*) _offload_refuse "$ENVFILE still holds the placeholder" ;;
  esac

  # These outrank CLAUDE_CODE_OAUTH_TOKEN. If the calling shell carries one, the child would run on
  # THAT credential, so they are removed. `--bare` is never used by a runner: bare mode does not
  # read the OAuth token at all.
  for v in ANTHROPIC_API_KEY ANTHROPIC_AUTH_TOKEN ANTHROPIC_PROFILE \
           CLAUDE_CODE_USE_BEDROCK CLAUDE_CODE_USE_VERTEX CLAUDE_CODE_USE_FOUNDRY; do
    unset "$v" 2>/dev/null || true
  done
  export CLAUDE_CODE_OAUTH_TOKEN="$tok"
}
