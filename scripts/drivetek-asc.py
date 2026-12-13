#!/usr/bin/env python3
"""App Store Connect checks for drivetek-ios-release.yml.

Standard library only; it signs the API token with the openssl command.

  drivetek-asc.py check-key
      Fails, saying what to do, unless the key may manage certificates and
      profiles, which automatic signing on a fresh runner needs.
  drivetek-asc.py dev-certs > before.txt
      Lists the IDs of the team's development certificates.
  drivetek-asc.py revoke-dev-certs --new before.txt
      Revokes the development certificates Xcode created through the API
      ("Created via API") since before.txt was written: this run's, after a
      dry run or a failure.
  drivetek-asc.py revoke-dev-certs --old before.txt
      Revokes those that already existed: the previous builds', once this
      run has published a build signed with its own. A revoked certificate
      stops the apps it signed from launching, so the latest published build's
      stays.

Only development certificates named "Created via API" are ever revoked; the
ones Xcode on a Mac makes for a person, and every distribution certificate,
are left alone.

Env: ASC_KEY_PATH (the .p8), ASC_KEY_ID, ASC_ISSUER_ID.
"""

import argparse
import base64
import json
import os
import subprocess
import sys
import time
import urllib.error
import urllib.parse
import urllib.request

API = "https://api.appstoreconnect.apple.com"
DEV_TYPES = {"DEVELOPMENT", "IOS_DEVELOPMENT"}
# The name Xcode gives a certificate it creates with an API key.
CREATED_VIA_API = "Created via API"


def b64url(data):
    return base64.urlsafe_b64encode(data).rstrip(b"=").decode()


def der_to_raw(der, size=32):
    """An ECDSA signature from DER (SEQUENCE of two INTEGERs) to r || s, as JWS wants."""

    def read_len(buf, i):
        n = buf[i]
        i += 1
        if n & 0x80:
            count = n & 0x7F
            n = int.from_bytes(buf[i:i + count], "big")
            i += count
        return n, i

    if der[0] != 0x30:
        raise ValueError("not a DER sequence")
    _, i = read_len(der, 1)
    parts = []
    for _ in range(2):
        if der[i] != 0x02:
            raise ValueError("not a DER integer")
        n, i = read_len(der, i + 1)
        value = der[i:i + n].lstrip(b"\0")
        if len(value) > size:
            raise ValueError("integer too long")
        parts.append(value.rjust(size, b"\0"))
        i += n
    return parts[0] + parts[1]


def token():
    key_path = os.environ["ASC_KEY_PATH"]
    header = {"alg": "ES256", "kid": os.environ["ASC_KEY_ID"], "typ": "JWT"}
    now = int(time.time())
    claims = {"iss": os.environ["ASC_ISSUER_ID"], "iat": now, "exp": now + 600,
              "aud": "appstoreconnect-v1"}
    signing_input = (b64url(json.dumps(header, separators=(",", ":")).encode()) + "." +
                     b64url(json.dumps(claims, separators=(",", ":")).encode()))
    der = subprocess.run(["openssl", "dgst", "-sha256", "-sign", key_path],
                         input=signing_input.encode(), capture_output=True, check=True).stdout
    return signing_input + "." + b64url(der_to_raw(der))


class ApiError(Exception):
    def __init__(self, status, body):
        super().__init__(f"HTTP {status}: {body[:500]}")
        self.status = status


def call(method, path, params=None):
    """path is relative to the API, or a full URL (a page's links.next)."""
    url = path if path.startswith("https://") else API + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(url, method=method,
                                 headers={"Authorization": "Bearer " + token()})
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            body = resp.read()
    except urllib.error.HTTPError as e:
        raise ApiError(e.code, e.read().decode(errors="replace")) from None
    return json.loads(body) if body else {}


def fail(message):
    print(f"::error::{message}")
    sys.exit(1)


def check_key(_args):
    try:
        call("GET", "/v1/certificates", {"limit": "1"})
    except ApiError as e:
        if e.status in (401, 403):
            fail("The App Store Connect API key may not manage certificates and profiles, which "
                 "automatic signing on a fresh runner needs. Make a Team Key with the App Manager "
                 "or Admin role (Users and Access → Integrations → Team Keys) and put it in "
                 "APPSTORE_API_KEY_P8_B64 and APPSTORE_API_KEY_ID. Apple's answer: " + str(e))
        raise
    print("The key may manage certificates and profiles.")


def dev_certs():
    out = []
    params = {"limit": "200", "fields[certificates]": "certificateType,name,displayName"}
    path = "/v1/certificates"
    while path:
        page = call("GET", path, params)
        out += page.get("data", [])
        path, params = page.get("links", {}).get("next"), None
    return [c for c in out if c["attributes"].get("certificateType") in DEV_TYPES]


def cmd_dev_certs(_args):
    for c in dev_certs():
        print(c["id"])


def cmd_revoke(args):
    with open(args.before) as f:
        before = {line.strip() for line in f if line.strip()}
    for c in dev_certs():
        attrs = c["attributes"]
        names = f"{attrs.get('name') or ''} {attrs.get('displayName') or ''}"
        if CREATED_VIA_API not in names or (c["id"] in before) != args.old:
            continue
        why = "an earlier build's" if args.old else "created by this run"
        print(f"Revoking {attrs.get('name')} ({c['id']}), {why}")
        call("DELETE", f"/v1/certificates/{c['id']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    sub = parser.add_subparsers(dest="cmd", required=True)
    p = sub.add_parser("check-key")
    p.set_defaults(func=check_key)
    p = sub.add_parser("dev-certs")
    p.set_defaults(func=cmd_dev_certs)
    p = sub.add_parser("revoke-dev-certs")
    which = p.add_mutually_exclusive_group(required=True)
    which.add_argument("--new", dest="old", action="store_false")
    which.add_argument("--old", dest="old", action="store_true")
    p.add_argument("before")
    p.set_defaults(func=cmd_revoke)
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
