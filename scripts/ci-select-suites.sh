#!/usr/bin/env bash
# Chooses which of the PR check's Mac suites — `topo_unit`, `topo_ui`, `others` and `scripts`
# (scripts/mac-suite.sh) — a change needs, from the paths it touches. A suite left out is not run
# by scripts/validate-and-push.sh, and the `test` job asks for no status for it only because
# this said `false` for it.
#
#   SUITE_RULES="$rules" scripts/ci-select-suites.sh --git HEAD^1 HEAD
#   git diff --name-only HEAD^1 HEAD | SUITE_RULES="$rules" scripts/ci-select-suites.sh
#
# With `--git <base> <head>` it reads the changed paths itself, from `git diff --no-renames
# --name-only` (so a rename counts by both its old and its new path), and prints them to stderr;
# a diff that fails (a base the checkout does not hold, a shallow clone) is changed paths
# unknown, which selects every suite and says why. Without it, the paths come on stdin.
#
# SUITE_RULES is the rule list, one rule per line: a bash glob (`*` crosses `/`) and then the
# suites a path matching it needs — suite names, `all` or `none`. `all` is the three that
# cover the product, `topo_unit`, `topo_ui` and `others`; `scripts`, the scripts' own tests alone,
# is part of `others`, so it is said `false` whenever `others` is chosen. `read` is a path judged by
# what changed in it rather than by its name (see *Read by content* below). Blank lines and lines
# starting with `#` are ignored. A path takes the first rule it matches, and a path no rule matches needs
# every suite, so a new directory runs everything until a rule says otherwise. The list lives in
# .github/workflows/pr-validate.yaml, on the step that calls this, and
# scripts/tests/ci-select-suites-test.sh reads it from there.
#
# Writes `topo_unit=`, `topo_ui=`, `others=` and `scripts=` (each `true` or `false`) and `reason=<one line>`
# to stdout, in $GITHUB_OUTPUT's form. It fails toward running, never toward skipping: no changed
# paths at all selects every suite, since an empty list is as likely a diff that could not be read
# as a change that touches nothing. An empty SUITE_RULES, or a rule naming no suite or one that
# does not exist, is a broken workflow and exits 2.
#
# Read by content. A path whose rule says `read` is compared between <base> and <head> by what it
# means, not by its bytes, and selects what the difference needs (the plan's *Phase R*,
# docs/plans/trace-test-selection.md). The YAML is read with the yq binary named by YQ, which has to
# be the pin scripts/fetch-yq.sh fetches; each scalar is kept with its tag, its quoting and its
# source text, so `0.10` and `0.1`, or `yes` and `"yes"`, are a difference, and only comments,
# layout and the order of keys are not.
#   project.yml — equal documents select nothing. A difference confined to targets the Topo scheme
#     does not reach (every target named anywhere in that scheme, and every target named anywhere in
#     one of those, followed on both sides), to other schemes, and to packages that only such
#     targets name, selects `others`. Anything else — a target the scheme reaches, the Topo
#     scheme, a top-level key (`options`, `settings`, `include`, …), a package no target names or
#     one the scheme's targets name, a target given several platforms, an unreached target writing
#     a file a reached one owns — runs all three, and so do include, templates, aggregate targets,
#     implicit frameworks and project references, which reach past the targets as written.
#   Packages/<name>/Package.swift — compared with whole-line comments, and trailing ones on lines
#     with nothing but code before them, taken out; the first line (the swift-tools-version
#     directive, which is SwiftPM's and not a comment) and any line naming swift-tools-version are
#     kept. A side with a block comment, a multi-line or raw string, a regex literal or division
#     (a slash or unpaired quote outside string literals and // comments) or a carriage return is
#     not judged: all three. Equal texts select nothing; a package no Topo-scheme target links, following the manifests'
#     `.package(path:)` on both sides, selects `others`; any other all three.
#   Package.resolved — compared pin by pin without `originHash`. A pin of a package project.yml
#     names only for targets outside the Topo scheme selects `others`; any other pin (one
#     project.yml does not name, a transitive pin) runs all three.
#   .github/workflows/pr-validate.yaml — at least `scripts`. A difference confined to SUITE_RULES,
#     VOICE_PATHS, PRESS_PATHS and the review jobs selects `scripts`; anything else all three.
# Anything that cannot be read or judged runs all three and says why: no commits (paths on stdin),
# a side missing (added, deleted), git or yq or jq failing or printing nothing, no yq or a yq not
# at the pin, YAML anchors, aliases or merge keys (through which an edit under one key changes
# another), more than one document, a path the readers do not know, a `.package` call not written
# as a plain `.package(` with literal arguments.
set -euo pipefail

jobs=(topo_unit topo_ui others scripts)
# What `all` names, and what a path no rule matches needs.
every=(topo_unit topo_ui others)

all() {
  local job
  for job in "${every[@]}"; do echo "$job=true"; done
  echo "scripts=false"
  echo "reason=$1"
  exit 0
}

globs=()
needs=()
while IFS= read -r line; do
  line="${line#"${line%%[![:space:]]*}"}"
  line="${line%"${line##*[![:space:]]}"}"
  [ -z "$line" ] || [ "${line:0:1}" = "#" ] && continue
  read -r glob suites <<<"$line"
  [ -n "$suites" ] || { echo "::error::The SUITE_RULES line '$line' names no suite." >&2; exit 2; }
  for suite in $suites; do
    case " all none read ${jobs[*]} " in
      *" $suite "*) ;;
      *) echo "::error::The SUITE_RULES line '$line' names '$suite', which is not all, none, read or one of ${jobs[*]}." >&2; exit 2 ;;
    esac
  done
  case " $suites " in
    *" all "* | *" none "* | *" read "*) [ "$suites" = all ] || [ "$suites" = none ] || [ "$suites" = read ] \
      || { echo "::error::The SUITE_RULES line '$line' mixes all, none or read with other suites." >&2; exit 2; } ;;
  esac
  [ "$suites" = all ] && suites="${every[*]}"
  [ "$suites" = none ] && suites=""
  globs+=("$glob")
  needs+=("$suites")
done <<< "${SUITE_RULES:-}"
[ "${#globs[@]}" -gt 0 ] || { echo "::error::SUITE_RULES is empty: there are no rules to select the suites by." >&2; exit 2; }

base_rev=""
head_rev=""
if [ "${1:-}" = --git ]; then
  [ "$#" -eq 3 ] || { echo "usage: $0 [--git <base> <head>]" >&2; exit 2; }
  base_rev="$2"
  head_rev="$3"
  # --no-renames: a rename is its source and its destination, and either may need a suite.
  if ! changed="$(git diff --no-renames --name-only "$2" "$3" 2>&1)"; then
    echo "The changed paths could not be read: $changed" >&2
    all "the changed paths are unknown (git diff $2 $3 failed: $(head -n 1 <<<"$changed")), so every suite runs"
  fi
  echo "Changed paths:" >&2
  sed 's/^/  /' <<<"$changed" >&2
else
  changed="$(cat)"
fi

# --- Read by content ---------------------------------------------------------------------------
# Each reader sets `verdict` (none, others, scripts or all) and `because` (one line), and
# returns non-zero for a file it cannot judge, which the caller takes as all three.

yq_pin=v4.54.3  # scripts/fetch-yq.sh's; ci-select-suites-test.sh holds the two equal
verdict=all
because=""
scratch_dir=""
scratch() {
  if [ -z "$scratch_dir" ]; then
    scratch_dir="$(mktemp -d "${TMPDIR:-/tmp}/ci-select-suites.XXXXXX")" || return 1
    trap 'rm -rf "$scratch_dir"' EXIT
  fi
}

# side <rev> <path> <file> — the path as it is at rev, into file. 0 when read and not empty; 1 when
# the commit holds no such path; 2 when it could not be read.
side() {
  git rev-parse --verify --quiet "$1^{commit}" >/dev/null 2>&1 || return 2
  git cat-file -e "$1:$2" 2>/dev/null || return 1
  git show "$1:$2" > "$3" 2>/dev/null || return 2
  [ -s "$3" ] || return 2
}

# both <path> <name> — reads the path at both commits into $scratch_dir/<name>.base and .head.
both() {
  local rev which status
  for which in base head; do
    if [ "$which" = base ]; then rev="$base_rev"; else rev="$head_rev"; fi
    side "$rev" "$1" "$scratch_dir/$2.$which" && status=0 || status=$?
    case "$status" in
      0) ;;
      1) because="$1 is not at the $which commit (${rev:0:12}), so there are not two sides to compare"; return 1 ;;
      *) because="$1 could not be read at the $which commit (${rev:0:12})"; return 1 ;;
    esac
  done
}

# yaml_json <in> <out> — the YAML document as JSON with every scalar written as
# "<tag>|<style>|<source text>", keys sorted. Refuses no yq, a yq not at the pin, a file yq cannot
# read, an anchor, an alias or a merge key, and anything but one mapping.
yq_ok() {
  [ -n "${YQ:-}" ] || { because="no yq was given to read YAML with (YQ)"; return 1; }
  local said
  said="$("$YQ" --version 2>/dev/null)" && grep -q "version $yq_pin\$" <<<"$said" \
    || { because="the yq given ($YQ) is not $yq_pin"; return 1; }
  said="$("$YQ" -o json -I0 '.' <<<'read: [1, "a"]' 2>/dev/null)" && [ "$said" = '{"read":[1,"a"]}' ] \
    || { because="the yq given ($YQ) does not read a line of YAML"; return 1; }
}
yaml_json() {
  local marks
  yq_ok || return 1
  marks="$("$YQ" '[(.., (..|key)) | select(kind == "alias" or anchor != "" or (kind == "scalar" and tag == "!!merge"))] | length' "$1" 2>/dev/null)" \
    || { because="yq could not read it"; return 1; }
  case "$marks" in
    0) ;;
    *$'\n'*) because="it holds more than one YAML document"; return 1 ;;
    *) because="it uses YAML anchors, aliases or merge keys, through which an edit under one key changes another"; return 1 ;;
  esac
  "$YQ" -o json -I0 '(.. | select(kind == "scalar")) |= (tag + "|" + style + "|" + to_string)' "$1" > "$2.raw" 2>/dev/null \
    || { because="yq could not read it"; return 1; }
  [ "$(wc -l < "$2.raw" | tr -d ' ')" = 1 ] || { because="yq read it as other than one document"; return 1; }
  jq -cS 'if type == "object" then . else error("not a mapping") end' "$2.raw" > "$2" 2>/dev/null && [ -s "$2" ] \
    || { because="it is not one YAML mapping"; return 1; }
}

# What the jq programs below share: `v`, a scalar's source text; `texts`, every scalar's text and
# every key under a value; `reach`, the targets the Topo scheme reaches in one document: every target
# named anywhere in the scheme, and every target named anywhere in one of those, and so on.
jq_lib='
def v: if type == "string" then (split("|") | .[2:] | join("|")) else . end;
def texts: [(.. | strings | v), (.. | objects | keys[])];
def reach:
  (.targets // {}) as $t | ($t | keys) as $names
  | def grow($s):
      ([$s[] as $n | $t[$n] | texts[] | select(IN($names[]))] + $s | unique) as $more
      | if ($more | length) == ($s | length) then $s else grow($more) end;
    grow([.schemes.Topo | texts[] | select(IN($names[]))] | unique);
def names($kind; $d): ($d[$kind] // {}) | keys;
def changed($kind; $a; $b): [names($kind; $a) + names($kind; $b) | unique[] | select($a[$kind][.] != $b[$kind][.])];
def named($targets; $d): [$targets[] as $n | ($d.targets // {})[$n] | texts[]] | unique;
def plain: ascii_downcase | reduce (split("/")[]) as $s ([]; if $s == "" or $s == "." then . elif $s == ".." then (if length > 0 then .[:-1] else . + [".."] end) else . + [$s] end) | join("/");
'

# project_docs — project.yml at both commits, as $scratch_dir/project.{base,head}.json.
project_docs() {
  [ -f "$scratch_dir/project.ok" ] && return 0
  local which saved
  both project.yml project || return 1
  for which in base head; do
    saved="$because"
    yaml_json "$scratch_dir/project.$which" "$scratch_dir/project.$which.json" \
      || { because="project.yml at the $which commit: $because"; return 1; }
    because="$saved"
  done
  jq -e --slurpfile a "$scratch_dir/project.base.json" --slurpfile b "$scratch_dir/project.head.json" -n '
    [$a[0], $b[0]] | all(.[]; (.schemes.Topo | type) == "object" and ((.targets // {}) | type) == "object"
      and ((.packages // {}) | type) == "object" and ((.schemes // {}) | type) == "object"
      and all((.targets // {})[]; type == "object" and (.platform | type) != "array"))' >/dev/null 2>&1 \
    || { because="project.yml has no Topo scheme, or a target with several platforms, on one side"; return 1; }
  # What XcodeGen resolves beyond the targets as written (an included file, a template, an implicit
  # framework, another project's targets) is out of the reach the readers work out: refused.
  local reaches
  reaches="$(jq --slurpfile a "$scratch_dir/project.base.json" --slurpfile b "$scratch_dir/project.head.json" -n '
    [$a[0], $b[0]] | any(.[]; has("include") or has("targetTemplates") or has("schemeTemplates") or has("projectReferences") or has("aggregateTargets")
      or ([.targets, .schemes | .. | objects | select(has("templates") or has("implicit") or has("template"))] | length) > 0)' 2>/dev/null)" && [ "$reaches" = false ] \
    || { because="project.yml uses include, templates, aggregate targets, implicit frameworks or project references on one side, which the reach read from its targets does not follow"; return 1; }
  : > "$scratch_dir/project.ok"
}

read_project() {
  local out
  project_docs || return 1
  out="$(jq -r --slurpfile a "$scratch_dir/project.base.json" --slurpfile b "$scratch_dir/project.head.json" -n "$jq_lib"'
    $a[0] as $a | $b[0] as $b
    | (($a | reach) + ($b | reach) | unique) as $reach
    | ([$a, $b | keys[]] | unique | map(select(IN("targets", "schemes", "packages") | not))) as $top
    | [$top[] | select($a[.] != $b[.])] as $tops
    | changed("targets"; $a; $b) as $targets
    | changed("schemes"; $a; $b) as $schemes
    | changed("packages"; $a; $b) as $packages
    | (named($reach; $a) + named($reach; $b)) as $reached
    | (named(names("targets"; $a); $a) + named(names("targets"; $b); $b)) as $anywhere
    | [$targets[] | select(IN($reach[]))] as $inside
    | def files($d; $n): ($d.targets // {})[$n] | [(.info.path?, .entitlements.path?) | select(. != null) | v | plain];
      def owned($d): [$reach[] as $n | ($d.targets // {})[$n] | select(. != null)
        | ((.sources? // []) | if type == "array" then .[] else . end | if type == "object" then .path else . end), .info.path?, .entitlements.path?
        | select(. != null) | v | plain];
      (owned($a) + owned($b) | unique) as $owned
    | [$targets[] | select(IN($reach[]) | not) as $n | (files($a; $n) + files($b; $n))[]
        | select(. as $f | any($owned[] as $o | ($f == $o or ($f | startswith($o + "/"))); .))] as $clobbers
    | [$packages[] | select(IN($reached[]) or (IN($anywhere[]) | not))] as $linked
    | if ($tops | length) > 0 then "all|the project-wide key \($tops | join(", ")) changed"
      elif ($inside | length) > 0 then "all|the target \($inside | join(", ")), which the Topo scheme reaches, changed"
      elif ($clobbers | length) > 0 then "all|a target outside the Topo scheme writes \($clobbers | unique | join(", ")), which a target it reaches owns"
      elif ($schemes | index("Topo")) then "all|the Topo scheme changed"
      elif ($linked | length) > 0 then "all|the package \($linked | join(", ")), which a target the Topo scheme reaches names or no target names, changed"
      elif ($targets + $schemes + $packages | length) > 0 then
        "others|only what the Topo scheme does not reach changed (\([($targets + $schemes | unique)[] | "target or scheme " + .] + [$packages[] | "package " + .] | join(", ")))"
      else "none|the two are equal but for comments, layout and key order" end' 2>/dev/null)" \
    || { because="jq could not compare the two documents"; return 1; }
  case "$out" in none\|* | others\|* | all\|*) ;; *) because="jq gave no verdict"; return 1 ;; esac
  verdict="${out%%|*}"
  because="project.yml: ${out#*|}"
}

# manifest_text — a manifest on stdin, its // comments taken out.
manifest_text() {
  awk '
    NR == 1 { print; next }
    tolower($0) ~ /swift-tools-version/ { print; next }
    /^[[:space:]]*\/\// { next }
    {
      at = index($0, "//")
      # Only where nothing but code comes before it: no quote, slash or backslash that could put
      # the two slashes inside a string or a regex literal.
      if (at > 0 && substr($0, 1, at - 1) !~ /["\\\/]/) $0 = substr($0, 1, at - 1)
      sub(/[[:space:]]+$/, "")
      if ($0 != "") print
    }'
}

# norm_path <path> — a path inside the repository written plainly: no ./, no doubled or trailing
# slash, each .. taken back; non-zero for one that leaves the repository.
norm_path() {
  local part
  local -a joined=()
  for part in $(tr '/' ' ' <<<"$1"); do
    case "$part" in
      .) ;;
      ..) [ "${#joined[@]}" -gt 0 ] || return 1; unset "joined[$((${#joined[@]} - 1))]"; joined=("${joined[@]}") ;;
      *) joined+=("$part") ;;
    esac
  done
  [ "${#joined[@]}" -gt 0 ] || return 1
  (IFS=/; echo "${joined[*]}")
}
lower() { tr '[:upper:]' '[:lower:]'; }

# deps <dir> <file> — what the manifest names in its .package( calls: "path<tab><dir>" for a
# .package(path:), relative to the repository and plain, and "url<tab><key>" for a .package(url:).
# Non-zero for a call it cannot read: one with a comment inside, or a path or URL that is not a
# literal, or a path outside the repository.
deps() {
  local flat call rel
  flat="$(tr '\r\n' '  ' < "$2")"
  # A .package written any other way than .package( (a space or a comment before the parenthesis,
  # a space after the dot) is a call the grep below would not see.
  [ "$(grep -oE '\.[^A-Za-z0-9_"]*package([^A-Za-z0-9_]|$)' <<<"$flat" | grep -c .)" = "$(grep -o '\.package(' <<<"$flat" | grep -c .)" ] || return 1
  while IFS= read -r call; do
    [ -n "$call" ] || continue
    case "$(sed 's/"[^"]*"//g' <<<"$call")" in *//* | */\**) return 1 ;; esac
    case "$call" in
      *path:*)
        [[ "$call" =~ path:[[:space:]]*\"([^\"]+)\"[[:space:]]*\)?$ ]] || return 1
        rel="$(norm_path "$1/${BASH_REMATCH[1]}")" || return 1
        printf 'path\t%s\n' "$rel" ;;
      *url:*)
        [[ "$call" =~ url:[[:space:]]*\"([^\"]+)\" ]] || return 1
        printf 'url\t%s\n' "$(url_key <<<"${BASH_REMATCH[1]}")" ;;
      # A call naming neither as a label written plainly (path : with a space, a registry id) is
      # one these cases do not read, and so not taken for no dependency.
      *) return 1 ;;
    esac
  done < <(grep -o '\.package([^)]*)\{0,1\}' <<<"$flat" || true)
}

# linked_set — the packages a target the Topo scheme reaches links, on either side: those
# project.yml names for its targets and each one's .package(path:), followed, as plain paths in
# $linked; the URLs their manifests name in $linked_urls. Non-zero, saying why, when a linked
# package's manifest cannot be read at either commit or names what deps cannot read.
linked_set() {
  local dirs dep rev seen more found line kind
  [ -n "${linked_done:-}" ] && return 0
  project_docs || { because="which packages the app links could not be read: $because"; return 1; }
  dirs="$(jq -r --slurpfile a "$scratch_dir/project.base.json" --slurpfile b "$scratch_dir/project.head.json" -n "$jq_lib"'
    [$a[0], $b[0] | . as $d | named(reach; $d) as $n | ($d.packages // {}) | to_entries[] | select(IN(.key; $n[]))
      | (.value.path // empty) | v] | unique[]' 2>/dev/null)" \
    || { because="which packages the app links could not be read"; return 1; }
  linked=""
  linked_urls=""
  while [ -n "$dirs" ]; do
    dep="${dirs%%$'\n'*}"
    if [ "$dep" = "$dirs" ]; then dirs=""; else dirs="${dirs#*$'\n'}"; fi
    dep="$(norm_path "$dep")" || { because="project.yml or a manifest names a package path outside the repository"; return 1; }
    case $'\n'"$linked" in *$'\n'"$dep"$'\n'*) continue ;; esac
    linked="$linked$dep"$'\n'
    found=0
    for rev in "$base_rev" "$head_rev"; do
      side "$rev" "$dep/Package.swift" "$scratch_dir/dep" && seen=0 || seen=$?
      case "$seen" in
        0) found=1
           more="$(deps "$dep" "$scratch_dir/dep")" \
             || { because="$dep/Package.swift names a .package( that is not a plain literal inside the repository"; return 1; }
           while IFS=$'\t' read -r kind line; do
             case "$kind" in
               path) dirs="$dirs${dirs:+$'\n'}$line" ;;
               url) linked_urls="$linked_urls$line"$'\n' ;;
             esac
           done <<<"$more" ;;
        1) ;;
        *) because="$dep/Package.swift could not be read"; return 1 ;;
      esac
    done
    # The path as git has it: one spelt in another case, or a folder with no manifest, is not followed.
    [ "$found" = 1 ] || { because="the linked package $dep has no Package.swift git has at either commit under that spelling"; return 1; }
  done
  [ -n "$linked" ] || { because="project.yml names no package a Topo-scheme target links"; return 1; }
  linked_done=1
}

read_manifest() {
  local path="$1" dir which base head
  [[ "$path" =~ ^Packages/[^/]+/Package\.swift$ ]] || { because="$path is not a package's own manifest"; return 1; }
  dir="${path%/Package.swift}"
  both "$path" manifest || return 1
  # Text the comment stripping could misread is not judged at all: a slash or a quote left once
  # each string literal is put out of the way and // comments are taken out is a regex literal, a
  # division or a string the readers do not pair, and is refused too. Each check reads a whole
  # captured text, since a grep -q that stops early would end its pipe's writer under pipefail.
  local bare
  for which in base head; do
    bare="$(sed -E 's/"([^"\\]|\\.)*"/S/g; s#//.*##' "$scratch_dir/manifest.$which")" || { because="its text could not be read"; return 1; }
    if grep -q '/\*\|"""\|#"\|#/\|'$'\r' "$scratch_dir/manifest.$which" || grep -q '[/"]' <<<"$bare"; then
      because="$path holds a block comment, a raw or multi-line string, a regex literal or a carriage return at the $which commit, which the readers do not take apart"
      return 1
    fi
  done
  base="$(manifest_text < "$scratch_dir/manifest.base")" || { because="its text could not be read"; return 1; }
  head="$(manifest_text < "$scratch_dir/manifest.head")" || { because="its text could not be read"; return 1; }
  if [ -n "$base" ] && [ "$base" = "$head" ]; then
    verdict=none
    because="$path: the two are equal but for comments"
    return 0
  fi
  linked_set || { because="$path changed, and $because"; return 1; }
  case $'\n'"$(lower <<<"$linked")"$'\n' in
    *$'\n'"$(lower <<<"$dir")"$'\n'*) verdict=all; because="$path changed, and the app links $dir" ;;
    *) verdict=others; because="$path changed, and no target the Topo scheme reaches links $dir" ;;
  esac
}

# A package's URL as a pin and project.yml both say it: lower case, no trailing slash or .git.
url_key() { tr '[:upper:]' '[:lower:]' | sed -e 's#/*$##' -e 's#\.git$##'; }

read_pins() {
  local path="$1" changed urls location key line url linked app="" outside=""
  both "$path" pins || return 1
  [ "$(jq -s length "$scratch_dir/pins.base" 2>/dev/null)" = 1 ] && [ "$(jq -s length "$scratch_dir/pins.head" 2>/dev/null)" = 1 ] \
    || { because="$path is not one JSON document at both commits"; return 1; }
  changed="$(jq -r --slurpfile a "$scratch_dir/pins.base" --slurpfile b "$scratch_dir/pins.head" -n '
    ($a[0] | del(.originHash)) as $a | ($b[0] | del(.originHash)) as $b
    | if ($a.pins | type) != "array" or ($b.pins | type) != "array"
         or any($a.pins[], $b.pins[]; (.identity | type) != "string" or (.location | type) != "string") then error("no pins")
      elif ($a | del(.pins)) != ($b | del(.pins)) then "*"
      else
        ([$a.pins[] | {(.identity): .}] | add // {}) as $x | ([$b.pins[] | {(.identity): .}] | add // {}) as $y
        | ($x | keys) + ($y | keys) | unique[] | select($x[.] != $y[.]) | ($x[.].location // $y[.].location)
      end' 2>/dev/null)" \
    || { because="$path is not a list of pins jq can read"; return 1; }
  if [ -z "$changed" ]; then verdict=none; because="$path: the pins are equal but for originHash"; return 0; fi
  [ "$changed" != "*" ] || { because="$path changed outside its pins"; return 1; }
  linked_set || { because="$path changed, and $because"; return 1; }
  # <url> <tab> yes when a target the Topo scheme reaches names the package, or no target does.
  urls="$(jq -r --slurpfile a "$scratch_dir/project.base.json" --slurpfile b "$scratch_dir/project.head.json" -n "$jq_lib"'
    [$a[0], $b[0] | . as $d | named(reach; $d) as $r | named(names("targets"; $d); $d) as $any
      | ($d.packages // {}) | to_entries[] | select(.value.url)
      | "\(.value.url | v)\t\(if IN(.key; $r[]) or (IN(.key; $any[]) | not) then "yes" else "no" end)"] | .[]' 2>/dev/null)" \
    || { because="$path changed, and project.yml's packages could not be read"; return 1; }
  while IFS= read -r location; do
    key="$(url_key <<<"$location")"
    line=""
    while IFS=$'\t' read -r url linked; do
      [ -n "$url" ] || continue
      [ "$(url_key <<<"$url")" != "$key" ] || line="$line $linked"
    done <<<"$urls"
    case $'\n'"$linked_urls" in *$'\n'"$key"$'\n'*) line="$line yes" ;; esac
    case "$line" in
      "") app="$app, $location (which project.yml names no package for)" ;;
      *yes*) app="$app, $location (the app's)" ;;
      *) outside="$outside, $location" ;;
    esac
  done <<<"$changed"
  if [ -n "$app" ]; then
    verdict=all; because="$path: the pin of ${app#, } changed"
  else
    verdict=others; because="$path: only the pin of ${outside#, }, which only targets outside the Topo scheme name, changed"
  fi
}

read_workflow() {
  local path="$1" which saved out
  both "$path" workflow || return 1
  for which in base head; do
    saved="$because"
    yaml_json "$scratch_dir/workflow.$which" "$scratch_dir/workflow.$which.json" \
      || { because="$path at the $which commit: $because"; return 1; }
    because="$saved"
  done
  out="$(jq -r --slurpfile a "$scratch_dir/workflow.base.json" --slurpfile b "$scratch_dir/workflow.head.json" -n "$jq_lib"'
    def lists: if type == "array" then map(if (.id | v) == "suites" then del(.env.SUITE_RULES)
                                          elif (.id | v) == "lane" then del(.env.VOICE_PATHS, .env.PRESS_PATHS) else . end) else . end;
    def strip: del(.jobs.review_cap, .jobs.codex, .jobs.post_feedback, .jobs.reviewer_ran, .jobs.review_gate)
               | if (.jobs.select | type) == "object" then .jobs.select.steps |= lists else . end;
    ($a[0] | strip) as $x | ($b[0] | strip) as $y
    | if $x == $y then "scripts|only comments, SUITE_RULES, VOICE_PATHS, PRESS_PATHS or the review jobs changed, whose tests the scripts suite runs"
      else "all|\([($x | keys) + ($y | keys) | unique[] as $k | select($x[$k] != $y[$k])
                  | if $k == "jobs" then ([($x.jobs // {} | keys) + ($y.jobs // {} | keys) | unique[] | select($x.jobs[.] != $y.jobs[.]) | "job " + .] | join(", ")) else $k end]
                 | join(", ")) changed" end' 2>/dev/null)" \
    || { because="jq could not compare the two workflows"; return 1; }
  case "$out" in scripts\|* | all\|*) ;; *) because="jq gave no verdict"; return 1 ;; esac
  verdict="${out%%|*}"
  because="$path: ${out#*|}"
}

# read_by_content <path> — the reader for the path, at base_rev and head_rev.
read_by_content() {
  verdict=all
  because=""
  [ -n "$base_rev" ] && [ -n "$head_rev" ] \
    || { because="it is read by what changed in it, and no commits were given to read it at"; return 1; }
  scratch || { because="no scratch directory could be made to read it in"; return 1; }
  # With no yq that reads, no path read by content is judged, even one a reader could settle without it.
  yq_ok || return 1
  case "$1" in
    project.yml) read_project ;;
    Packages/*/Package.swift) read_manifest "$1" ;;
    Topo.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved) read_pins "$1" ;;
    .github/workflows/pr-validate.yaml) read_workflow "$1" ;;
    *) because="no reader knows $1"; return 1 ;;
  esac
}
paths=()
while IFS= read -r path; do
  [ -z "$path" ] || paths+=("$path")
done <<< "$changed"
[ "${#paths[@]}" -gt 0 ] || all "no changed paths were read, so every suite runs"

# Each suite with the first path that asked for it, which is the reason given for it: why[i] is
# jobs[i]'s. (Indexed, not associative: the test also runs under macOS's bash 3.2.)
why=("" "" "" "")
for path in "${paths[@]}"; do
  rule="no rule"
  wanted="${every[*]}"
  for i in "${!globs[@]}"; do
    # shellcheck disable=SC2053 # the pattern is a glob on purpose
    if [[ "$path" == ${globs[$i]} ]]; then
      rule="${globs[$i]}"
      wanted="${needs[$i]}"
      break
    fi
  done
  if [ "$wanted" = read ]; then
    verdict=all
    because=""
    read_by_content "$path" || verdict=all
    [ -n "$because" ] || because="it could not be judged"
    case "$verdict" in
      none) wanted="" ;;
      others | scripts) wanted="$verdict" ;;
      *) verdict=all; wanted="${every[*]}" ;;
    esac
    rule="$rule, read: $because"
  fi
  for j in "${!jobs[@]}"; do
    case " $wanted " in
      *" ${jobs[$j]} "*) [ -n "${why[$j]}" ] || why[j]="$path ($rule)" ;;
    esac
  done
done

# `others` runs the scripts' tests itself: `scripts` is for a change that needs nothing more.
[ -z "${why[2]}" ] || why[3]=""
for j in "${!jobs[@]}"; do
  if [ -n "${why[$j]}" ]; then echo "${jobs[$j]}=true"; else echo "${jobs[$j]}=false"; fi
done
# The reason names each path once, with the suites it brought in: `topo_unit, topo_ui for <path>`.
reason=""
for j in "${!jobs[@]}"; do
  [ -n "${why[$j]}" ] || continue
  named=""
  for k in "${!jobs[@]}"; do
    [ "${why[$k]}" = "${why[$j]}" ] || continue
    [ "$k" -ge "$j" ] || continue 2
    named="$named, ${jobs[$k]}"
  done
  reason="$reason; ${named#, } for ${why[$j]}"
done
if [ -z "$reason" ]; then
  echo "reason=none of the ${#paths[@]} changed paths needs a suite"
else
  echo "reason=${reason#; }"
fi
