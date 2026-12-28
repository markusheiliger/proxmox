#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)"
. "${SCRIPT_DIR}/../configure/lib-authentik.sh"

TEST_DIR="$(mktemp -d)"
trap 'rm -rf -- "$TEST_DIR"' EXIT
for counter in provider-post provider-patch app-post app-patch; do
  printf '0\n' > "${TEST_DIR}/${counter}"
done
MOCK_LINKED=false

increment_counter() {
  local file="$1"
  local value
  value=$(cat "$file")
  printf '%s\n' "$((value + 1))" > "$file"
}

ak_resolve_flow() {
  case "$1" in
    auth-flow) printf '%s\n' auth-flow-pk ;;
    invalidation-flow) printf '%s\n' invalidation-flow-pk ;;
    *) return 1 ;;
  esac
}

ak_resolve_scopes() {
  printf '%s\n' '["openid-pk","profile-pk","email-pk","offline-pk"]'
}

ak_get() {
  case "$1" in
    /core/applications/\?slug=opencloud-web\&superuser_full_list=true)
      if [[ "$MOCK_LINKED" == true ]]; then
        printf '%s\n' '{"results":[{"slug":"opencloud-web","provider":42}]}'
      else
        printf '%s\n' '{"results":[]}'
      fi
      ;;
    /providers/oauth2/\?name__iexact=OpenCloud%20Web\&page_size=1000)
      printf '%s\n' '{"results":[]}'
      ;;
    /providers/oauth2/42/)
      jq '. + {pk:42}' "${TEST_DIR}/provider.json"
      ;;
    *)
      printf 'Unexpected Authentik GET: %s\n' "$1" >&2
      return 1
      ;;
  esac
}

ak_post() {
  case "$1" in
    /providers/oauth2/)
      increment_counter "${TEST_DIR}/provider-post"
      printf '%s\n' "$2" > "${TEST_DIR}/provider.json"
      printf '%s\n' '{"pk":42}'
      ;;
    /core/applications/)
      increment_counter "${TEST_DIR}/app-post"
      printf '%s\n' '{"pk":70,"slug":"opencloud-web"}'
      ;;
    *)
      printf 'Unexpected Authentik POST: %s\n' "$1" >&2
      return 1
      ;;
  esac
}

ak_patch() {
  case "$1" in
    /providers/oauth2/42/)
      increment_counter "${TEST_DIR}/provider-patch"
      printf '%s\n' "$2" > "${TEST_DIR}/provider.json"
      printf '%s\n' "$2" | jq --arg pk 42 '. + {pk:($pk|tonumber)}'
      ;;
    /core/applications/opencloud-web/)
      increment_counter "${TEST_DIR}/app-patch"
      printf '%s\n' '{"slug":"opencloud-web"}'
      ;;
    *)
      printf 'Unexpected Authentik PATCH: %s\n' "$1" >&2
      return 1
      ;;
  esac
}

REDIRECTS=$(jq -cn '[
  {matching_mode:"strict",url:"https://agora.thesaints.de/oidc-callback.html"},
  {matching_mode:"regex",url:"^http://localhost(:[0-9]+)?(/.*)?$"}
]')
SCOPE_NAMES="openid profile email offline_access"

ak_oidc_ensure_public_app \
  "OpenCloud Web" "opencloud-web" "web" "$REDIRECTS" "$SCOPE_NAMES" \
  auth-flow invalidation-flow "https://agora.thesaints.de" "signing-key-pk" \
  "https://agora.thesaints.de/backchannel_logout"

[[ "$OIDC_CLIENT_ID" == web ]]
[[ -z "$OIDC_CLIENT_SECRET" ]]
[[ "$OIDC_PROVIDER_PK" == 42 ]]
[[ "$(cat "$TEST_DIR/provider-post")" == 1 && "$(cat "$TEST_DIR/provider-patch")" == 0 ]]
[[ "$(cat "$TEST_DIR/app-post")" == 1 && "$(cat "$TEST_DIR/app-patch")" == 0 ]]
jq -e \
  '.client_id == "web" and .client_type == "public" and .issuer_mode == "global" and
   .grant_types == ["authorization_code","refresh_token"] and
   .signing_key == "signing-key-pk" and
   .logout_method == "backchannel" and
   .logout_uri == "https://agora.thesaints.de/backchannel_logout" and
   (.redirect_uris | length == 2) and
   (.property_mappings | length == 4)' "${TEST_DIR}/provider.json" >/dev/null

MOCK_LINKED=true
ak_oidc_ensure_public_app \
  "OpenCloud Web" "opencloud-web" "web" "$REDIRECTS" "$SCOPE_NAMES" \
  auth-flow invalidation-flow "https://agora.thesaints.de" "signing-key-pk" \
  "https://agora.thesaints.de/backchannel_logout"
[[ "$(cat "$TEST_DIR/provider-post")" == 1 && "$(cat "$TEST_DIR/provider-patch")" == 1 ]]
[[ "$(cat "$TEST_DIR/app-post")" == 1 && "$(cat "$TEST_DIR/app-patch")" == 1 ]]

if ak_oidc_ensure_public_app \
  "OpenCloud Web" "opencloud-web" "web" 'not-json' "$SCOPE_NAMES" \
  auth-flow invalidation-flow "https://agora.thesaints.de" "signing-key-pk"; then
  echo "Expected malformed redirect URIs to fail" >&2
  exit 1
fi

echo "PASS: public OIDC provider creation, reconciliation, and input validation"
