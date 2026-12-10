#!/usr/bin/env bash
# Applies protect-main.ruleset.json to the repository's default branch: the
# branch cannot be deleted or force-pushed, changes arrive by pull request, and
# the CI checks must pass before merge. Re-running updates the existing
# ruleset instead of stacking a second one.
#
# Needs a token with admin rights on the repository, i.e. `gh auth login` as an
# owner. Usage:
#   .github/scripts/protect-main.sh [--check | --dry-run] [--repo owner/name]

set -euo pipefail

SCRIPT_NAME="$(basename "$0")"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
RULESET_FILE="$SCRIPT_DIR/protect-main.ruleset.json"
RULESET_NAME="protect-main"
REQUIRED_RULES=(deletion non_fast_forward pull_request required_status_checks)
REQUIRED_CHECKS=(lint smoke)
REPO=""
MODE="apply"

log() { printf '[%s] %s\n' "$SCRIPT_NAME" "$*"; }

die() { printf '[%s] ERROR: %s\n' "$SCRIPT_NAME" "$*" >&2; exit 1; }

usage() {
  cat <<EOF
Usage: ./$SCRIPT_NAME [options]

Applies the '$RULESET_NAME' branch ruleset to the default branch:
  - no branch deletion
  - no force pushes
  - pull request required to merge
  - the '${REQUIRED_CHECKS[*]}' status checks must pass

Options:
  --check           Report whether the protection is in place; change nothing
  --dry-run         Print the ruleset payload that would be sent; change nothing
  --repo <owner/name>  Repository to protect (default: the current directory's repo)
  -h, --help        Show this help
EOF
}

parse_args() {
  while [ $# -gt 0 ]; do
    case "$1" in
      --check)
        MODE="check"
        shift
        ;;
      --dry-run)
        MODE="dry-run"
        shift
        ;;
      --repo)
        [ $# -ge 2 ] || die "--repo needs owner/name"
        REPO="$2"
        shift 2
        ;;
      -h|--help)
        usage
        exit 0
        ;;
      *)
        usage >&2
        die "unknown option: $1"
        ;;
    esac
  done
}

require_tools() {
  command -v gh >/dev/null 2>&1 || die "gh not found; install the GitHub CLI"
  command -v jq >/dev/null 2>&1 || die "jq not found"
  gh auth status >/dev/null 2>&1 || die "gh is not authenticated; run 'gh auth login'"
  [ -r "$RULESET_FILE" ] || die "ruleset file not found: $RULESET_FILE"
  jq -e . "$RULESET_FILE" >/dev/null 2>&1 || die "ruleset file is not valid JSON: $RULESET_FILE"
}

resolve_repo() {
  if [ -z "$REPO" ]; then
    REPO="$(gh repo view --json nameWithOwner -q .nameWithOwner)" \
      || die "cannot resolve the repository; pass --repo owner/name"
  fi
  case "$REPO" in
    */*) : ;;
    *) die "--repo must be owner/name, got: $REPO" ;;
  esac
}

warn_on_missing_admin() {
  local admin
  admin="$(gh api "repos/$REPO" --jq '.permissions.admin // false' 2>/dev/null || echo false)"
  [ "$admin" = "true" ] || log "warning: your token does not report admin on $REPO; the write will be refused"
}

ruleset_id() {
  gh api "repos/$REPO/rulesets" --jq ".[] | select(.name == \"$RULESET_NAME\") | .id" 2>/dev/null | head -n1 || true
}

verify() {
  local id detail enforcement types checks missing=0 rule check
  if ! gh api "repos/$REPO" --jq .full_name >/dev/null 2>&1; then
    log "NOT PROTECTED: cannot read $REPO; check the name and your access"
    return 1
  fi
  id="$(ruleset_id)"
  if [ -z "$id" ]; then
    log "NOT PROTECTED: no '$RULESET_NAME' ruleset on $REPO"
    return 1
  fi
  detail="$(gh api "repos/$REPO/rulesets/$id")" || { log "NOT PROTECTED: cannot read ruleset $id"; return 1; }
  enforcement="$(printf '%s' "$detail" | jq -r '.enforcement // "unknown"')"
  types="$(printf '%s' "$detail" | jq -r '[.rules[].type] | join(" ")')"
  checks="$(printf '%s' "$detail" | jq -r '[.rules[] | select(.type == "required_status_checks") | .parameters.required_status_checks[].context] | join(" ")')"

  [ "$enforcement" = "active" ] || { log "NOT PROTECTED: ruleset '$RULESET_NAME' is '$enforcement', not active"; missing=1; }
  for rule in "${REQUIRED_RULES[@]}"; do
    case " $types " in
      *" $rule "*) : ;;
      *)
        log "MISSING RULE: $rule"
        missing=1
        ;;
    esac
  done
  for check in "${REQUIRED_CHECKS[@]}"; do
    case " $checks " in
      *" $check "*) : ;;
      *)
        log "MISSING CHECK: $check"
        missing=1
        ;;
    esac
  done
  [ "$missing" -eq 0 ] || return 1

  log "PROTECTED: '$RULESET_NAME' (id $id) covers the default branch of $REPO"
  log "  rules:  $types"
  log "  checks: $checks"
}

apply() {
  local id
  id="$(ruleset_id)"
  if [ -n "$id" ]; then
    log "Updating existing ruleset '$RULESET_NAME' (id $id) on $REPO"
    gh api --method PUT "repos/$REPO/rulesets/$id" --input "$RULESET_FILE" >/dev/null \
      || die "update of ruleset $id was refused; branch protection needs an admin token on $REPO"
  else
    log "Creating ruleset '$RULESET_NAME' on $REPO"
    gh api --method POST "repos/$REPO/rulesets" --input "$RULESET_FILE" >/dev/null \
      || die "creation of ruleset '$RULESET_NAME' was refused; branch protection needs an admin token on $REPO"
  fi
}

main() {
  parse_args "$@"
  require_tools
  resolve_repo

  case "$MODE" in
    check)
      log "Checking branch protection on $REPO"
      verify
      ;;
    dry-run)
      log "Dry run: no changes to $REPO; payload for '$RULESET_NAME' follows"
      jq . "$RULESET_FILE"
      ;;
    apply)
      warn_on_missing_admin
      apply
      verify
      ;;
  esac
}

main "$@"
