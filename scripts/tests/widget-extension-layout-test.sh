#!/usr/bin/env bash
# Holds that the extension files that present a widget or Topo's activity (Apps/Widgets/TopoActivity.swift,
# TopoWidgets.swift and TopoMoment.swift) lay nothing out themselves: no call of `.padding`, `.frame`,
# `.background`, `.clipShape` or `.offset`, with arguments or a trailing closure, and no
# `ActivityRegionView` or `WidgetNodeView` drawn round the shared presentation. Their layout is
# `ActivityPresentation` and `SurfacePresentation` in Apps/Shared, which `PresentationInsetTests`
# measures, so a wrapper put back here, or a region drawn bare, is one that test does not see
# (docs/plans/preview-in-app.md, Review Focus 3). WidgetKit's and
# ActivityKit's own calls (`.containerBackground`, `.activityBackgroundTint`, `.widgetURL`,
# `.keylineTint`) are not layout and pass. It reads for those calls and nothing else, so a layout
# spelt otherwise passes it. The check is first held against fixtures of its own, so a call it
# stopped finding fails here rather than passing every file.
#
#   scripts/tests/widget-extension-layout-test.sh
set -uo pipefail

here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
root="$here/../.."
work="$(mktemp -d -t widget-extension-layout-test)"
trap 'rm -rf "$work"' EXIT

calls=(padding frame background clipShape offset)
views=(ActivityRegionView WidgetNodeView)
pattern="\\.($(IFS='|'; echo "${calls[*]}"))[[:space:]]*[({]|(^|[^A-Za-z0-9_])($(IFS='|'; echo "${views[*]}"))[[:space:]]*\\("
files=(Apps/Widgets/TopoActivity.swift Apps/Widgets/TopoWidgets.swift Apps/Widgets/TopoMoment.swift)

# found <file...>: prints every line calling one of them, and succeeds when there is one. A file
# that cannot be read is said as found, so it fails the check rather than passing it.
found() {
  local status
  grep -HnE -- "$pattern" "$@" && status=0 || status=$?
  if [ "$status" -gt 1 ]; then
    echo "grep could not read: $*"
    return 0
  fi
  return "$status"
}

failures=0

# Each call alone in a file is found, with its argument list or none and on a line of its own.
for call in "${calls[@]}"; do
  for form in "view.$call()" "view.$call(.horizontal, 4)" "    .$call (8)" "    .$call { Theme.surface }"; do
    printf 'struct V: View {\n    var body: some View {\n        %s\n    }\n}\n' "$form" > "$work/fixture.swift"
    if ! found "$work/fixture.swift" > /dev/null; then
      echo "FAIL: a fixture calling $form was passed"
      failures=$((failures + 1))
    fi
  done
done
# Each view drawn bare in a file is found.
for view in "${views[@]}"; do
  printf '        %s(region: .lockScreen, slot: s, state: state)\n' "$view" > "$work/fixture.swift"
  if ! found "$work/fixture.swift" > /dev/null; then
    echo "FAIL: a fixture drawing $view was passed"
    failures=$((failures + 1))
  fi
done
# The kits' own calls and the names that hold the words are not layout.
printf '%s\n' \
  '            .containerBackground(for: .widget) { SurfacePresentation.containerColor(entry.surface) }' \
  '            .activityBackgroundTint(ActivityPresentation.tint(context.state))' \
  '            .widgetURL(Self.url(entry.surface))' \
  '            .keylineTint(ActivityPresentation.tint(context.state))' \
  '        let frameCount = 1  // a frame of its own, a padding, an offset' \
  '            ActivityPresentation(region: .islandMinimal, slot: slot, state: state)' \
  '            SurfacePresentation(surface: entry.surface)' > "$work/clean.swift"
if found "$work/clean.swift" > /dev/null; then
  echo "FAIL: a fixture holding only the kits' own calls was refused"
  failures=$((failures + 1))
fi
if ! found "$work/absent.swift" > /dev/null 2>&1; then
  echo "FAIL: a file that cannot be read was passed"
  failures=$((failures + 1))
fi

# The extension's own files. A missing one is a failure: a check of nothing passes everything.
for file in "${files[@]}"; do
  if [ ! -f "$root/$file" ]; then
    echo "FAIL: no $file to check"
    failures=$((failures + 1))
  fi
done
if [ "$failures" -eq 0 ] && lines="$(cd "$root" && found "${files[@]}")"; then
  echo "FAIL: an extension file lays out what the shared presentation should:"
  echo "$lines"
  failures=$((failures + 1))
fi

if [ "$failures" -ne 0 ]; then
  echo "widget-extension-layout-test: $failures failed"
  exit 1
fi
echo "widget-extension-layout-test: ok (${#files[@]} file(s), ${#calls[@]} calls, ${#views[@]} views)"
