"""Upload dbt's manifest.json to GCS so Slim CI can compare pull requests against prod.

Runs inside the Cloud Run Job after a successful `dbt build`. It uses only the
standard library: the access token comes from the metadata server, which serves
the job's attached service account. No keyfiles and no extra packages.

Usage: python upload_state.py <bucket> [manifest_path]
"""

import json
import sys
import urllib.parse
import urllib.request

TOKEN_URL = "http://metadata.google.internal/computeMetadata/v1/instance/service-accounts/default/token"
OBJECT_NAME = "manifest.json"


def access_token() -> str:
    request = urllib.request.Request(TOKEN_URL, headers={"Metadata-Flavor": "Google"})
    with urllib.request.urlopen(request, timeout=10) as response:
        return json.load(response)["access_token"]


def upload_url(bucket: str, name: str) -> str:
    query = urllib.parse.urlencode({"uploadType": "media", "name": name})
    return f"https://storage.googleapis.com/upload/storage/v1/b/{urllib.parse.quote(bucket, safe='')}/o?{query}"


def upload(bucket: str, manifest_path: str) -> None:
    with open(manifest_path, "rb") as f:
        body = f.read()
    request = urllib.request.Request(
        upload_url(bucket, OBJECT_NAME),
        data=body,
        method="POST",
        headers={"Authorization": f"Bearer {access_token()}", "Content-Type": "application/json"},
    )
    with urllib.request.urlopen(request, timeout=60) as response:
        result = json.load(response)
    print(f"Uploaded {manifest_path} to gs://{bucket}/{result['name']} (generation {result['generation']})")


if __name__ == "__main__":
    if len(sys.argv) not in (2, 3):
        sys.exit(__doc__)
    upload(sys.argv[1], sys.argv[2] if len(sys.argv) == 3 else "target/manifest.json")
