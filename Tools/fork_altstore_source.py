#!/usr/bin/env python3
"""Write this fork's AltStore source from the upstream template and a freshly built IPA.

Version, build number and declared permissions are read from the IPA itself, because AltStore
refuses an install whose source entry does not match the app inside.
"""
import argparse
import datetime
import json
import os
import plistlib
import re
import zipfile


def read_info(ipa):
    with zipfile.ZipFile(ipa) as z:
        names = [n for n in z.namelist() if re.fullmatch(r"Payload/[^/]+\.app/Info\.plist", n)]
        if len(names) != 1:
            raise SystemExit("expected exactly one app in the IPA")
        return plistlib.loads(z.read(names[0]))


def build_source(template, info, size, repo, tag, date):
    owner = repo.split("/")[0]
    upstream = template["apps"][0]
    if info["CFBundleIdentifier"] != upstream["bundleIdentifier"]:
        # A different bundle id would install a second app and leave the data behind.
        raise SystemExit("bundle id differs from upstream: " + info["CFBundleIdentifier"])
    version = info["CFBundleShortVersionString"]
    app = {
        key: upstream[key]
        for key in ("bundleIdentifier", "developerName", "iconURL", "tintColor", "category")
    }
    app.update(
        name="NOOP",
        subtitle="Own NOOP build with glucose features.",
        localizedDescription="Personal fork of NOOP. Not a medical device.",
        screenshotURLs=[],
        appPermissions={
            "entitlements": upstream["appPermissions"]["entitlements"],
            "privacy": {k: v for k, v in sorted(info.items()) if k.endswith("UsageDescription")},
        },
        versions=[{
            "version": version,
            "buildVersion": info["CFBundleVersion"],
            "date": date,
            "localizedDescription": "NOOP " + version,
            "downloadURL": f"https://github.com/{repo}/releases/download/{tag}/NOOP-glucose.ipa",
            "size": size,
            "minOSVersion": info["MinimumOSVersion"],
        }],
    )
    return {
        "name": "NOOP Glucose",
        "identifier": f"com.noopapp.noop.altstore.{owner.lower()}",
        "sourceURL": f"https://raw.githubusercontent.com/{repo}/altstore/altstore-source.json",
        "apps": [app],
        "news": [],
    }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    for name in ("template", "ipa", "repo", "tag", "out"):
        p.add_argument("--" + name, required=True)
    a = p.parse_args()
    with open(a.template, encoding="utf-8") as f:
        template = json.load(f)
    source = build_source(
        template, read_info(a.ipa), os.path.getsize(a.ipa), a.repo, a.tag,
        datetime.datetime.now(datetime.timezone.utc).date().isoformat(),
    )
    with open(a.out, "w", encoding="utf-8") as f:
        json.dump(source, f, indent=2, ensure_ascii=False)
        f.write("\n")


if __name__ == "__main__":
    main()
