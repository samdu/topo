#!/usr/bin/env python3
"""Which Topo a built phone or watch app is, read off every bundle in it.

    scripts/check-identity.py [--identity <xcconfig>] [--signed] <Topo.app>
    scripts/check-identity.py [--identity <xcconfig>] [--signed] --watch <TopoWatch.app>

Topo and Topo Test are the same targets built with different settings, and both can be on one
phone. A bundle of one that names the other's app group, keychain group or extension reads and
writes the other's data, so this holds every bundle in the product to one identity: the released
one, or the one `--identity` names (Distribution/TopoTest.xcconfig).

Off the plists: each bundle's ID, the identity it tells Swift (`TopoID`, `TopoName`, `TopoScheme`),
its name and its icon, the URL schemes it takes, the background tasks it may run and the phone app a
watch app belongs to, each whole and not merely among them; and no app or extension but the eight. Off the signatures, where there are any: the application identifier, the app
groups, the keychain groups and the containers, each exactly and not merely among them, since the
team's profiles grant every keychain group of the team's and so signing refuses no wrong one. And
the CloudKit environment: an identity that is not the released one is a development build, whose
records must be Development's, never the ones the released app keeps.

`--signed` is for a product about to be published or installed: one that is unsigned, or whose
entitlements cannot be read, fails.
"""
import argparse
import pathlib
import plistlib
import re
import subprocess
import sys

TEAM = "4A5NSJ6Y3G"
CONTAINERS = ["iCloud.zone.hexagon.topo", "iCloud.zone.hexagon.topo.board"]
RELEASED = {"TOPO_ID": "zone.hexagon.topo", "TOPO_NAME": "Topo", "TOPO_SCHEME": "topo", "TOPO_ICON": "AppIcon"}

WATCH = [("", ".watch"), ("PlugIns/TopoWatchWidgets.appex", ".watch.widgets")]
PHONE = [("", ""), ("PlugIns/TopoWidgets.appex", ".widgets"), ("PlugIns/TopoShare.appex", ".share"),
         ("PlugIns/TopoBroadcast.appex", ".broadcast"), ("PlugIns/TopoNotice.appex", ".notice"),
         ("Extensions/TopoAssets.appex", ".assets")]


def identity(path):
    if path is None:
        return RELEASED
    said = dict(re.findall(r"^(TOPO_\w+)[ \t]*=[ \t]*(.*?)[ \t]*$", pathlib.Path(path).read_text(), re.M))
    missing = [key for key in RELEASED if not said.get(key)]
    if missing:
        sys.exit(f"{path} does not say {', '.join(missing)}")
    return said


def entitlements(bundle):
    """A bundle's signed entitlements; None when it is unsigned or they cannot be read."""
    shown = subprocess.run(["codesign", "-d", "--entitlements", "-", "--xml", str(bundle)], capture_output=True)
    if shown.returncode != 0:
        return None
    try:
        return plistlib.loads(shown.stdout)
    except Exception:
        return None


def check(bundle, suffix, want, must_sign, wrong):
    name = bundle.name
    try:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
    except Exception as error:
        wrong(f"{name} has no Info.plist that reads ({type(error).__name__})")
        return
    topo = want["TOPO_ID"]

    def key(key, expected):
        if info.get(key) != expected:
            wrong(f"{name}'s {key} is {info.get(key, 'absent')!r}, not {expected if expected is not None else 'absent'!r}")

    key("CFBundleIdentifier", topo + suffix)
    key("CFBundleDisplayName", want["TOPO_NAME"])
    if suffix != ".assets":  # the one bundle with no code of Topo's
        key("TopoID", topo)
        key("TopoName", want["TOPO_NAME"])
        key("TopoScheme", want["TOPO_SCHEME"])
    # iOS gives a link or a task to whichever app names it, so one more than its own is the other's.
    key("CFBundleURLTypes", [{"CFBundleURLName": topo + suffix, "CFBundleURLSchemes": [want["TOPO_SCHEME"]]}]
        if suffix in ("", ".watch") else None)
    key("BGTaskSchedulerPermittedIdentifiers", [f"{topo}.turn.*", f"{topo}.surfaces"] if suffix == "" else None)
    key("WKCompanionAppBundleIdentifier", topo if suffix == ".watch" else None)
    if suffix in ("", ".watch"):
        icon = info.get("CFBundleIcons", {}).get("CFBundlePrimaryIcon", {})
        icon = icon.get("CFBundleIconName") if isinstance(icon, dict) else icon
        if icon != want["TOPO_ICON"]:
            wrong(f"{name}'s icon is {icon or 'absent'!r}, not {want['TOPO_ICON']!r}")

    signed = entitlements(bundle)
    if not signed:
        if must_sign:
            wrong(f"{name} carries no entitlements that read, so nothing says which groups it is in")
        return
    group = f"group.{topo}.watch" if suffix.startswith(".watch") else f"group.{topo}"

    def exactly(key, expected, absent=False):
        got = signed.get(key)
        if got is None and absent:
            return
        if got != expected:
            wrong(f"{name} is signed with {key} {got if got is not None else 'absent'}, not {expected}")

    exactly("application-identifier", f"{TEAM}.{topo}{suffix}")
    # The notices' extension reads and writes nothing shared, so it is in no group (`TopoNotice`).
    if suffix == ".notice":
        exactly("com.apple.security.application-groups", None)
    else:
        exactly("com.apple.security.application-groups", [group])
    if suffix == "":
        exactly("keychain-access-groups", [f"{TEAM}.{topo}", f"{TEAM}.{topo}.connections"])
    else:
        # No other bundle names a keychain group; its own ID is the one signing may add.
        exactly("keychain-access-groups", [f"{TEAM}.{topo}{suffix}"], absent=True)
    if suffix in ("", ".watch"):
        exactly("com.apple.developer.icloud-container-identifiers", CONTAINERS)
        if topo != RELEASED["TOPO_ID"]:
            # As `CloudEnvironment` reads it. An export names the environment; a product xcodebuild
            # signed and nothing exported names none, and is in Development when it may be debugged.
            environment = signed.get("com.apple.developer.icloud-container-environment")
            if environment is None and signed.get("get-task-allow") is True:
                environment = "Development"
            if environment != "Development":
                wrong(f"{name} is signed for CloudKit's {environment or 'Production'} environment, not Development: "
                      "it would keep its records with the released app's")


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--identity")
    parser.add_argument("--signed", action="store_true")
    parser.add_argument("--watch", action="store_true")
    parser.add_argument("app", type=pathlib.Path)
    given = parser.parse_args()
    want = identity(given.identity)
    failures = []
    bundles = [(given.app / path, suffix) for path, suffix in (WATCH if given.watch else PHONE)]
    if not given.watch:
        bundles += [(given.app / "Watch/TopoWatch.app" / path, suffix) for path, suffix in WATCH]
    for bundle, suffix in bundles:
        check(bundle, suffix, want, given.signed, failures.append)
    known = {bundle for bundle, _ in bundles}
    for bundle in sorted(path for kind in ("*.app", "*.appex") for path in given.app.rglob(kind)):
        if bundle not in known:
            failures.append(f"{bundle.relative_to(given.app)} is none of its {len(bundles)} bundles, so nothing here reads whose it is")
    for failure in failures:
        print(f"{given.app}: {failure}", file=sys.stderr)
    if failures:
        sys.exit(1)
    print(f"{given.app} is {want['TOPO_NAME']} ({want['TOPO_ID']}) in all {len(bundles)} of its bundles")


main()
