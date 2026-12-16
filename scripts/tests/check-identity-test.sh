#!/usr/bin/env bash
# scripts/check-identity.py against hand-made products, with a codesign that answers each bundle's
# entitlements from a file in it: a whole Topo and a whole Topo Test pass, each as itself alone;
# and a Topo Test with one name of the released app's left in any one place, a plist's or a
# signature's, or signed for CloudKit's Production, by name or by naming none on a build that may not
# be debugged, is refused naming the bundle and the key. Unsigned, it passes unless `--signed`.
set -uo pipefail
here="$(cd "$(dirname "$0")/.." && pwd)"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT
mkdir "$work/bin"
cat > "$work/bin/codesign" <<'FAKE'
#!/bin/sh
for last; do :; done
cat "$last/entitlements.plist" 2>/dev/null
FAKE
chmod +x "$work/bin/codesign"
export PATH="$work/bin:$PATH"

HERE="$here" WORK="$work" python3 - <<'PY'
import os, pathlib, plistlib, shutil, subprocess, sys

here, work = pathlib.Path(os.environ["HERE"]), pathlib.Path(os.environ["WORK"])
check, settings = here / "check-identity.py", here.parent / "Distribution/TopoTest.xcconfig"
TEAM = "4A5NSJ6Y3G"
BUNDLES = {"": "", ".widgets": "PlugIns/TopoWidgets.appex", ".share": "PlugIns/TopoShare.appex",
           ".broadcast": "PlugIns/TopoBroadcast.appex", ".notice": "PlugIns/TopoNotice.appex",
           ".assets": "Extensions/TopoAssets.appex",
           ".watch": "Watch/TopoWatch.app", ".watch.widgets": "Watch/TopoWatch.app/PlugIns/TopoWatchWidgets.appex"}
TOPO = ("zone.hexagon.topo", "Topo", "topo", "AppIcon")
TEST = ("zone.hexagon.topo.test", "Topo Test", "topo-test", "AppIconTest")
GROUPS, KEYCHAIN = "com.apple.security.application-groups", "keychain-access-groups"
CONTAINERS, ENVIRONMENT = "com.apple.developer.icloud-container-identifiers", "com.apple.developer.icloud-container-environment"
failures = []


def product(identity, signed=True, environment="Development", debuggable=True):
    topo, name, scheme, icon = identity
    app = work / "Topo.app"
    shutil.rmtree(app, ignore_errors=True)
    for suffix, path in BUNDLES.items():
        bundle = app / path
        bundle.mkdir(parents=True, exist_ok=True)
        info = {"CFBundleIdentifier": topo + suffix, "CFBundleDisplayName": name}
        if suffix != ".assets":
            info.update(TopoID=topo, TopoName=name, TopoScheme=scheme)
        if suffix in ("", ".watch"):
            info["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconName": icon}}
            info["CFBundleURLTypes"] = [{"CFBundleURLName": topo + suffix, "CFBundleURLSchemes": [scheme]}]
        if suffix == "":
            info["BGTaskSchedulerPermittedIdentifiers"] = [f"{topo}.turn.*", f"{topo}.surfaces"]
        if suffix == ".watch":
            info["WKCompanionAppBundleIdentifier"] = topo
        (bundle / "Info.plist").write_bytes(plistlib.dumps(info))
        if signed:
            said = {"application-identifier": f"{TEAM}.{topo}{suffix}", "get-task-allow": debuggable}
            if suffix != ".notice":
                said[GROUPS] = [f"group.{topo}.watch" if suffix.startswith(".watch") else f"group.{topo}"]
            if suffix == "":
                said[KEYCHAIN] = [f"{TEAM}.{topo}", f"{TEAM}.{topo}.connections"]
            if suffix in ("", ".watch"):
                said[CONTAINERS] = ["iCloud.zone.hexagon.topo", "iCloud.zone.hexagon.topo.board"]
                if environment:
                    said[ENVIRONMENT] = environment
            (bundle / "entitlements.plist").write_bytes(plistlib.dumps(said))
    return app


def run(app, *options):
    return subprocess.run([sys.executable, str(check), *options, str(app)], capture_output=True, text=True)


def expect(what, app, passes, *options, names=()):
    got = run(app, *options)
    if (got.returncode == 0) != passes:
        failures.append(f"{what} {'was refused' if passes else 'passed'}: {got.stderr.strip()}")
    for name in names:
        if name not in got.stderr:
            failures.append(f"the refusal of {what} does not name {name}: {got.stderr.strip()}")


def change(bundle, file, key, value):
    path = bundle / file
    said = plistlib.loads(path.read_bytes())
    if value is None:
        said.pop(key, None)
    else:
        said[key] = value
    path.write_bytes(plistlib.dumps(said))


as_test = ("--identity", str(settings), "--signed")
expect("a whole Topo", product(TOPO), True, "--signed")
expect("a Topo signed for Production", product(TOPO, environment="Production"), True, "--signed")
expect("a whole Topo Test", product(TEST), True, *as_test)
expect("a Topo Test xcodebuild signed and nothing exported", product(TEST, environment=None), True, *as_test)
expect("a Topo Test signed for distribution, naming none", product(TEST, environment=None, debuggable=False), False, *as_test,
       names=["Topo.app is signed for CloudKit's Production", "TopoWatch.app is signed for CloudKit's Production"])
expect("its watch app alone", product(TEST) / "Watch/TopoWatch.app", True, *as_test, "--watch")
expect("a Topo as Topo Test", product(TOPO), False, *as_test)
expect("a Topo Test as Topo", product(TEST), False, "--signed")
expect("an unsigned Topo Test", product(TEST, signed=False), True, *as_test[:2])
expect("an unsigned Topo Test about to be installed", product(TEST, signed=False), False, *as_test, names=["no entitlements that read"])

for suffix, path in BUNDLES.items():
    name = pathlib.Path(path).name or "Topo.app"
    plists = {"CFBundleIdentifier": TOPO[0] + suffix, "CFBundleDisplayName": TOPO[1]}
    if suffix != ".assets":
        plists.update(TopoID=TOPO[0], TopoName=TOPO[1], TopoScheme=TOPO[2])
    if suffix in ("", ".watch"):
        plists["CFBundleIcons"] = {"CFBundlePrimaryIcon": {"CFBundleIconName": TOPO[3]}}
    for key, left in plists.items():
        for value in (left, None):
            app = product(TEST)
            change(app / path, "Info.plist", key, value)
            expect(f"{name} with {key} {value}", app, False, *as_test, names=[name, "icon" if key == "CFBundleIcons" else key])
    group = f"group.{TEST[0]}.watch" if suffix.startswith(".watch") else f"group.{TEST[0]}"
    released = group.replace(TEST[0], TOPO[0])
    signed = {"application-identifier": [f"{TEAM}.{TOPO[0]}{suffix}"], GROUPS: [[released], [group, released], None],
              KEYCHAIN: [[f"{TEAM}.{TOPO[0]}.connections"]]}
    if suffix == ".notice":
        # In no group: its own is as wrong as the released app's.
        signed[GROUPS] = [[group], [released]]
    if suffix == "":
        own = f"{TEAM}.{TEST[0]}"
        signed[KEYCHAIN] += [[own, f"{TEAM}.{TOPO[0]}.connections"], [own, f"{own}.connections", f"{TEAM}.{TOPO[0]}"],
                             [f"{own}.connections", own], [own], None]
    if suffix in ("", ".watch"):
        signed[CONTAINERS] = [["iCloud.zone.hexagon.topo"], ["iCloud.zone.hexagon.topo.test"], None]
        signed[ENVIRONMENT] = ["Production", ["Production", "Development"]]
    for key, values in signed.items():
        for value in values:
            app = product(TEST)
            change(app / path, "entitlements.plist", key, value)
            expect(f"{name} signed with {key} {value}", app, False, *as_test,
                   names=[name, "environment" if key == ENVIRONMENT else key])

    own = {"CFBundleURLName": TEST[0] + suffix, "CFBundleURLSchemes": [TEST[2]]}
    others = {"CFBundleURLName": TOPO[0] + suffix, "CFBundleURLSchemes": [TOPO[2]]}
    tasks = [f"{TEST[0]}.turn.*", f"{TEST[0]}.surfaces"]
    more = {"CFBundleURLTypes": [[others]], "BGTaskSchedulerPermittedIdentifiers": [[f"{TOPO[0]}.turn.*"]],
            "WKCompanionAppBundleIdentifier": [TOPO[0]]}
    if suffix in ("", ".watch"):
        more["CFBundleURLTypes"] += [[own, others], [{**own, "CFBundleURLSchemes": [TEST[2], TOPO[2]]}],
                                     [{**own, "CFBundleURLName": others["CFBundleURLName"]}], None]
    if suffix == "":
        more["BGTaskSchedulerPermittedIdentifiers"] += [tasks + [f"{TOPO[0]}.turn.*"], tasks[:1], None]
    if suffix == ".watch":
        more["WKCompanionAppBundleIdentifier"] += [None]
    for key, values in more.items():
        for value in values:
            app = product(TEST)
            change(app / path, "Info.plist", key, value)
            expect(f"{name} with {key} {value}", app, False, *as_test, names=[name, key])

app = product(TEST)
change(app / "Watch/TopoWatch.app", "Info.plist", "WKCompanionAppBundleIdentifier", TOPO[0])
expect("a watch app alone that belongs to the released app", app / "Watch/TopoWatch.app", False, *as_test, "--watch",
       names=["WKCompanionAppBundleIdentifier"])
for extra in ("PlugIns/Extra.appex", "Watch/TopoWatch.app/PlugIns/Extra.appex", "AppClips/Clip.app"):
    app = product(TEST)
    (app / extra).mkdir(parents=True)
    expect(f"a Topo Test with {extra}", app, False, *as_test, names=[extra])

for failure in failures:
    print("FAIL:", failure, file=sys.stderr)
sys.exit(1 if failures else 0)
PY
[ $? -eq 0 ] || exit 1
echo "check-identity.py: a whole Topo and a whole Topo Test pass as themselves alone, and one of the released app's names left in any bundle, plist or signature, or any environment but Development, is refused by name"
