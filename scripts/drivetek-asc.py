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
  drivetek-asc.py revoke-dev-certs --old before.txt [--keep N]
      Revokes those that already existed once this run has published a build
      signed with its own, except the newest N (default 3: this run's and the
      two before it). A revoked certificate stops the apps it signed from
      launching, so the last three published builds' certificates stay: a
      release's certificate is revoked by the third release after it.
  drivetek-asc.py wait-upload --bundle-id ID --build N --since EPOCH
      Waits for App Store Connect to process the build uploaded since EPOCH
      and fails with Apple's errors if it rejects it; exit status 2 when it is
      still processing at --timeout. xcodebuild says "Upload
      succeeded" once Apple has the file, before processing; the first
      TestFlight upload (1.7, build 1070000) then failed with error 90129.
  drivetek-asc.py whats-new --bundle-id ID --build N --file release-notes/ios-X.Y.md
      Sets the build's "What to Test" in TestFlight, in the app's primary
      language, from the release notes (Markdown list items become bullets).

Only development certificates named "Created via API" are ever revoked; the
ones Xcode on a Mac makes for a person, and every distribution certificate,
are left alone.

Env: ASC_KEY_PATH (the .p8), ASC_KEY_ID, ASC_ISSUER_ID.
"""

import argparse
import base64
import datetime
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
# How many of the newest development certificates revoke-dev-certs --old keeps:
# the last three published builds stay launchable, so a release's certificate
# is revoked when the third release after it is published.
KEEP_DEV_CERTS = 3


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


def call(method, path, params=None, data=None):
    """path is relative to the API, or a full URL (a page's links.next); data is
    a JSON request body."""
    url = path if path.startswith("https://") else API + path
    if params:
        url += "?" + urllib.parse.urlencode(params)
    headers = {"Authorization": "Bearer " + token()}
    if data is not None:
        headers["Content-Type"] = "application/json"
        data = json.dumps(data).encode()
    req = urllib.request.Request(url, data=data, method=method, headers=headers)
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
    params = {"limit": "200",
              "fields[certificates]": "certificateType,name,displayName,expirationDate"}
    path = "/v1/certificates"
    while path:
        page = call("GET", path, params)
        out += page.get("data", [])
        path, params = page.get("links", {}).get("next"), None
    return [c for c in out if c["attributes"].get("certificateType") in DEV_TYPES]


def cmd_dev_certs(_args):
    for c in dev_certs():
        print(c["id"])


def is_api_dev_cert(cert):
    attrs = cert["attributes"]
    names = f"{attrs.get('name') or ''} {attrs.get('displayName') or ''}"
    return CREATED_VIA_API in names


def older_certs_to_revoke(certs, before, keep=KEEP_DEV_CERTS):
    """The API-created development certificates to revoke once a new one is
    published: the ones in before.txt beyond the newest `keep` (this run's
    certificate and the keep - 1 before it stay). Apple issues development
    certificates for a year, so the newest are the ones that expire last."""
    api = [c for c in certs if is_api_dev_cert(c)]
    dated = [c for c in api if c["attributes"].get("expirationDate")]
    for c in api:
        if not c["attributes"].get("expirationDate"):
            print(f"::warning::Certificate {c['id']} has no expirationDate; leaving it alone")
    dated.sort(key=lambda c: asc_time(c["attributes"]["expirationDate"]), reverse=True)
    return [c for c in dated[keep:] if c["id"] in before]


def cmd_revoke(args):
    with open(args.before) as f:
        before = {line.strip() for line in f if line.strip()}
    certs = dev_certs()
    if args.old:
        if args.keep < 1:
            fail("--keep must be at least 1")
        revoke = older_certs_to_revoke(certs, before, args.keep)
    else:
        revoke = [c for c in certs if is_api_dev_cert(c) and c["id"] not in before]
    for c in revoke:
        attrs = c["attributes"]
        why = (f"an older build's; the newest {args.keep} stay" if args.old
               else "created by this run")
        print(f"Revoking {attrs.get('name')} ({c['id']}), {why}")
        call("DELETE", f"/v1/certificates/{c['id']}")


def asc_time(value):
    return datetime.datetime.fromisoformat(value.replace("Z", "+00:00")).timestamp()


def find_upload(app, build, since):
    """The newest upload of this build number made since `since`, or None."""
    found = None
    url = f"/v1/apps/{app}/buildUploads"
    params = {"limit": "200"}
    while url:
        page = call("GET", url, params)
        params = None
        for upload in page["data"]:
            a = upload["attributes"]
            if a.get("cfBundleVersion") != build or not a.get("createdDate"):
                continue
            created = asc_time(a["createdDate"])
            if created >= since and (found is None or created > found[0]):
                found = (created, a)
        url = page.get("links", {}).get("next")
    return found and found[1]


def cmd_wait_upload(args):
    apps = call("GET", "/v1/apps", {"filter[bundleId]": args.bundle_id})["data"]
    app = next((a["id"] for a in apps if a["attributes"]["bundleId"] == args.bundle_id), None)
    if not app:
        fail(f"App Store Connect has no app record for {args.bundle_id}")
    # A little slack: the export starts the upload record before this step's clock.
    since = args.since - 300
    deadline = time.time() + args.timeout
    last = None
    while True:
        try:
            state = build_state = None
            upload = find_upload(app, args.build, since)
            if upload:
                state = upload["state"]
                if state["state"] == "FAILED":
                    for e in state.get("errors") or []:
                        print(f"::error::App Store Connect rejected build {args.build}: "
                              f"{e.get('code')} {e.get('description')}")
                    fail(f"App Store Connect failed to process build {args.build}; "
                         "TestFlight doesn't have it")
                if state["state"] == "COMPLETE":
                    builds = call("GET", "/v1/builds", {"filter[app]": app,
                                                        "filter[version]": args.build})["data"]
                    build_state = builds[0]["attributes"]["processingState"] if builds else None
                    if build_state in ("FAILED", "INVALID"):
                        fail(f"App Store Connect marked build {args.build} {build_state}")
                    if build_state == "VALID":
                        for w in state.get("warnings") or []:
                            print(f"::warning::App Store Connect: {w.get('code')} {w.get('description')}")
                        print(f"Build {args.build} is processed and in TestFlight")
                        return
            now = (state and state["state"], build_state)
            if now != last:
                print(f"{time.strftime('%H:%M:%S')} upload: {now[0] or 'not listed yet'}"
                      + (f", build: {now[1]}" if now[1] else ""), flush=True)
                last = now
        except ApiError as e:
            if e.status in (401, 403):
                raise
            print(f"App Store Connect: {e}; trying again", flush=True)
        except OSError as e:
            print(f"App Store Connect unreachable ({e}); trying again", flush=True)
        if time.time() > deadline:
            print(f"::warning::App Store Connect hasn't finished processing build {args.build} "
                  f"after {args.timeout} seconds; check TestFlight")
            sys.exit(2)
        time.sleep(30)


# TestFlight shows "What to Test" as plain text, up to 4000 characters.
WHATS_NEW_MAX = 4000


def plain_notes(markdown):
    """The release notes as TestFlight's plain text: list items become bullets,
    bold and code marks go."""
    out = []
    for line in markdown.strip().splitlines():
        stripped = line.strip()
        if stripped.startswith(("- ", "* ")):
            line = "• " + stripped[2:]
        out.append(line.replace("**", "").replace("`", ""))
    return "\n".join(out)


def cmd_whats_new(args):
    with open(args.file, encoding="utf-8") as f:
        text = plain_notes(f.read())
    if not text:
        fail(f"{args.file} is empty")
    if len(text) > WHATS_NEW_MAX:
        fail(f"{args.file} is {len(text)} characters; TestFlight takes at most {WHATS_NEW_MAX}")
    apps = call("GET", "/v1/apps", {"filter[bundleId]": args.bundle_id})["data"]
    app = next((a for a in apps if a["attributes"]["bundleId"] == args.bundle_id), None)
    if not app:
        fail(f"App Store Connect has no app record for {args.bundle_id}")
    locale = app["attributes"]["primaryLocale"]
    builds = call("GET", "/v1/builds", {"filter[app]": app["id"], "filter[version]": args.build})["data"]
    if not builds:
        fail(f"App Store Connect has no build {args.build}")
    build = builds[0]["id"]
    existing = [loc for loc in call("GET", f"/v1/builds/{build}/betaBuildLocalizations")["data"]
                if loc["attributes"]["locale"] == locale]
    if existing:
        call("PATCH", f"/v1/betaBuildLocalizations/{existing[0]['id']}",
             data={"data": {"type": "betaBuildLocalizations", "id": existing[0]["id"],
                            "attributes": {"whatsNew": text}}})
    else:
        call("POST", "/v1/betaBuildLocalizations",
             data={"data": {"type": "betaBuildLocalizations",
                            "attributes": {"locale": locale, "whatsNew": text},
                            "relationships": {"build": {"data": {"type": "builds", "id": build}}}}})
    print(f"Build {args.build}'s What to Test ({locale}):\n{text}")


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
    p.add_argument("--keep", type=int, default=KEEP_DEV_CERTS,
                   help="with --old, how many of the newest API-created development certificates to keep (default %(default)s)")
    p.add_argument("before")
    p.set_defaults(func=cmd_revoke)
    p = sub.add_parser("wait-upload")
    p.add_argument("--bundle-id", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--since", type=int, required=True, help="Unix time the upload started")
    p.add_argument("--timeout", type=int, default=3600, help="seconds")
    p.set_defaults(func=cmd_wait_upload)
    p = sub.add_parser("whats-new")
    p.add_argument("--bundle-id", required=True)
    p.add_argument("--build", required=True)
    p.add_argument("--file", required=True)
    p.set_defaults(func=cmd_whats_new)
    args = parser.parse_args()
    args.func(args)


if __name__ == "__main__":
    main()
