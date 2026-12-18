#!/usr/bin/env bash
# The built app's Info.plist declares the background modes Topo needs, or iOS
# suspends the process: `remote-notification` for the silent push that wakes the
# primary, `audio` for a reply read aloud behind the lock. The setting they are
# declared by is not proof — `UIBackgroundModes` is not one of the keys Xcode
# generates from build settings, so a declaration in the wrong place reaches the
# project and no bundle. This reads the product.
#
# `UIFileSharingEnabled` and `LSSupportsOpeningDocumentsInPlace` are read the same way and for
# the same reason. They are what puts the memory's mirror folder in Files and lets an editor open
# it in place; neither is a key Xcode generates, and without them the app builds, runs and
# mirrors while the person can reach none of it.
#
# The version keys are read the same way and for the same reason: `CURRENT_PROJECT_VERSION` is
# passed on the command line for a TestFlight upload (docs/testflight.md), and a literal in the
# Info.plist would beat it silently, so every build would carry the same number.
#
# The usage strings of the permissions the phone's tools ask for are read the same way: iOS ends
# the process, uncatchably, when an app asks for Reminders, Calendars, Contacts, Location,
# HomeKit, Photos or Apple Music with no string saying why, and nothing shows it until the first
# call that asks.
# AlarmKit's is read beside them: without it AlarmKit schedules no alarm.
# `PHPhotoLibraryPreventAutomaticLimitedAccessAlert` is read beside them: without it a limited
# photo library puts the system's sheet for choosing more up at a tool's call.
#
# `NSLocalNetworkUsageDescription` is one of them: a control's request to a device on the home
# network is what asks for local network access. `NSAllowsArbitraryLoads` under
# `NSAppTransportSecurity` is read the same way as the URL scheme below: no setting generates it,
# and without it a control's request to a plain `http` URL fails at every press.
#
# HomeKit needs the `com.apple.developer.homekit` entitlement besides, which is read off the
# signature of a signed product. An unsigned product (the PR check's device build) carries no
# entitlements to read, and the script says so rather than passing it as checked.
#
# `CFBundleURLTypes` is read the same way and for the same reason: the widgets open `topo://`,
# no setting generates the key, and without it a tap on a widget's link opens nothing. The
# widget extension is read off the product too: `PlugIns/TopoWidgets.appex`, the one the widgets
# are, embedded in the app.
# The share extension likewise: `PlugIns/TopoShare.appex`, a share-services extension whose
# activation rule is the dictionary of the four things Topo takes, one of each. And the notices'
# extension: `PlugIns/TopoNotice.appex`, a notification content extension for `topo.notice`, the
# one category every notice is in, with a program that links UserNotificationsUI and a principal
# class.
#
# `BGTaskSchedulerPermittedIdentifiers` is read the same way and for the same reason: no setting
# generates it, and without `zone.hexagon.topo.turn.*` in it the continued-processing task a turn
# asks for is refused at registration, so every turn behind another app has the grace alone.
#
# The Background Assets keys are read the same way and for the same reason: `BAAppGroupID`,
# `BAHasManagedAssetPacks` and `BAUsesAppleHosting` are what make the system download the voice's
# Apple-hosted pack with the app, and no setting generates them. The downloader is read off the
# product beside them: `Extensions/TopoAssets.appex`, a background-asset downloader extension.
#
# The GPL's text is read off the product too: the iSH fork linked into the app is GPL, and its
# holders' App Store waiver (LICENSE.IOS) stands only while the app carries the licence's text.
# FluidAudio's LuxTTS lexicon is read the same way: the trait set that leaves it out is not proof
# that it is gone.
#
# The watch app embedded as the phone app's companion is read off the product too, and its copy
# is read as `--watch` reads one.
#
# With `--watch`, it reads the watch app instead: `PlugIns/TopoWatchWidgets.appex` embedded, a
# WidgetKit extension, since the complications are nothing without it; that `WKBackgroundModes`
# does not name `remote-notification`, which is iOS's value and not one watchOS takes (the
# `Surface` push wakes the watch with no mode declared, and App Store Connect refuses an archive
# whose watch declares it, 90362); and the topo URL scheme, which a whole watch widget's tap opens.
#
# Which Topo it is, in every bundle of it, is scripts/check-identity.py's to say, run from here with
# the same `--identity` and `--signed`: the released Topo unless `--identity` names another's
# settings (Distribution/TopoTest.xcconfig), and `--signed` fails a product whose entitlements do
# not read, for a script about to publish or install it.
#
#   scripts/check-built-plist.sh [--identity <xcconfig>] [--signed] <path to Topo.app> [expected CFBundleVersion]
#   scripts/check-built-plist.sh [--identity <xcconfig>] [--signed] --watch <path to TopoWatch.app>
set -euo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
which=()
id=zone.hexagon.topo
scheme=topo
while [ $# -gt 0 ]; do
    case "$1" in
        --identity)
            settings="${2:?usage: check-built-plist.sh --identity <xcconfig> <Topo.app>}"
            which+=(--identity "$settings")
            id="$(sed -nE 's/^TOPO_ID[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' "$settings")"
            scheme="$(sed -nE 's/^TOPO_SCHEME[[:space:]]*=[[:space:]]*([^[:space:]]+).*/\1/p' "$settings")"
            [ -n "$id" ] && [ -n "$scheme" ] || { echo "$settings names no TOPO_ID and TOPO_SCHEME" >&2; exit 1; }
            shift 2 ;;
        --signed) which+=(--signed); shift ;;
        *) break ;;
    esac
done

if [ "${1:-}" = --watch ]; then
    watch="${2:?usage: check-built-plist.sh --watch <TopoWatch.app>}"
    status=0
    extension="$watch/PlugIns/TopoWatchWidgets.appex/Info.plist"
    point="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - -- "$extension" 2>/dev/null || true)"
    if [ "$point" != com.apple.widgetkit-extension ]; then
        echo "$watch does not embed PlugIns/TopoWatchWidgets.appex as a WidgetKit extension (${point:-no extension}); there would be no complications" >&2
        status=1
    fi
    modes="$(plutil -extract WKBackgroundModes json -o - -- "$watch/Info.plist" 2>/dev/null || true)"
    case "$modes" in
        *'"remote-notification"'*)
            echo "$watch/Info.plist declares the 'remote-notification' background mode (WKBackgroundModes: $modes), which watchOS does not take; App Store Connect refuses the archive (90362)" >&2
            status=1
            ;;
    esac
    schemes="$(plutil -extract CFBundleURLTypes json -o - -- "$watch/Info.plist" 2>/dev/null || true)"
    case "$schemes" in
        *"\"CFBundleURLSchemes\":[\"$scheme\"]"*) ;;
        *)
            echo "$watch/Info.plist does not declare the $scheme URL scheme (CFBundleURLTypes: ${schemes:-absent}); a watch widget's tap would open nothing" >&2
            status=1
            ;;
    esac
    # An embedded copy is read with the phone app it is in.
    [ "${TOPO_WATCH_EMBEDDED:-}" = yes ] || "$here/check-identity.py" ${which[@]+"${which[@]}"} --watch "$watch" || status=1
    [ "$status" -eq 0 ] && echo "$watch embeds TopoWatchWidgets.appex, declares no remote-notification background mode${modes:+ (WKBackgroundModes $modes)} and the $scheme URL scheme"
    exit "$status"
fi

app="${1:?usage: check-built-plist.sh <Topo.app> [expected CFBundleVersion]}"
build="${2:-}"
plist="$app/Info.plist"

if [ ! -f "$plist" ]; then
    echo "no Info.plist in $app" >&2
    exit 1
fi

modes="$(plutil -extract UIBackgroundModes json -o - -- "$plist" 2>/dev/null || true)"
status=0
for mode in remote-notification audio fetch; do
    case "$modes" in
        *"\"$mode\""*) ;;
        *)
            echo "$app/Info.plist does not declare the '$mode' background mode (UIBackgroundModes: ${modes:-absent})" >&2
            status=1
            ;;
    esac
done
# `voip` is the mode a CallKit call is placed under. Topo places none, and a VoIP app is the kind
# App Review takes it for, so a product declaring it is refused.
case "$modes" in
    *'"voip"'*)
        echo "$app/Info.plist declares the 'voip' background mode, and Topo places no call (UIBackgroundModes: $modes)" >&2
        status=1
        ;;
esac

for key in UIFileSharingEnabled LSSupportsOpeningDocumentsInPlace; do
    value="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
    if [ "$value" != "true" ] && [ "$value" != "1" ]; then
        echo "$app/Info.plist does not set $key ( ${value:-absent} ); the vault would not appear in Files" >&2
        status=1
    fi
done

key=PHPhotoLibraryPreventAutomaticLimitedAccessAlert
value="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
if [ "$value" != "true" ] && [ "$value" != "1" ]; then
    echo "$app/Info.plist does not set $key ( ${value:-absent} ); a limited photo library would put the system's sheet up at a tool's call" >&2
    status=1
fi

# The voice's asset pack: without these the system never downloads it, and a TestFlight or App
# Store install has no voice.
value="$(plutil -extract BAAppGroupID raw -o - -- "$plist" 2>/dev/null || true)"
if [ "$value" != "group.$id" ]; then
    echo "$app/Info.plist does not set BAAppGroupID to group.$id ( ${value:-absent} ); the voice's asset pack would not download" >&2
    status=1
fi
for key in BAHasManagedAssetPacks BAUsesAppleHosting; do
    value="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
    if [ "$value" != "true" ] && [ "$value" != "1" ]; then
        echo "$app/Info.plist does not set $key ( ${value:-absent} ); the voice's asset pack would not download" >&2
        status=1
    fi
done
point="$(plutil -extract EXAppExtensionAttributes.EXExtensionPointIdentifier raw -o - -- "$app/Extensions/TopoAssets.appex/Info.plist" 2>/dev/null || true)"
if [ "$point" != com.apple.background-asset-downloader-extension ]; then
    echo "$app does not embed Extensions/TopoAssets.appex as a background-asset downloader (${point:-no extension}); the voice's asset pack would not download" >&2
    status=1
fi

# `topo activity`'s Live Activities: without the key the system refuses every start.
key=NSSupportsLiveActivities
value="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
if [ "$value" != "true" ] && [ "$value" != "1" ]; then
    echo "$app/Info.plist does not set $key ( ${value:-absent} ); the system would refuse every Live Activity" >&2
    status=1
fi

for key in NSRemindersFullAccessUsageDescription NSCalendarsFullAccessUsageDescription \
           NSContactsUsageDescription NSLocationWhenInUseUsageDescription NSHomeKitUsageDescription \
           NSLocalNetworkUsageDescription NSPhotoLibraryUsageDescription NSPhotoLibraryAddUsageDescription \
           NSAppleMusicUsageDescription NSAlarmKitUsageDescription; do
    value="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
    if [ -z "${value//[[:space:]]/}" ]; then
        if [ "$key" = NSAlarmKitUsageDescription ]; then
            echo "$app/Info.plist has no $key; AlarmKit would schedule no alarm" >&2
        else
            echo "$app/Info.plist has no $key; the first tool call that asks for it would end the app" >&2
        fi
        status=1
    fi
done

entitlements="entitlements not read: the product is unsigned"
if codesign -d "$app" >/dev/null 2>&1; then
    signed="$(mktemp)"
    codesign -d --entitlements - --xml "$app" > "$signed" 2>/dev/null || true
    # PlistBuddy, since plutil reads the dots of an entitlement's name as a key path.
    if [ "$(/usr/libexec/PlistBuddy -c "Print :com.apple.developer.homekit" "$signed" 2>/dev/null || true)" != "true" ]; then
        echo "$app is signed without the com.apple.developer.homekit entitlement; the first topo home call would fail" >&2
        status=1
    fi
    rm -f "$signed"
    entitlements="the HomeKit entitlement"
fi

schemes="$(plutil -extract CFBundleURLTypes json -o - -- "$plist" 2>/dev/null || true)"
case "$schemes" in
    *"\"CFBundleURLSchemes\":[\"$scheme\"]"*) ;;
    *)
        echo "$app/Info.plist does not declare the $scheme URL scheme (CFBundleURLTypes: ${schemes:-absent}); a widget's link would open nothing" >&2
        status=1
        ;;
esac

loads="$(plutil -extract NSAppTransportSecurity.NSAllowsArbitraryLoads raw -o - -- "$plist" 2>/dev/null || true)"
if [ "$loads" != "true" ] && [ "$loads" != "1" ]; then
    echo "$app/Info.plist does not set NSAppTransportSecurity's NSAllowsArbitraryLoads ( ${loads:-absent} ); a control's request to an http URL would fail" >&2
    status=1
fi

permitted="$(plutil -extract BGTaskSchedulerPermittedIdentifiers json -o - -- "$plist" 2>/dev/null || true)"
case "$permitted" in
    *"\"$id.turn.*\""*) ;;
    *)
        echo "$app/Info.plist does not permit $id.turn.* (BGTaskSchedulerPermittedIdentifiers: ${permitted:-absent}); a turn behind another app would have the grace alone" >&2
        status=1
        ;;
esac
case "$permitted" in
    *"\"$id.surfaces\""*) ;;
    *)
        echo "$app/Info.plist does not permit $id.surfaces (BGTaskSchedulerPermittedIdentifiers: ${permitted:-absent}); widgets written on another device would be read only on the push and in front" >&2
        status=1
        ;;
esac

if [ ! -f "$app/PlugIns/TopoWidgets.appex/Info.plist" ]; then
    echo "$app does not embed PlugIns/TopoWidgets.appex; there would be no widgets" >&2
    status=1
fi

# The screen share's broadcast extension: one that takes sample buffers, with a program and a
# principal class, and, where the product is signed, the app group its stills are kept in.
broadcast="$app/PlugIns/TopoBroadcast.appex"
point="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - -- "$broadcast/Info.plist" 2>/dev/null || true)"
if [ "$point" != "com.apple.broadcast-services-upload" ]; then
    echo "$app does not embed PlugIns/TopoBroadcast.appex as a broadcast upload extension (${point:-no extension}); the screen could not be shared with Topo" >&2
    status=1
else
    mode="$(plutil -extract NSExtension.RPBroadcastProcessMode raw -o - -- "$broadcast/Info.plist" 2>/dev/null || true)"
    if [ "$mode" != "RPBroadcastProcessModeSampleBuffer" ]; then
        echo "TopoBroadcast.appex's RPBroadcastProcessMode is '${mode:-absent}', not RPBroadcastProcessModeSampleBuffer; it would be handed no frames" >&2
        status=1
    fi
    program="$(plutil -extract CFBundleExecutable raw -o - -- "$broadcast/Info.plist" 2>/dev/null || true)"
    if [ -z "$program" ] || [ ! -x "$broadcast/$program" ]; then
        echo "TopoBroadcast.appex has no executable named by its CFBundleExecutable ('${program:-absent}'); a share would not start" >&2
        status=1
    fi
    principal="$(plutil -extract NSExtension.NSExtensionPrincipalClass raw -o - -- "$broadcast/Info.plist" 2>/dev/null || true)"
    if [ -z "$principal" ]; then
        echo "TopoBroadcast.appex names no NSExtensionPrincipalClass; a share would have no handler" >&2
        status=1
    fi
    if codesign -d "$broadcast" >/dev/null 2>&1; then
        granted="$(mktemp)"
        codesign -d --entitlements - --xml "$broadcast" > "$granted" 2>/dev/null || true
        if ! /usr/libexec/PlistBuddy -c "Print :com.apple.security.application-groups" "$granted" 2>/dev/null \
            | sed 's/^[[:space:]]*//' | grep -qxF "group.$id"; then
            echo "TopoBroadcast.appex is signed without the group.$id app group; it would refuse every share as signed out" >&2
            status=1
        fi
        rm -f "$granted"
    fi
fi

# The share extension, and that it takes only what it names: a predicate in place of the
# dictionary would put Topo in every share sheet for everything.
share="$app/PlugIns/TopoShare.appex/Info.plist"
point="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - -- "$share" 2>/dev/null || true)"
if [ "$point" != "com.apple.share-services" ]; then
    echo "$app does not embed PlugIns/TopoShare.appex as a share extension (${point:-no extension}); Topo would be in no share sheet" >&2
    status=1
else
    # A plist with no program beside it is an extension the system lists and cannot run.
    program="$(plutil -extract CFBundleExecutable raw -o - -- "$share" 2>/dev/null || true)"
    if [ -z "$program" ] || [ ! -x "$app/PlugIns/TopoShare.appex/$program" ]; then
        echo "TopoShare.appex has no executable named by its CFBundleExecutable ('${program:-absent}'); the sheet would not open" >&2
        status=1
    fi
    principal="$(plutil -extract NSExtension.NSExtensionPrincipalClass raw -o - -- "$share" 2>/dev/null || true)"
    if [ -z "$principal" ]; then
        echo "TopoShare.appex names no NSExtensionPrincipalClass; the sheet would have no view controller" >&2
        status=1
    fi
    # Signed, it is read for the app group: without it the sheet finds no store and takes nothing.
    if codesign -d "$app/PlugIns/TopoShare.appex" >/dev/null 2>&1; then
        granted="$(mktemp)"
        codesign -d --entitlements - --xml "$app/PlugIns/TopoShare.appex" > "$granted" 2>/dev/null || true
        if ! /usr/libexec/PlistBuddy -c "Print :com.apple.security.application-groups" "$granted" 2>/dev/null \
            | sed 's/^[[:space:]]*//' | grep -qxF "group.$id"; then
            echo "TopoShare.appex is signed without the group.$id app group; the sheet would say to sign in, always" >&2
            status=1
        fi
        rm -f "$granted"
    fi
    rule="NSExtension.NSExtensionAttributes.NSExtensionActivationRule"
    if [ "$(plutil -extract "$rule" raw -o - -- "$share" 2>/dev/null | sort | tr '\n' ' ')" != "NSExtensionActivationSupportsFileWithMaxCount NSExtensionActivationSupportsImageWithMaxCount NSExtensionActivationSupportsText NSExtensionActivationSupportsWebURLWithMaxCount " ]; then
        echo "TopoShare.appex's NSExtensionActivationRule is not the dictionary of the four things Topo takes" >&2
        status=1
    fi
    text="$(plutil -extract "$rule.NSExtensionActivationSupportsText" raw -o - -- "$share" 2>/dev/null || true)"
    if [ "$text" != "true" ]; then
        echo "TopoShare.appex's NSExtensionActivationSupportsText is '${text:-absent}', not true; Topo would not be offered text" >&2
        status=1
    fi
    for key in NSExtensionActivationSupportsFileWithMaxCount NSExtensionActivationSupportsImageWithMaxCount \
               NSExtensionActivationSupportsWebURLWithMaxCount; do
        count="$(plutil -extract "$rule.$key" raw -o - -- "$share" 2>/dev/null || true)"
        if [ "$count" != "1" ]; then
            echo "TopoShare.appex's $key is '${count:-absent}', not 1; Topo takes one thing a share" >&2
            status=1
        fi
    done
fi

# The notices' extension: without it, or for another category, a notice pressed open shows no
# buttons at all, since the category carries none of its own.
notice="$app/PlugIns/TopoNotice.appex/Info.plist"
point="$(plutil -extract NSExtension.NSExtensionPointIdentifier raw -o - -- "$notice" 2>/dev/null || true)"
if [ "$point" != "com.apple.usernotifications.content-extension" ]; then
    echo "$app does not embed PlugIns/TopoNotice.appex as a notification content extension (${point:-no extension}); a notice would show no buttons" >&2
    status=1
else
    program="$(plutil -extract CFBundleExecutable raw -o - -- "$notice" 2>/dev/null || true)"
    if [ -z "$program" ] || [ ! -x "$app/PlugIns/TopoNotice.appex/$program" ]; then
        echo "TopoNotice.appex has no executable named by its CFBundleExecutable ('${program:-absent}'); a notice would show no buttons" >&2
        status=1
    # A content extension's context class is UserNotificationsUI's, and `import` alone does not
    # link it: without it the system's extension host stops the extension as it starts, and a
    # notice pressed open shows the plain notification with no buttons. A debug build's program
    # is a stub whose libraries are its `.debug.dylib`'s.
    elif ! { otool -L "$app/PlugIns/TopoNotice.appex/$program"
             [ ! -f "$app/PlugIns/TopoNotice.appex/$program.debug.dylib" ] \
                 || otool -L "$app/PlugIns/TopoNotice.appex/$program.debug.dylib"; } 2>/dev/null \
        | grep -q '/UserNotificationsUI.framework/UserNotificationsUI '; then
        echo "TopoNotice.appex's program does not link UserNotificationsUI; the extension would stop as it starts and a notice show no buttons" >&2
        status=1
    fi
    principal="$(plutil -extract NSExtension.NSExtensionPrincipalClass raw -o - -- "$notice" 2>/dev/null || true)"
    if [ -z "$principal" ]; then
        echo "TopoNotice.appex names no NSExtensionPrincipalClass; a notice would have no interface to set its buttons" >&2
        status=1
    fi
    category="$(plutil -extract NSExtension.NSExtensionAttributes.UNNotificationExtensionCategory raw -o - -- "$notice" 2>/dev/null || true)"
    if [ "$category" != "topo.notice" ]; then
        echo "TopoNotice.appex's UNNotificationExtensionCategory is '${category:-absent}', not topo.notice; a notice would show no buttons" >&2
        status=1
    fi
fi

# The Shortcuts actions, which reach the Shortcuts app only through the metadata the build
# extracts: an intent the extraction skipped compiles and is offered nowhere.
actions="$app/Metadata.appintents/extract.actionsdata"
# Each action by name, whether it brings Topo forward, and that it asks for an unlocked phone
# (authenticationPolicy 1): a prompt is words from whoever holds the phone.
for action in AskTopoIntent:true FollowUpIntent:false QuickTaskIntent:false; do
    intent="${action%%:*}"
    opens="${action##*:}"
    if [ "$(plutil -extract "actions.$intent.identifier" raw -o - -- "$actions" 2>/dev/null || true)" != "$intent" ]; then
        echo "$app's App Intents metadata does not name $intent; Shortcuts would not offer it" >&2
        status=1
        continue
    fi
    got="$(plutil -extract "actions.$intent.openAppWhenRun" raw -o - -- "$actions" 2>/dev/null || true)"
    if [ "$got" != "$opens" ]; then
        echo "$app's App Intents metadata has $intent's openAppWhenRun as '${got:-absent}', not $opens" >&2
        status=1
    fi
    policy="$(plutil -extract "actions.$intent.authenticationPolicy" raw -o - -- "$actions" 2>/dev/null || true)"
    if [ "$policy" != "1" ]; then
        echo "$app's App Intents metadata has $intent's authenticationPolicy as '${policy:-absent}', not 1 (requires authentication); it would run on a locked phone" >&2
        status=1
    fi
done
# The timer's intents, which AlarmKit and the countdown's buttons run by name: a press of one the
# extraction skipped reaches nothing.
for intent in TimerPressIntent TimerControlIntent; do
    if [ "$(plutil -extract "actions.$intent.identifier" raw -o - -- "$actions" 2>/dev/null || true)" != "$intent" ]; then
        echo "$app's App Intents metadata does not name $intent; a timer's button would run nothing" >&2
        status=1
    fi
done
# One App Shortcut for each, and no two for one action.
offered="$(plutil -extract autoShortcuts json -o - -- "$actions" 2>/dev/null | tr ',{}' '\n\n\n' | sed -n 's/.*"actionIdentifier":"\([A-Za-z]*\)".*/\1/p' | sort | tr '\n' ' ')"
if [ "$offered" != "AskTopoIntent FollowUpIntent QuickTaskIntent " ]; then
    echo "$app's App Intents metadata offers '${offered:-no}' as App Shortcuts, not one for each of the three actions" >&2
    status=1
fi

if ! head -2 "$app/LICENSE" 2>/dev/null | grep -q "GNU GENERAL PUBLIC LICENSE" \
    || ! head -2 "$app/LICENSE" | grep -q "Version 3"; then
    echo "$app has no LICENSE carrying the GPL-3.0's text; the iSH fork's App Store waiver needs it" >&2
    status=1
fi

# FluidAudio's LuxTTS lexicon is espeak-ng's output, GPL-3.0 with no App Store waiver, and it is
# part of the package's `TTS` trait, which project.yml leaves out; anywhere in the app is a
# failure, so a trait set that brings it back is caught.
luxtts="$(find "$app" -name 'luxtts_*' -print 2>/dev/null | head -3)"
if [ -n "$luxtts" ]; then
    echo "$app carries FluidAudio's LuxTTS lexicon ($(echo "$luxtts" | tr '\n' ' ')); FluidAudio's TTS trait is back in project.yml" >&2
    status=1
fi

# The watch app rides inside the phone app as its companion (`Watch/TopoWatch.app`): without it
# installing Topo offers nothing in the Watch app. The phone's own id is what makes it a companion,
# and the watch refuses one whose versions are not the phone app's; it runs on its own as well,
# since it reads CloudKit itself. The embedded copy is then read as `--watch` reads a watch app.
watch="$app/Watch/TopoWatch.app"
if [ ! -f "$watch/Info.plist" ]; then
    echo "$app does not embed Watch/TopoWatch.app; installing Topo would offer no watch app" >&2
    status=1
else
    host="$(plutil -extract CFBundleIdentifier raw -o - -- "$plist" 2>/dev/null || true)"
    companion="$(plutil -extract WKCompanionAppBundleIdentifier raw -o - -- "$watch/Info.plist" 2>/dev/null || true)"
    if [ -z "$host" ] || [ "$companion" != "$host" ]; then
        echo "$watch/Info.plist names WKCompanionAppBundleIdentifier '${companion:-absent}', not the phone app's '${host:-absent}'" >&2
        status=1
    fi
    only="$(plutil -extract WKWatchOnly raw -o - -- "$watch/Info.plist" 2>/dev/null || true)"
    if [ "$only" = true ] || [ "$only" = 1 ]; then
        echo "$watch/Info.plist sets WKWatchOnly; a watch-only app is no companion" >&2
        status=1
    fi
    independent="$(plutil -extract WKRunsIndependentlyOfCompanionApp raw -o - -- "$watch/Info.plist" 2>/dev/null || true)"
    if [ "$independent" != true ] && [ "$independent" != 1 ]; then
        echo "$watch/Info.plist does not set WKRunsIndependentlyOfCompanionApp ( ${independent:-absent} ); the watch would wait on the phone" >&2
        status=1
    fi
    for key in CFBundleShortVersionString CFBundleVersion; do
        mine="$(plutil -extract "$key" raw -o - -- "$plist" 2>/dev/null || true)"
        theirs="$(plutil -extract "$key" raw -o - -- "$watch/Info.plist" 2>/dev/null || true)"
        if [ -z "$mine" ] || [ "$theirs" != "$mine" ]; then
            echo "$watch/Info.plist has $key '${theirs:-absent}', not the phone app's '${mine:-absent}'" >&2
            status=1
        fi
    done
    TOPO_WATCH_EMBEDDED=yes "$0" ${which[@]+"${which[@]}"} --watch "$watch" >/dev/null || status=1
fi

"$here/check-identity.py" ${which[@]+"${which[@]}"} "$app" || status=1

if [ -n "$build" ]; then
    got="$(plutil -extract CFBundleVersion raw -o - -- "$plist" 2>/dev/null || true)"
    if [ "$got" != "$build" ]; then
        echo "$app/Info.plist has CFBundleVersion '${got:-absent}', not the '$build' the build was given" >&2
        status=1
    fi
fi

[ "$status" -eq 0 ] && echo "$app declares UIBackgroundModes $modes, UIFileSharingEnabled and LSSupportsOpeningDocumentsInPlace, the tools' nine usage strings, the $scheme URL scheme, NSAllowsArbitraryLoads, the turn's continued-processing task and the surfaces' refresh, the voice's asset-pack keys, $entitlements, embeds TopoWidgets.appex, TopoShare.appex, TopoNotice.appex for topo.notice, TopoAssets.appex and TopoWatch.app as its companion, carries the GPL's text${build:+, CFBundleVersion $build}"
exit "$status"
