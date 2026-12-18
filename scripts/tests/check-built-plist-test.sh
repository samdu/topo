#!/usr/bin/env bash
# scripts/check-built-plist.sh against hand-made products: one carrying everything passes, and one
# missing, or carrying an empty, usage string for each permission the phone's tools ask for fails,
# naming the key; so does one without the topo URL scheme, the turn's continued-processing identifier, the key that keeps the limited photo library's sheet down, NSAllowsArbitraryLoads, the widget extension, the broadcast extension as one that takes sample buffers and has a program and a principal class, or the share extension with its program, its principal class and its rule of four things, one of each, or the notices' extension for topo.notice with its principal class and a program that links UserNotificationsUI; nor one whose share extension is signed without the app group, nor one carrying FluidAudio's LuxTTS lexicon in any bundle, nor one without the Background Assets keys or the asset-pack downloader. A product signed (ad hoc) without the HomeKit entitlement fails, one signed with
# it passes, and an unsigned one passes saying its entitlements were not read. macOS only
# (plutil, codesign).
#
#   scripts/tests/check-built-plist-test.sh
set -euo pipefail

here="$(cd "$(dirname "$0")/.." && pwd)"
check="$here/check-built-plist.sh"
work="$(mktemp -d)"
trap 'rm -rf "$work"' EXIT

# The notices' extension's program: one that does nothing and links a library under
# UserNotificationsUI's install name, which is all the check reads of it (`otool -L`).
# cc is the developer tools'; without them it is a stub that answers with a dialog on the Mac's
# screen, so it is not run there.
xcode-select -p >/dev/null 2>&1 || { echo "check-built-plist-test.sh: needs the developer tools for cc and otool (xcode-select --install)" >&2; exit 1; }
mkdir "$work/notice-program"
printf 'void topo_notice_stub(void) {}\n' | cc -x c -dynamiclib \
    -install_name /System/Library/Frameworks/UserNotificationsUI.framework/UserNotificationsUI \
    -o "$work/notice-program/UserNotificationsUI.dylib" -
printf 'int main(void) { return 0; }\n' | cc -x c -o "$work/notice-program/TopoNotice" - -x none "$work/notice-program/UserNotificationsUI.dylib"

keys=(NSRemindersFullAccessUsageDescription NSCalendarsFullAccessUsageDescription
      NSContactsUsageDescription NSLocationWhenInUseUsageDescription NSHomeKitUsageDescription
      NSLocalNetworkUsageDescription NSPhotoLibraryUsageDescription NSPhotoLibraryAddUsageDescription
      NSAppleMusicUsageDescription NSAlarmKitUsageDescription)

# What every bundle says of which Topo it is (scripts/check-identity.py): its ID's suffix, then the
# file. The keys a fixture has already are left as they are.
identify() {
    local suffix="$1" plist="$2"
    plutil -replace CFBundleIdentifier -string "zone.hexagon.topo$suffix" "$plist"
    plutil -replace CFBundleDisplayName -string Topo "$plist"
    plutil -replace TopoID -string zone.hexagon.topo "$plist"
    plutil -replace TopoName -string Topo "$plist"
    plutil -replace TopoScheme -string topo "$plist"
    case "$suffix" in
        ""|.watch) plutil -replace CFBundleIcons -json '{"CFBundlePrimaryIcon":{"CFBundleIconName":"AppIcon"}}' "$plist" ;;
    esac
}

make_watch() {
    local watch="$1"
    mkdir -p "$watch/PlugIns/TopoWatchWidgets.appex"
    plutil -create xml1 "$watch/Info.plist"
    plutil -insert CFBundleURLTypes -json '[{"CFBundleURLName":"zone.hexagon.topo.watch","CFBundleURLSchemes":["topo"]}]' "$watch/Info.plist"
    plutil -insert WKCompanionAppBundleIdentifier -string zone.hexagon.topo "$watch/Info.plist"
    plutil -create xml1 "$watch/PlugIns/TopoWatchWidgets.appex/Info.plist"
    plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.widgetkit-extension"}' \
        "$watch/PlugIns/TopoWatchWidgets.appex/Info.plist"
    identify .watch "$watch/Info.plist"
    identify .watch.widgets "$watch/PlugIns/TopoWatchWidgets.appex/Info.plist"
}

# A product with everything the check reads, the watch app embedded as its companion.
make_app() {
    local app="$1" usage
    mkdir -p "$app"
    plutil -create xml1 "$app/Info.plist"
    plutil -insert UIBackgroundModes -json '["remote-notification","audio","fetch"]' "$app/Info.plist"
    plutil -insert UIFileSharingEnabled -bool YES "$app/Info.plist"
    plutil -insert LSSupportsOpeningDocumentsInPlace -bool YES "$app/Info.plist"
    plutil -insert PHPhotoLibraryPreventAutomaticLimitedAccessAlert -bool YES "$app/Info.plist"
    plutil -insert NSSupportsLiveActivities -bool YES "$app/Info.plist"
    plutil -insert CFBundleVersion -string 7 "$app/Info.plist"
    plutil -insert CFBundleShortVersionString -string 0.1 "$app/Info.plist"
    plutil -insert CFBundleIdentifier -string zone.hexagon.topo "$app/Info.plist"
    make_watch "$app/Watch/TopoWatch.app"
    plutil -insert CFBundleVersion -string 7 "$app/Watch/TopoWatch.app/Info.plist"
    plutil -insert CFBundleShortVersionString -string 0.1 "$app/Watch/TopoWatch.app/Info.plist"
    plutil -insert WKRunsIndependentlyOfCompanionApp -bool YES "$app/Watch/TopoWatch.app/Info.plist"
    for usage in "${keys[@]}"; do
        plutil -insert "$usage" -string "Topo uses this when you ask it to." "$app/Info.plist"
    done
    plutil -insert NSAppTransportSecurity -json '{"NSAllowsArbitraryLoads":true}' "$app/Info.plist"
    plutil -insert CFBundleURLTypes -json '[{"CFBundleURLName":"zone.hexagon.topo","CFBundleURLSchemes":["topo"]}]' "$app/Info.plist"
    plutil -insert BGTaskSchedulerPermittedIdentifiers -json '["zone.hexagon.topo.turn.*","zone.hexagon.topo.surfaces"]' "$app/Info.plist"
    plutil -insert BAAppGroupID -string group.zone.hexagon.topo "$app/Info.plist"
    plutil -insert BAHasManagedAssetPacks -bool YES "$app/Info.plist"
    plutil -insert BAUsesAppleHosting -bool YES "$app/Info.plist"
    mkdir -p "$app/Extensions/TopoAssets.appex"
    plutil -create xml1 "$app/Extensions/TopoAssets.appex/Info.plist"
    plutil -insert EXAppExtensionAttributes -json '{"EXExtensionPointIdentifier":"com.apple.background-asset-downloader-extension"}' \
        "$app/Extensions/TopoAssets.appex/Info.plist"
    mkdir -p "$app/PlugIns/TopoWidgets.appex"
    plutil -create xml1 "$app/PlugIns/TopoWidgets.appex/Info.plist"
    mkdir -p "$app/PlugIns/TopoBroadcast.appex"
    plutil -create xml1 "$app/PlugIns/TopoBroadcast.appex/Info.plist"
    # A program with no signature: a copy of a system one carries Apple's.
    cp /usr/bin/true "$app/PlugIns/TopoBroadcast.appex/TopoBroadcast"
    codesign --remove-signature "$app/PlugIns/TopoBroadcast.appex/TopoBroadcast"
    plutil -insert CFBundleExecutable -string TopoBroadcast "$app/PlugIns/TopoBroadcast.appex/Info.plist"
    plutil -insert CFBundleIdentifier -string zone.hexagon.topo.broadcast "$app/PlugIns/TopoBroadcast.appex/Info.plist"
    plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.broadcast-services-upload","NSExtensionPrincipalClass":"TopoBroadcast.SampleHandler","RPBroadcastProcessMode":"RPBroadcastProcessModeSampleBuffer"}' "$app/PlugIns/TopoBroadcast.appex/Info.plist"
    mkdir -p "$app/PlugIns/TopoShare.appex"
    plutil -create xml1 "$app/PlugIns/TopoShare.appex/Info.plist"
    # A program with no signature: a copy of a system one carries Apple's.
    cp /usr/bin/true "$app/PlugIns/TopoShare.appex/TopoShare"
    codesign --remove-signature "$app/PlugIns/TopoShare.appex/TopoShare"
    plutil -insert CFBundleExecutable -string TopoShare "$app/PlugIns/TopoShare.appex/Info.plist"
    plutil -insert CFBundleIdentifier -string zone.hexagon.topo.share "$app/PlugIns/TopoShare.appex/Info.plist"
    plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.share-services","NSExtensionPrincipalClass":"TopoShare.ShareViewController","NSExtensionAttributes":{"NSExtensionActivationRule":{"NSExtensionActivationSupportsText":true,"NSExtensionActivationSupportsWebURLWithMaxCount":1,"NSExtensionActivationSupportsImageWithMaxCount":1,"NSExtensionActivationSupportsFileWithMaxCount":1}}}' "$app/PlugIns/TopoShare.appex/Info.plist"
    mkdir -p "$app/PlugIns/TopoNotice.appex"
    plutil -create xml1 "$app/PlugIns/TopoNotice.appex/Info.plist"
    # A program that links UserNotificationsUI, as the extension's must (`notice_program`).
    cp "$work/notice-program/TopoNotice" "$app/PlugIns/TopoNotice.appex/TopoNotice"
    plutil -insert CFBundleExecutable -string TopoNotice "$app/PlugIns/TopoNotice.appex/Info.plist"
    plutil -insert CFBundleIdentifier -string zone.hexagon.topo.notice "$app/PlugIns/TopoNotice.appex/Info.plist"
    plutil -insert NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.usernotifications.content-extension","NSExtensionPrincipalClass":"TopoNotice.NoticeViewController","NSExtensionAttributes":{"UNNotificationExtensionCategory":"topo.notice","UNNotificationExtensionInitialContentSizeRatio":0.01}}' "$app/PlugIns/TopoNotice.appex/Info.plist"
    identify "" "$app/Info.plist"
    identify .widgets "$app/PlugIns/TopoWidgets.appex/Info.plist"
    identify .broadcast "$app/PlugIns/TopoBroadcast.appex/Info.plist"
    identify .share "$app/PlugIns/TopoShare.appex/Info.plist"
    identify .notice "$app/PlugIns/TopoNotice.appex/Info.plist"
    identify .assets "$app/Extensions/TopoAssets.appex/Info.plist"
    mkdir -p "$app/Metadata.appintents"
    printf '%s' '{"actions":{"AskTopoIntent":{"identifier":"AskTopoIntent","openAppWhenRun":true,"authenticationPolicy":1},"FollowUpIntent":{"identifier":"FollowUpIntent","openAppWhenRun":false,"authenticationPolicy":1},"QuickTaskIntent":{"identifier":"QuickTaskIntent","openAppWhenRun":false,"authenticationPolicy":1},"TimerPressIntent":{"identifier":"TimerPressIntent"},"TimerControlIntent":{"identifier":"TimerControlIntent"}},"autoShortcuts":[{"actionIdentifier":"AskTopoIntent"},{"actionIdentifier":"FollowUpIntent"},{"actionIdentifier":"QuickTaskIntent"}]}' \
        > "$app/Metadata.appintents/extract.actionsdata"
    printf '                    GNU GENERAL PUBLIC LICENSE\n                       Version 3, 29 June 2007\n' > "$app/LICENSE"
}

failures=0
fail() { echo "FAIL: $*" >&2; failures=$((failures + 1)); }

make_app "$work/whole/Topo.app"
"$check" "$work/whole/Topo.app" 7 >/dev/null 2>&1 || fail "a whole product was refused"

for key in "${keys[@]}"; do
    make_app "$work/no-$key/Topo.app"
    plutil -remove "$key" "$work/no-$key/Topo.app/Info.plist"
    if errors="$("$check" "$work/no-$key/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product without $key passed"
    elif [[ "$errors" != *"$key"* ]]; then
        fail "the refusal of a product without $key does not name it: $errors"
    fi

    for blank in "" " " $'\t' $' \n\t'; do
        make_app "$work/blank-$key/Topo.app"
        plutil -replace "$key" -string "$blank" "$work/blank-$key/Topo.app/Info.plist"
        if "$check" "$work/blank-$key/Topo.app" >/dev/null 2>&1; then
            fail "a product with $key of only whitespace ($(printf %q "$blank")) passed"
        fi
        rm -rf "$work/blank-$key"
    done
done

make_app "$work/no-alert/Topo.app"
plutil -remove PHPhotoLibraryPreventAutomaticLimitedAccessAlert "$work/no-alert/Topo.app/Info.plist"
if errors="$("$check" "$work/no-alert/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product that lets the limited library's sheet come up passed"
elif [[ "$errors" != *"PHPhotoLibraryPreventAutomaticLimitedAccessAlert"* ]]; then
    fail "the refusal of a product that lets the limited library's sheet come up does not name the key: $errors"
fi

make_app "$work/no-activities/Topo.app"
plutil -remove NSSupportsLiveActivities "$work/no-activities/Topo.app/Info.plist"
if errors="$("$check" "$work/no-activities/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product the system would refuse every Live Activity of passed"
elif [[ "$errors" != *"NSSupportsLiveActivities"* ]]; then
    fail "the refusal of a product with no Live Activities does not name the key: $errors"
fi

for permitted in absent '["zone.hexagon.topo.other.*"]'; do
    make_app "$work/no-turn/Topo.app"
    if [ "$permitted" = absent ]; then
        plutil -remove BGTaskSchedulerPermittedIdentifiers "$work/no-turn/Topo.app/Info.plist"
    else
        plutil -replace BGTaskSchedulerPermittedIdentifiers -json "$permitted" "$work/no-turn/Topo.app/Info.plist"
    fi
    if errors="$("$check" "$work/no-turn/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose permitted identifiers are $permitted passed"
    elif [[ "$errors" != *"zone.hexagon.topo.turn.*"* ]]; then
        fail "the refusal of a product without the turn's identifier does not name it: $errors"
    fi
    rm -rf "$work/no-turn"
done

for key in BAAppGroupID BAHasManagedAssetPacks BAUsesAppleHosting; do
    make_app "$work/no-$key/Topo.app"
    plutil -remove "$key" "$work/no-$key/Topo.app/Info.plist"
    if errors="$("$check" "$work/no-$key/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product without $key passed"
    elif [[ "$errors" != *"$key"* ]]; then
        fail "the refusal of a product without $key does not name it: $errors"
    fi
    rm -rf "$work/no-$key"
done
make_app "$work/other-group/Topo.app"
plutil -replace BAAppGroupID -string group.zone.hexagon.other "$work/other-group/Topo.app/Info.plist"
if "$check" "$work/other-group/Topo.app" >/dev/null 2>&1; then
    fail "a product naming another app group for its asset packs passed"
fi
make_app "$work/no-assets/Topo.app"
rm -rf "$work/no-assets/Topo.app/Extensions"
if errors="$("$check" "$work/no-assets/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without the asset-pack downloader passed"
elif [[ "$errors" != *"TopoAssets.appex"* ]]; then
    fail "the refusal of a product without the asset-pack downloader does not name it: $errors"
fi

make_app "$work/no-scheme/Topo.app"
plutil -remove CFBundleURLTypes "$work/no-scheme/Topo.app/Info.plist"
if errors="$("$check" "$work/no-scheme/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without the topo URL scheme passed"
elif [[ "$errors" != *"CFBundleURLTypes"* ]]; then
    fail "the refusal of a product without the topo URL scheme does not name it: $errors"
fi

make_app "$work/no-loads/Topo.app"
plutil -remove NSAppTransportSecurity "$work/no-loads/Topo.app/Info.plist"
if errors="$("$check" "$work/no-loads/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without NSAllowsArbitraryLoads passed"
elif [[ "$errors" != *"NSAllowsArbitraryLoads"* ]]; then
    fail "the refusal of a product without NSAllowsArbitraryLoads does not name it: $errors"
fi

make_app "$work/no-widgets/Topo.app"
rm -rf "$work/no-widgets/Topo.app/PlugIns"
if errors="$("$check" "$work/no-widgets/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without TopoWidgets.appex passed"
elif [[ "$errors" != *"TopoWidgets.appex"* ]]; then
    fail "the refusal of a product without TopoWidgets.appex does not name it: $errors"
fi

# The broadcast extension: absent, of another kind, handed no sample buffers, or with no program
# or no class to handle a share.
bplist="PlugIns/TopoBroadcast.appex/Info.plist"
make_app "$work/no-broadcast/Topo.app"
rm -r "$work/no-broadcast/Topo.app/PlugIns/TopoBroadcast.appex"
make_app "$work/broadcast-kind/Topo.app"
plutil -replace NSExtension.NSExtensionPointIdentifier -string com.apple.broadcast-services-setupui "$work/broadcast-kind/Topo.app/$bplist"
make_app "$work/broadcast-mode/Topo.app"
plutil -replace NSExtension.RPBroadcastProcessMode -string RPBroadcastProcessModeMP4Clip "$work/broadcast-mode/Topo.app/$bplist"
make_app "$work/broadcast-no-program/Topo.app"
rm "$work/broadcast-no-program/Topo.app/PlugIns/TopoBroadcast.appex/TopoBroadcast"
make_app "$work/broadcast-no-principal/Topo.app"
plutil -remove NSExtension.NSExtensionPrincipalClass "$work/broadcast-no-principal/Topo.app/$bplist"
for case in no-broadcast broadcast-kind broadcast-mode broadcast-no-program broadcast-no-principal; do
    if errors="$("$check" "$work/$case/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose broadcast extension is wrong ($case) passed"
    elif [[ "$errors" != *"TopoBroadcast.appex"* ]]; then
        fail "the refusal of $case does not name TopoBroadcast.appex: $errors"
    fi
done

# A product declaring the voip background mode: Topo places no call.
make_app "$work/voip/Topo.app"
plutil -replace UIBackgroundModes -json '["remote-notification","audio","fetch","voip"]' "$work/voip/Topo.app/Info.plist"
if errors="$("$check" "$work/voip/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product declaring the voip background mode passed"
elif [[ "$errors" != *"'voip' background mode"* ]]; then
    fail "the refusal of voip does not name the mode: $errors"
fi

# A product without the audio background mode: a reply behind the lock needs it.
make_app "$work/no-audio/Topo.app"
plutil -replace UIBackgroundModes -json '["remote-notification","fetch"]' "$work/no-audio/Topo.app/Info.plist"
if errors="$("$check" "$work/no-audio/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without the audio background mode passed"
elif [[ "$errors" != *"'audio' background mode"* ]]; then
    fail "the refusal of no-audio does not name the mode: $errors"
fi

# A product without the fetch background mode, or without the surfaces' refresh identifier: the
# widgets other devices write would be read behind Topo on the push alone.
make_app "$work/no-fetch/Topo.app"
plutil -replace UIBackgroundModes -json '["remote-notification","audio"]' "$work/no-fetch/Topo.app/Info.plist"
if errors="$("$check" "$work/no-fetch/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without the fetch background mode passed"
elif [[ "$errors" != *"'fetch' background mode"* ]]; then
    fail "the refusal of no-fetch does not name the mode: $errors"
fi
make_app "$work/no-refresh/Topo.app"
plutil -replace BGTaskSchedulerPermittedIdentifiers -json '["zone.hexagon.topo.turn.*"]' "$work/no-refresh/Topo.app/Info.plist"
if errors="$("$check" "$work/no-refresh/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without the surfaces' refresh identifier passed"
elif [[ "$errors" != *"zone.hexagon.topo.surfaces"* ]]; then
    fail "the refusal of a product without the surfaces' refresh does not name it: $errors"
fi

make_app "$work/no-share/Topo.app"
rm -rf "$work/no-share/Topo.app/PlugIns/TopoShare.appex"
if errors="$("$check" "$work/no-share/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product without TopoShare.appex passed"
elif [[ "$errors" != *"TopoShare.appex"* ]]; then
    fail "the refusal of a product without TopoShare.appex does not name it: $errors"
fi

# The notices' extension missing, of another kind, with no program or principal class, for another
# category, or with a program that does not link UserNotificationsUI: a notice pressed open would
# show no buttons.
make_app "$work/notice-none/Topo.app"
rm -rf "$work/notice-none/Topo.app/PlugIns/TopoNotice.appex"
make_app "$work/notice-kind/Topo.app"
plutil -replace NSExtension.NSExtensionPointIdentifier -string com.apple.usernotifications.service "$work/notice-kind/Topo.app/PlugIns/TopoNotice.appex/Info.plist"
make_app "$work/notice-no-program/Topo.app"
rm "$work/notice-no-program/Topo.app/PlugIns/TopoNotice.appex/TopoNotice"
make_app "$work/notice-no-principal/Topo.app"
plutil -remove NSExtension.NSExtensionPrincipalClass "$work/notice-no-principal/Topo.app/PlugIns/TopoNotice.appex/Info.plist"
make_app "$work/notice-category/Topo.app"
plutil -replace NSExtension.NSExtensionAttributes.UNNotificationExtensionCategory -string topo.other "$work/notice-category/Topo.app/PlugIns/TopoNotice.appex/Info.plist"
# A program that does not link UserNotificationsUI, as build 505332's did: the system stops the
# extension as it starts.
make_app "$work/notice-unlinked/Topo.app"
cp /usr/bin/true "$work/notice-unlinked/Topo.app/PlugIns/TopoNotice.appex/TopoNotice"
codesign --remove-signature "$work/notice-unlinked/Topo.app/PlugIns/TopoNotice.appex/TopoNotice"
for case in notice-none notice-kind notice-no-program notice-no-principal notice-category notice-unlinked; do
    if errors="$("$check" "$work/$case/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose notices' extension is wrong ($case) passed"
    elif [[ "$errors" != *"TopoNotice.appex"* ]]; then
        fail "the refusal of $case does not name TopoNotice.appex: $errors"
    fi
    rm -rf "${work:?}/$case"
done

# A share extension that takes everything, by a predicate or by a key the four do not name, or
# more than one of a thing.
rule="NSExtension.NSExtensionAttributes.NSExtensionActivationRule"
make_app "$work/share-predicate/Topo.app"
plutil -replace "$rule" -string TRUEPREDICATE "$work/share-predicate/Topo.app/PlugIns/TopoShare.appex/Info.plist"
make_app "$work/share-more/Topo.app"
plutil -insert "$rule.NSExtensionActivationSupportsMovieWithMaxCount" -integer 1 "$work/share-more/Topo.app/PlugIns/TopoShare.appex/Info.plist"
cases="share-predicate share-more share-no-text share-no-program share-no-principal"
# A plist with no program beside it, or no class to make the sheet from.
make_app "$work/share-no-program/Topo.app"
rm "$work/share-no-program/Topo.app/PlugIns/TopoShare.appex/TopoShare"
make_app "$work/share-no-principal/Topo.app"
plutil -remove NSExtension.NSExtensionPrincipalClass "$work/share-no-principal/Topo.app/PlugIns/TopoShare.appex/Info.plist"
make_app "$work/share-no-text/Topo.app"
plutil -replace "$rule.NSExtensionActivationSupportsText" -bool NO "$work/share-no-text/Topo.app/PlugIns/TopoShare.appex/Info.plist"
for thing in File Image WebURL; do
    for count in 0 2 10; do
        make_app "$work/share-$thing-$count/Topo.app"
        plutil -replace "$rule.NSExtensionActivationSupports${thing}WithMaxCount" -integer "$count" "$work/share-$thing-$count/Topo.app/PlugIns/TopoShare.appex/Info.plist"
        cases="$cases share-$thing-$count"
    done
done
for case in $cases; do
    if errors="$("$check" "$work/$case/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose share extension's rule is wrong ($case) passed"
    elif [[ "$errors" != *"TopoShare.appex"* ]]; then
        fail "the refusal of $case does not name TopoShare.appex: $errors"
    fi
done

# The Shortcuts actions: metadata the build did not make, one that leaves an action out, one whose
# Ask does not open Topo or whose Follow up does, one that runs on a locked phone, one without a
# timer's intent, and App
# Shortcuts that are short or name one action twice.
make_app "$work/no-intents/Topo.app"
rm -r "$work/no-intents/Topo.app/Metadata.appintents"
intents() {
    local name="$1" from="$2" to="$3"
    make_app "$work/$name/Topo.app"
    sed -i '' "s|$from|$to|" "$work/$name/Topo.app/Metadata.appintents/extract.actionsdata"
    cmp -s "$work/whole/Topo.app/Metadata.appintents/extract.actionsdata" "$work/$name/Topo.app/Metadata.appintents/extract.actionsdata" \
        && fail "the case $name changed nothing"
    cases="$cases $name"
}
cases="no-intents"
intents intent-short '"FollowUpIntent":{[^}]*},' ''
intents ask-stays '"identifier":"AskTopoIntent","openAppWhenRun":true' '"identifier":"AskTopoIntent","openAppWhenRun":false'
intents follow-up-opens '"identifier":"FollowUpIntent","openAppWhenRun":false' '"identifier":"FollowUpIntent","openAppWhenRun":true'
intents task-locked '"identifier":"QuickTaskIntent","openAppWhenRun":false,"authenticationPolicy":1' '"identifier":"QuickTaskIntent","openAppWhenRun":false,"authenticationPolicy":0'
intents timer-press-missing ',"TimerPressIntent":{"identifier":"TimerPressIntent"}' ''
intents shortcut-short ',{"actionIdentifier":"QuickTaskIntent"}' ''
intents shortcut-twice '{"actionIdentifier":"FollowUpIntent"}' '{"actionIdentifier":"AskTopoIntent"}'
for case in $cases; do
    if errors="$("$check" "$work/$case/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose App Intents metadata is wrong ($case) passed"
    elif [[ "$errors" != *"App Intents metadata"* ]]; then
        fail "the refusal of $case does not name the App Intents metadata: $errors"
    fi
done

# Signed ad hoc, with and without the entitlement: codesign wants an executable to sign.
sign() {
    local app="$1" homekit="$2" group="${3:-yes}"
    # Inside out: the app's signature seals the extension's.
    local granted="$work/entitlements-share-$group.plist"
    rm -f "$granted"
    /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups array" "$granted" >/dev/null
    if [ "$group" = yes ]; then
        /usr/libexec/PlistBuddy -c "Add :com.apple.security.application-groups:0 string group.zone.hexagon.topo" "$granted" >/dev/null
    fi
    local extension
    for extension in share broadcast; do
        /usr/libexec/PlistBuddy -c "Delete :application-identifier" "$granted" >/dev/null 2>&1 || true
        /usr/libexec/PlistBuddy -c "Add :application-identifier string 4A5NSJ6Y3G.zone.hexagon.topo.$extension" "$granted" >/dev/null
        case "$extension" in share) extension=TopoShare ;; broadcast) extension=TopoBroadcast ;; esac
        codesign --force --sign - --entitlements "$granted" "$app/PlugIns/$extension.appex" 2>/dev/null
    done
    cp /usr/bin/true "$app/Topo"
    plutil -insert CFBundleExecutable -string Topo "$app/Info.plist"
    local entitlements="$work/entitlements-$homekit.plist"
    rm -f "$entitlements"
    # PlistBuddy, since plutil reads the dots of an entitlement's name as a key path.
    /usr/libexec/PlistBuddy -c "Add :com.apple.developer.icloud-services array" \
        -c "Add :com.apple.developer.icloud-services:0 string CloudKit" \
        -c "Add :com.apple.developer.icloud-container-identifiers array" \
        -c "Add :com.apple.developer.icloud-container-identifiers:0 string iCloud.zone.hexagon.topo" \
        -c "Add :com.apple.developer.icloud-container-identifiers:1 string iCloud.zone.hexagon.topo.board" \
        -c "Add :application-identifier string 4A5NSJ6Y3G.zone.hexagon.topo" \
        -c "Add :com.apple.security.application-groups array" \
        -c "Add :com.apple.security.application-groups:0 string group.zone.hexagon.topo" \
        -c "Add :keychain-access-groups array" \
        -c "Add :keychain-access-groups:0 string 4A5NSJ6Y3G.zone.hexagon.topo" \
        -c "Add :keychain-access-groups:1 string 4A5NSJ6Y3G.zone.hexagon.topo.connections" "$entitlements" >/dev/null
    if [ "$homekit" = yes ]; then
        /usr/libexec/PlistBuddy -c "Add :com.apple.developer.homekit bool true" "$entitlements" >/dev/null
    fi
    codesign --force --sign - --entitlements "$entitlements" "$app" 2>/dev/null
}

make_app "$work/signed/Topo.app"
sign "$work/signed/Topo.app" yes
if ! out="$("$check" "$work/signed/Topo.app" 2>&1)"; then
    fail "a product signed with the HomeKit entitlement was refused: $out"
elif [[ "$out" != *"the HomeKit entitlement"* ]]; then
    fail "a signed product's pass does not say the entitlement was read: $out"
fi

make_app "$work/no-homekit/Topo.app"
sign "$work/no-homekit/Topo.app" no
if errors="$("$check" "$work/no-homekit/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product signed without the HomeKit entitlement passed"
elif [[ "$errors" != *"com.apple.developer.homekit"* ]]; then
    fail "the refusal of a product signed without the HomeKit entitlement does not name it: $errors"
fi

make_app "$work/no-group/Topo.app"
sign "$work/no-group/Topo.app" yes no
if errors="$("$check" "$work/no-group/Topo.app" 2>&1 >/dev/null)"; then
    fail "a product whose share extension is signed without the app group passed"
elif [[ "$errors" != *"group.zone.hexagon.topo"* ]]; then
    fail "the refusal of a share extension signed without the app group does not name it: $errors"
elif [[ "$errors" != *"TopoBroadcast.appex is signed without"* ]]; then
    fail "the refusal of a broadcast extension signed without the app group does not name it: $errors"
fi

out="$("$check" "$work/whole/Topo.app" 2>&1)"
[[ "$out" == *"entitlements not read: the product is unsigned"* ]] \
    || fail "an unsigned product's pass does not say its entitlements were not read: $out"

# The watch app: whole, it passes; without the widget extension, with one that is not WidgetKit's,
# or without the push's background mode, it fails.
make_watch "$work/watch-whole/TopoWatch.app"
"$check" --watch "$work/watch-whole/TopoWatch.app" >/dev/null 2>&1 || fail "a whole watch product was refused"
make_watch "$work/watch-no-appex/TopoWatch.app"
rm -rf "$work/watch-no-appex/TopoWatch.app/PlugIns"
if errors="$("$check" --watch "$work/watch-no-appex/TopoWatch.app" 2>&1 >/dev/null)"; then
    fail "a watch product without TopoWatchWidgets.appex passed"
elif [[ "$errors" != *TopoWatchWidgets.appex* ]]; then
    fail "the refusal of a watch product without its widgets does not name them: $errors"
fi
make_watch "$work/watch-not-widgets/TopoWatch.app"
plutil -replace NSExtension -json '{"NSExtensionPointIdentifier":"com.apple.intents-service"}' \
    "$work/watch-not-widgets/TopoWatch.app/PlugIns/TopoWatchWidgets.appex/Info.plist"
"$check" --watch "$work/watch-not-widgets/TopoWatch.app" >/dev/null 2>&1 && fail "a watch product whose extension is not WidgetKit's passed"
make_watch "$work/watch-mode/TopoWatch.app"
plutil -insert WKBackgroundModes -json '["remote-notification"]' "$work/watch-mode/TopoWatch.app/Info.plist"
if errors="$("$check" --watch "$work/watch-mode/TopoWatch.app" 2>&1 >/dev/null)"; then
    fail "a watch product declaring the remote-notification background mode passed"
elif [[ "$errors" != *remote-notification* ]]; then
    fail "the refusal of a watch product declaring remote-notification does not name it: $errors"
fi
make_watch "$work/watch-workout/TopoWatch.app"
plutil -insert WKBackgroundModes -json '["workout-processing"]' "$work/watch-workout/TopoWatch.app/Info.plist"
"$check" --watch "$work/watch-workout/TopoWatch.app" >/dev/null 2>&1 || fail "a watch product declaring a mode watchOS takes failed"

make_watch "$work/watch-no-scheme/TopoWatch.app"
plutil -remove CFBundleURLTypes "$work/watch-no-scheme/TopoWatch.app/Info.plist"
if errors="$("$check" --watch "$work/watch-no-scheme/TopoWatch.app" 2>&1 >/dev/null)"; then
    fail "a watch product without the topo URL scheme passed"
elif [[ "$errors" != *"URL scheme"* ]]; then
    fail "the refusal of a watch product without the topo URL scheme does not name it: $errors"
fi

# The companion: absent, naming another phone app, watch-only, waiting on the phone, at another
# version than the phone app's, or failing what `--watch` reads.
wplist="Watch/TopoWatch.app/Info.plist"
for case in no-watch companion only dependent short version mode; do
    make_app "$work/companion-$case/Topo.app"
    w="$work/companion-$case/Topo.app/$wplist"
    case "$case" in
        no-watch)  rm -rf "$work/companion-$case/Topo.app/Watch"; want="Watch/TopoWatch.app" ;;
        companion) plutil -replace WKCompanionAppBundleIdentifier -string zone.hexagon.daphne "$w"; want=WKCompanionAppBundleIdentifier ;;
        only)      plutil -insert WKWatchOnly -bool YES "$w"; want=WKWatchOnly ;;
        dependent) plutil -remove WKRunsIndependentlyOfCompanionApp "$w"; want=WKRunsIndependentlyOfCompanionApp ;;
        short)     plutil -replace CFBundleShortVersionString -string 0.2 "$w"; want=CFBundleShortVersionString ;;
        version)   plutil -replace CFBundleVersion -string 8 "$w"; want=CFBundleVersion ;;
        mode)      plutil -insert WKBackgroundModes -json '["remote-notification"]' "$w"; want=remote-notification ;;
    esac
    if errors="$("$check" "$work/companion-$case/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product whose watch companion is wrong ($case) passed"
    elif [[ "$errors" != *"$want"* ]]; then
        fail "the refusal of a wrong watch companion ($case) does not name $want: $errors"
    fi
done

# Topo Test (Distribution/TopoTest.xcconfig): a product wholly its own passes as it and not as Topo,
# and one with any one of the released app's names left in what this script reads is refused.
# Every name in the rest of the bundles is scripts/tests/check-identity-test.sh's.
settings="$here/../Distribution/TopoTest.xcconfig"
make_test() {
    local plist
    make_app "$1"
    find "$1" -name Info.plist | while read -r plist; do
        sed -i '' -e 's|zone\.hexagon\.topo|zone.hexagon.topo.test|g' -e 's|<string>topo</string>|<string>topo-test</string>|' \
            -e 's|<string>Topo</string>|<string>Topo Test</string>|' -e 's|<string>AppIcon</string>|<string>AppIconTest</string>|' "$plist"
    done
}
make_test "$work/test/Topo.app"
out="$("$check" --identity "$settings" "$work/test/Topo.app" 7 2>&1)" || fail "a whole Topo Test was refused: $out"
"$check" "$work/test/Topo.app" 7 >/dev/null 2>&1 && fail "a Topo Test passed as Topo"
"$check" --identity "$settings" "$work/whole/Topo.app" 7 >/dev/null 2>&1 && fail "a Topo passed as Topo Test"
"$check" --identity "$settings" --signed "$work/test/Topo.app" 7 >/dev/null 2>&1 && fail "an unsigned product passed a check of a signed one"
# Signed ad hoc in all eight bundles, inside out, with the entitlements a development build has.
# <app> <CloudKit environment, or none> <the phone app's keychain group>
sign_test() {
    local app="$1" path bundle
    for path in .watch.widgets:Watch/TopoWatch.app/PlugIns/TopoWatchWidgets.appex .watch:Watch/TopoWatch.app \
        .widgets:PlugIns/TopoWidgets.appex .share:PlugIns/TopoShare.appex .broadcast:PlugIns/TopoBroadcast.appex \
        .notice:PlugIns/TopoNotice.appex .assets:Extensions/TopoAssets.appex :; do
        bundle="$app/${path#*:}"; bundle="${bundle%/}"
        if ! plutil -extract CFBundleExecutable raw -o - -- "$bundle/Info.plist" >/dev/null 2>&1; then
            cp /usr/bin/true "$bundle/program"
            plutil -insert CFBundleExecutable -string program "$bundle/Info.plist"
        fi
        python3 - "$work/test.entitlements" "${path%%:*}" "$2" "$3" <<'PY'
import plistlib, sys
out, suffix, environment, keychain = sys.argv[1:]
team, topo = "4A5NSJ6Y3G", "zone.hexagon.topo.test"
said = {"application-identifier": f"{team}.{topo}{suffix}", "get-task-allow": True}
if suffix != ".notice":
    said["com.apple.security.application-groups"] = [f"group.{topo}.watch" if suffix.startswith(".watch") else f"group.{topo}"]
if suffix in ("", ".watch"):
    said["com.apple.developer.icloud-services"] = ["CloudKit"]
    said["com.apple.developer.icloud-container-identifiers"] = ["iCloud.zone.hexagon.topo", "iCloud.zone.hexagon.topo.board"]
    if environment != "none":
        said["com.apple.developer.icloud-container-environment"] = environment
if suffix == "":
    said["com.apple.developer.homekit"] = True
    said["keychain-access-groups"] = [f"{team}.{topo}", f"{team}.{keychain}"]
plistlib.dump(said, open(out, "wb"))
PY
        codesign --force --sign - --entitlements "$work/test.entitlements" "$bundle" 2>/dev/null || fail "could not sign $bundle for the test"
    done
}
for signed in "Development|zone.hexagon.topo.test.connections|" "none|zone.hexagon.topo.test.connections|" \
    "Production|zone.hexagon.topo.test.connections|signed for CloudKit's Production" \
    "Development|zone.hexagon.topo.connections|keychain-access-groups"; do
    IFS='|' read -r environment keychain refusal <<<"$signed"
    rm -rf "$work/signed-test"
    make_test "$work/signed-test/Topo.app"
    sign_test "$work/signed-test/Topo.app" "$environment" "$keychain"
    if out="$("$check" --identity "$settings" --signed "$work/signed-test/Topo.app" 7 2>&1)"; then
        [ -z "$refusal" ] || fail "a signed Topo Test with environment $environment and $keychain passed"
    elif [ -z "$refusal" ]; then
        fail "a whole signed Topo Test (environment $environment) was refused: $out"
    elif [[ "$out" != *"$refusal"* ]]; then
        fail "the refusal of a Topo Test with environment $environment and $keychain does not say '$refusal': $out"
    fi
done
# The notices' extension is in no app group, and one signed into the phone's is refused.
rm -rf "$work/notice-group"
make_test "$work/notice-group/Topo.app"
sign_test "$work/notice-group/Topo.app" Development zone.hexagon.topo.test.connections
python3 - "$work/notice.entitlements" <<'PY'
import plistlib, sys
plistlib.dump({"application-identifier": "4A5NSJ6Y3G.zone.hexagon.topo.test.notice", "get-task-allow": True,
               "com.apple.security.application-groups": ["group.zone.hexagon.topo.test"]}, open(sys.argv[1], "wb"))
PY
codesign --force --sign - --entitlements "$work/notice.entitlements" "$work/notice-group/Topo.app/PlugIns/TopoNotice.appex" 2>/dev/null \
    || fail "could not sign TopoNotice.appex for the test"
out="$("$check" --identity "$settings" --signed "$work/notice-group/Topo.app" 7 2>&1)" \
    && fail "a Topo Test whose notices' extension is in the app group passed"
[[ "$out" == *"TopoNotice.appex is signed with com.apple.security.application-groups"* ]] \
    || fail "the refusal of a notices' extension in the app group does not name it: $out"
for left in 'BAAppGroupID|"group.zone.hexagon.topo"|Info.plist' \
    'BGTaskSchedulerPermittedIdentifiers|["zone.hexagon.topo.turn.*","zone.hexagon.topo.test.surfaces"]|Info.plist' \
    'BGTaskSchedulerPermittedIdentifiers|["zone.hexagon.topo.test.turn.*","zone.hexagon.topo.surfaces"]|Info.plist' \
    'CFBundleURLTypes|[{"CFBundleURLName":"zone.hexagon.topo.test","CFBundleURLSchemes":["topo"]}]|Info.plist' \
    'CFBundleURLTypes|[{"CFBundleURLName":"zone.hexagon.topo.test.watch","CFBundleURLSchemes":["topo"]}]|Watch/TopoWatch.app/Info.plist' \
    'WKCompanionAppBundleIdentifier|"zone.hexagon.topo"|Watch/TopoWatch.app/Info.plist'; do
    IFS='|' read -r key value file <<<"$left"
    rm -rf "$work/left"
    make_test "$work/left/Topo.app"
    case "$value" in
        '"'*) plutil -replace "$key" -string "$(tr -d '"' <<<"$value")" "$work/left/Topo.app/$file" ;;
        *) plutil -replace "$key" -json "$value" "$work/left/Topo.app/$file" ;;
    esac
    if errors="$("$check" --identity "$settings" "$work/left/Topo.app" 2>&1 >/dev/null)"; then
        fail "a Topo Test whose $key in $file is $value passed"
    elif [[ "$errors" != *"$key"* && "$errors" != *"does not permit"* ]]; then
        fail "the refusal of $key left as $value does not name it: $errors"
    fi
done

for place in FluidAudio_LuxTtsG2pResources.bundle FluidAudio_Renamed.bundle; do
    make_app "$work/luxtts-$place/Topo.app"
    mkdir -p "$work/luxtts-$place/Topo.app/$place"
    printf x > "$work/luxtts-$place/Topo.app/$place/luxtts_en_us_lexicon.tsv.zz"
    if errors="$("$check" "$work/luxtts-$place/Topo.app" 2>&1 >/dev/null)"; then
        fail "a product carrying the LuxTTS lexicon in $place passed"
    elif [[ "$errors" != *"luxtts_en_us_lexicon.tsv.zz"* ]]; then
        fail "the refusal of a product carrying the LuxTTS lexicon does not name the file: $errors"
    fi
done

if [ "$failures" -gt 0 ]; then
    echo "$failures failure(s)" >&2
    exit 1
fi

echo "check-built-plist.sh: a whole product passes; each of the tools' usage strings missing, empty or only whitespace fails; a product without the audio or fetch background mode, without the surfaces' refresh identifier, or declaring the voip mode, a product without the topo URL scheme, NSAllowsArbitraryLoads, TopoWidgets.appex, TopoBroadcast.appex, TopoShare.appex or TopoNotice.appex fails, as does a notices' extension of another kind, for another category, with no program or principal class, or with a program that does not link UserNotificationsUI, as does a broadcast extension of another kind, handed no sample buffers, with no program or principal class, or signed without the app group, as does a share extension whose rule is a predicate, names a fifth thing, does not take text or takes none or more than one of a thing, has no program or no principal class, or is signed without the app group; a product whose App Intents metadata is missing, leaves out one of the three Shortcuts actions, has Ask not opening Topo or Follow up opening it, lets one run on a locked phone, does not name the timer's two intents, or does not offer exactly one App Shortcut for each fails; a product signed without the HomeKit entitlement fails, and an unsigned one says its entitlements were not read; a watch product without TopoWatchWidgets.appex as a WidgetKit extension or the topo URL scheme, or declaring the remote-notification background mode, fails; a product carrying a luxtts_ file in any bundle fails; a whole Topo Test passes as itself alone, signed or not, and one with a name of the released app's left in it, signed for Production or for the released app's connections, or whose notices' extension is in the app group, fails; and a product that does not embed Watch/TopoWatch.app, or whose watch app names another companion, is watch-only, does not run on its own, has another version than the phone app's or fails the watch's own checks, fails"
