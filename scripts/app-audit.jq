# Each probe produces copies and/or explanations for checks it could not finish.
def copy($source; $match):
  {source: $source, match: $match, paths: [], problems: []};

def unchecked($source; $reason):
  {source: $source, reason: $reason};

def inventory($name; valid):
  if . == null then {rows: [], error: "\($name) inventory unavailable"}
  else
    split("\n") | map(split("\t")) as $rows
    | ($rows | map(select(length == 2 and valid))) as $valid
    | {rows: ($valid | unique)}
    | if $valid != $rows then .error = "malformed \($name) inventory" else . end
  end;

def flatpak_inventory:
  if . != null then split("\n") | map(split("\t")) end;

def flatpaks($inv; $preferred):
  ("system", "user") as $scope
  | .scope = $scope
  | . as $expected
  | $inv[$scope] as $list
  | if $list == null then unchecked($expected; "Flatpak inventory unavailable")
    else $list[] | select(.[0] == $expected.appId)
      | if length != 3 then unchecked($expected; "cannot verify Flatpak deployment")
        else ($expected + {remote: .[1]}) as $actual
        | copy($actual; if $actual == $preferred then "preferred" else "other" end) + {ref: .[2]}
        end
    end;

# Read only DNF5's generated NEVRA -> from_repo entries. An unfamiliar layout
# leaves origins unknown without discarding the installed RPM inventory.
def rpm_origins:
  if . == null or (startswith("version = \"1.0\"\n\n[nevras]\n") | not) then {}
  else [split("\n")[3:][]
        | capture("^\"(?<key>[^\"\\\\]+)\" = \\{from_repo = \"(?<value>[A-Za-z0-9@_.:+-]+)\"\\}$")]
       | from_entries end;

def valid_rpm:
  .[0] as $name
  | ($name | test("^[A-Za-z0-9_.+-]+$")) and (.[1] | startswith($name + "-"))
    and (.[1] | ltrimstr($name + "-") |
      if $name == "gpg-pubkey" then test("^[a-f0-9]+-[a-f0-9]+$")
      else test("^[^[:space:]-]+-[^[:space:]-]+\\.[A-Za-z0-9_]+$") end);

def rpm_inventory:
  (.origins | rpm_origins) as $origins
  | .rpm | inventory("RPM"; valid_rpm)
  | .rows |= map({package: .[0], repo: $origins[.[1]]});

def repo_matches($required; $actual):
  $required == null or $required == $actual or
  ($required == "fedora" and $actual == "updates") or
  (($required | IN("rpmfusion-free","rpmfusion-nonfree")) and $actual == $required + "-updates");

def rpm_source:
  {type:"dnf", package} + (if .repo then {repo} else {} end);

def rpms($list; $preferred):
  . as $expected
  | (if $list.error then unchecked(.; $list.error) else empty end),
    ($list.rows[] | select(.package == $expected.package)
     | rpm_source as $source
     | if $expected.repo and .repo == null then
         copy($source; "unverified"), unchecked($expected; "installed RPM origin unknown")
       elif $expected == $preferred and repo_matches($expected.repo; .repo) then
         copy($source; "preferred")
       else copy($source; "other") end);

def executable($file; $match):
  copy(.; $match)
  | .paths = [$file.path]
  | .owner = $file.owner
  | .identity = ($file.identity | select(length > 0) // null)
  | .problems = [$file.problem | select(length > 0)];

def file_key: .root + "/" + .path;

def files($inv; $preferred):
  $inv.files[file_key] as $file
  | (if $file == null then unchecked(.; "file inventory unavailable")
     elif $file.error != "" then unchecked(.; $file.error) else empty end),
    (if $file and ($file.identity != "" or $file.problem != "") then
       {type:"file",root,path}
       | executable($file; if $preferred.type == "go" and $file.build == "?" then "unverified" else "other" end)
     else empty end);

def go_tools($inv; $preferred; $sources):
  ("go/" + .package, ($sources[] | select(.root) | file_key)) as $key
  | $inv.files[$key] as $file
  | if $file == null or $file.build == "?" then unchecked(.; "Go build metadata unavailable")
    elif $file.build == .package then
      executable($file; if . == $preferred then "preferred" else "other" end)
    elif ($key | startswith("go/")) and ($file.error != "" or $file.problem != "") then
      unchecked(.; "cannot verify Go executable")
    else empty end;

def managed($list; $preferred):
  if $list == null then unchecked(.; "\(.type) inventory unavailable")
  else . as $expected
    | (if . == $preferred then "preferred" else "other" end) as $match
    | ($list[] | select(.package == null or .package == $expected.package)) as $file
    | (if $file.error != "" then unchecked(.; $file.error) else empty end),
      (if $file.path == null then empty
       elif $file.path == "" then copy(.; $match)
       else executable($file; $match) end | .venv = $file.venv)
  end;

# Prefer managed evidence when several paths point to one executable.
def combine_paths:
  min_by(.source.type == "file") + {paths: ([.[].paths[]] | unique), problems: ([.[].problems[]] | unique)};

def merge_copies:
  [.[] | select(.source.type == "dnf")] as $rpms
  | group_by(.identity // [.source,.venv,.ref])
  | map([.[] | .owner | select(. != "" and . != null)] as $owners
        | ($rpms | map(select(.source.package | IN($owners[]))) | first) as $rpm
        | combine_paths | del(.identity, .owner)
        | if $rpm then .source = $rpm.source | .match = $rpm.match
          elif $rpms != [] and ($owners | index("?")) then
            unchecked(.source; "RPM ownership unknown")
          else . end)
  | group_by([.source,.venv,.ref])
  | map((if .[0].reason or .[0].source.type == "go" then .[] else combine_paths end)
        | del(.venv));

def observe($inv; $preferred; $sources):
  . as $expected
  | (if .type == "flatpak" then flatpaks($inv; $preferred)
     elif .type == "dnf" or .format == "rpm" then rpms($inv.rpm; $preferred)
     elif .root then files($inv; $preferred)
     elif .type == "go" then go_tools($inv; $preferred; $sources)
     else managed($inv[.type]; $preferred) end)
  | if .match and $expected.type == "download" and $expected == $preferred then
      (.match = "unverified"), unchecked($expected; "download origin unverified")
    else . end;

def row($inv):
  .preferred as $preferred
  | [.preferred, .fallbacks[]?, .alternatives[]] as $sources
  | [$sources[] | observe($inv; $preferred; $sources)] as $evidence
  | ($evidence | map(select(has("match"))) | merge_copies) as $merged
  | ($merged | map(select(has("match")))
      | if $preferred.type == "file" then map(.match = "detection-only") else . end) as $copies
  | ($evidence + $merged | map(select(has("reason"))) | unique) as $unchecked
  | {id, name, default, preferred, copies: $copies, unchecked: $unchecked,
     status: (if $copies != [] then "found" elif $unchecked != [] then "unknown" else "missing" end),
     findings: [
       (if ($copies | length) > 1 then "duplicate" else empty end),
       (if any($copies[]; .match == "other") then "different-source" else empty end),
       (if any($copies[]; .source.appId == "com.github.qarmin.czkawka") then "legacy" else empty end),
       (if any($copies[]; .problems != []) then "broken" else empty end)
     ]};

def group_name:
  if .default then "default" elif .preferred.type == "file" then "detection-only" else "opt-in" end;

def source_label:
  if .type == "flatpak" then "\(.scope) \(.remote) \(.appId)"
  elif .root then "\(.root)/\(.path)"
  else "\(.type) \(.package)" + (if .repo then " (\(.repo))" else "" end) end;

def terminal:
  (.apps[] |
    (["\(.name) (\(.id))", group_name, .status, .findings[]] | join(" · ")),
    "  Preferred  \(.preferred | source_label)",
    (.copies[] | "  Found      \(.source | source_label) [\(.match)]" +
      (if .ref then " \(.ref)" else "" end) +
      (if .problems != [] then " \(.problems | join(", "))" else "" end) +
      (if (.paths | length) > 1 or (.paths != [] and .source.root == null)
       then " \(.paths | join(", "))" else "" end)),
    (.unchecked[] | "  Unchecked  \(.source | source_label) — \(.reason)")),
  "",
  ([.apps[] | select(.status == "missing") | group_name] |
    "Missing defaults: \(map(select(. == "default")) | length)",
    "Absent opt-ins: \(map(select(. == "opt-in")) | length)",
    "Absent detection-only: \(map(select(. == "detection-only")) | length)"),
  "Apps with unchecked sources: \([.apps[] | select(.unchecked != [])] | length)",
  ([.apps[].findings[]] | group_by(.)[] | "\(.[0]): \(length)");

.[0] as $catalog
| (.[1:] | add // {}) as $raw
| {system: ($raw.system | flatpak_inventory), user: ($raw.user | flatpak_inventory),
   rpm: ($raw | rpm_inventory), files: $raw.files, cargo: $raw.cargo, npm: $raw.npm, pipx: $raw.pipx} as $inv
| {apps: ($catalog.apps | map(row($inv)))}
| (if $mode == "json" then . else terminal end),
  (if any(.apps[]; .unchecked != []) then "" | halt_error(1) else empty end)
