#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../configure/lib-authentik.sh"

TEST_DIR="$(mktemp -d)"
trap 'rm -f -- "$TEST_DIR/provider.json"; rmdir -- "$TEST_DIR"' EXIT

state=new
ak_resolve_flow() { printf '%s-pk\n' "$1"; }
ak_resolve_scopes() { printf '%s\n' '["openid-pk","email-pk","profile-pk"]'; }
ak_resolve_signing_key() { printf '%s\n' signing-key-pk; }
ak_get() {
  case "$1" in
    /core/applications/\?slug=photo-test\&superuser_full_list=true)
      if [[ "$state" == linked || "$state" == reject ]]; then
        printf '%s\n' '{"results":[{"slug":"photo-test","provider":42}]}'
      else
        printf '%s\n' '{"results":[]}'
      fi ;;
    /providers/oauth2/\?*)
      if [[ "$state" == orphan ]]; then
        printf '%s\n' '{"results":[{"name":"Photo","pk":42}]}'
      else
        printf '%s\n' '{"results":[]}'
      fi ;;
    /providers/oauth2/42/) cat "$TEST_DIR/provider.json" ;;
    *) printf 'Unexpected Authentik GET: %s\n' "$1" >&2; return 1 ;;
  esac
}
ak_post() {
  case "$1" in
    /providers/oauth2/) provider_response "$2" ;;
    /core/applications/) printf '%s\n' '{"pk":70}' ;;
    *) printf 'Unexpected Authentik POST: %s\n' "$1" >&2; return 1 ;;
  esac
}
ak_patch() {
  [[ "$1" == /providers/oauth2/42/ ]] || return 1
  if [[ "$state" == reject ]]; then
    printf '%s\n' '{"redirect_uris":[{"matching_mode":"strict","url":"https://stale.example.test"}]}'
  else
    provider_response "$2"
  fi
}
provider_response() {
  jq '. + {pk:42,client_id:"mock-id",client_secret:"mock-secret"}' <<< "$1" \
    > "$TEST_DIR/provider.json"
  jq '.redirect_uris |= map(. + {redirect_type:"authorization"})' "$TEST_DIR/provider.json"
}
reconcile() {
  ak_oidc_ensure_app Photo photo-test "$1" authorization_code "openid email profile" \
    auth-flow invalidation-flow https://photo.example.test
}

redirects=$'https://photo.example.test/auth/login\nhttps://photo.example.test/user-settings\napp.immich:///oauth-callback'
for state in new linked orphan; do
  reconcile "$redirects"
  [[ "$OIDC_CLIENT_ID" == mock-id && "$OIDC_PROVIDER_PK" == 42 ]]
  jq -e --arg redirects "$redirects" \
    '.redirect_uris == ($redirects | split("\n") | map({matching_mode:"strict",url:.}))' \
    "$TEST_DIR/provider.json" >/dev/null
done

state=linked
reconcile "https://photo.example.test/auth/login"
jq -e '.redirect_uris == [{matching_mode:"strict",url:"https://photo.example.test/auth/login"}]' \
  "$TEST_DIR/provider.json" >/dev/null

if reconcile $'\napp.immich:///oauth-callback'; then
  echo "Expected a blank redirect URI to fail" >&2
  exit 1
fi

state=reject
if reconcile "$redirects"; then
  echo "Expected a rejected redirect update to fail" >&2
  exit 1
fi

echo "PASS: confidential OIDC strict redirects on create, refresh, and orphan recovery"
