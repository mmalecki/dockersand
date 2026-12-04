#!/usr/bin/env bash
set -euo pipefail

# Hand the forwarded gcloud token to Terraform's Google provider. Read on every
# call, not set at launch, since the launcher refreshes the file while the
# sandbox runs. Kept out of the environment, where agents printing `env` would
# send it along with their transcripts.
if [[ -z "${GOOGLE_OAUTH_ACCESS_TOKEN:-}" && -r "${CLOUDSDK_AUTH_ACCESS_TOKEN_FILE:-}" ]]; then
  GOOGLE_OAUTH_ACCESS_TOKEN="$(<"$CLOUDSDK_AUTH_ACCESS_TOKEN_FILE")"
  export GOOGLE_OAUTH_ACCESS_TOKEN
fi

exec /usr/local/libexec/terraform/terraform "$@"
