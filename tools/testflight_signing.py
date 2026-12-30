"""Prepare a CI-only XcodeGen spec and export settings with the same signing assets."""
import base64
import hashlib
import json
import os
import plistlib
import subprocess
import time
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

import jwt
import yaml


def request(token, resource, body=None, **filters):
    url = "https://api.appstoreconnect.apple.com/v1/" + resource
    params = {f"filter[{k}]": v for k, v in filters.items()}
    if body is None:
        params["limit"] = "200"
    if params:
        url += "?" + urllib.parse.urlencode(params)
    req = urllib.request.Request(
        url, json.dumps({"data": body}).encode() if body else None,
        {"Authorization": "Bearer " + token, "Content-Type": "application/json"},
    )
    try:
        with urllib.request.urlopen(req, timeout=60) as response:
            return json.load(response)["data"]
    except urllib.error.HTTPError as exc:
        errors = json.load(exc)["errors"]
        raise SystemExit(f"{resource}: " + ", ".join(e["detail"] for e in errors))


def profile_for(token, bundle, cert_id):
    name = f"MouseMemo CI {bundle} {cert_id}"
    for profile in request(token, "profiles", name=name, profileType="IOS_APP_STORE", profileState="ACTIVE"):
        if profile["attributes"]["name"] == name:
            return profile["attributes"]

    apps = request(token, "bundleIds", identifier=bundle)
    exact = [app for app in apps if app["attributes"]["identifier"] == bundle]
    if len(exact) != 1:
        returned = [app["attributes"].get("identifier") for app in apps]
        raise SystemExit(
            f"Bundle ID lookup expected 1 exact match for '{bundle}', got {len(exact)} "
            f"(returned: {returned}). Please register '{bundle}' in Apple Developer / "
            f"App Store Connect with required capabilities (App Groups / HealthKit)."
        )
    app = exact[0]
    profile = request(token, "profiles", {
        "type": "profiles",
        "attributes": {"name": name, "profileType": "IOS_APP_STORE"},
        "relationships": {
            "bundleId": {"data": {"type": "bundleIds", "id": app["id"]}},
            "certificates": {"data": [{"type": "certificates", "id": cert_id}]},
        },
    })
    return profile["attributes"]


def main():
    env = os.environ
    now = int(time.time())
    token = jwt.encode(
        {"iss": env["ASC_ISSUER_ID"], "iat": now, "exp": now + 600, "aud": "appstoreconnect-v1"},
        Path(env["ASC_KEY_PATH"]).read_text(), algorithm="ES256", headers={"kid": env["ASC_KEY_ID"]},
    )
    fingerprint = env["SIGNING_SHA1"]
    certs = request(token, "certificates", certificateType="DISTRIBUTION,IOS_DISTRIBUTION")
    matches = [c["id"] for c in certs if hashlib.sha1(
        base64.b64decode(c["attributes"]["certificateContent"])).hexdigest().upper() == fingerprint]
    if len(matches) != 1:
        raise SystemExit("Imported distribution identity does not match an Apple team certificate")

    spec = yaml.safe_load(Path("project.yml").read_text())
    team = spec["settings"]["base"]["DEVELOPMENT_TEAM"]
    profiles = {}
    directory = Path.home() / "Library/Developer/Xcode/UserData/Provisioning Profiles"
    directory.mkdir(parents=True, exist_ok=True)
    for target in ("MouseMemo", "MemoWidget"):
        settings = spec["targets"][target]["settings"]
        bundle = settings["base"]["PRODUCT_BUNDLE_IDENTIFIER"]
        print(f"Preparing profile for target '{target}' ({bundle})...")
        profile = profile_for(token, bundle, matches[0])
        content = base64.b64decode(profile["profileContent"])
        data = plistlib.loads(subprocess.check_output(["security", "cms", "-D"], input=content))
        if (data["Entitlements"]["application-identifier"] != f"{team}.{bundle}"
                or not any(hashlib.sha1(c).hexdigest().upper() == fingerprint for c in data["DeveloperCertificates"])):
            raise SystemExit(f"Invalid provisioning profile for {bundle}")
        (directory / (data["UUID"] + ".mobileprovision")).write_bytes(content)
        profiles[bundle] = data["UUID"]
        settings.setdefault("configs", {}).setdefault("Release", {}).update({
            "CODE_SIGN_STYLE": "Manual", "CODE_SIGN_IDENTITY": "Apple Distribution",
            "PROVISIONING_PROFILE_SPECIFIER": data["Name"],
        })
        print(f"Ready: {bundle} ({data['Name']})")

    Path("project-ci.yml").write_text(yaml.safe_dump(spec, allow_unicode=True))
    options = {
        "method": "app-store-connect", "destination": env["DESTINATION"], "teamID": team,
        "signingStyle": "manual", "signingCertificate": fingerprint, "provisioningProfiles": profiles,
        "manageAppVersionAndBuildNumber": False, "uploadSymbols": True,
    }
    (Path(env["RUNNER_TEMP"]) / "ExportOptions.plist").write_bytes(plistlib.dumps(options))


if __name__ == "__main__":
    main()
