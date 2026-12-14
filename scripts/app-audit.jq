# Each probe produces copies and/or explanations for checks it could not finish.
def copy($source; $match):
  {source: $source, match: $match, paths: [], problems: []};

def unchecked($source; $reason):
  {source: $source, reason: $reason};

def flatpak_inventory:
  if . == null then {rows: [], error: "Flatpak inventory unavailable"}
  else
    split("\n") | map(split("\t")) as $rows
    | ($rows | map(select(length == 2 and (.[0] | test("^[A-Za-z0-9_-]+(\\.[A-Za-z0-9_-]+){2,}$"))
                          and (.[1] | test("^[A-Za-z0-9][A-Za-z0-9_.-]*$"))))) as $valid
    | {rows: ($valid | unique)}
    | if $valid != $rows then .error = "malformed Flatpak inventory" else . end
  end;

def flatpaks($inv; $preferred):
  ("system", "user") as $scope
  | .scope = $scope
  | . as $expected
  | $inv[$scope] as $list
  | (if $list.error then unchecked($expected; $list.error) else empty end),
    ($list.rows[] | select(.[0] == $expected.appId)
      | ($expected + {remote: .[1]}) as $actual
      | copy($actual; if $actual == $preferred then "preferred" else "other" end));

def row($inv):
  .preferred as $preferred
  | [(.preferred, .fallbacks[]?, .alternatives[])
     | if .type == "flatpak" then flatpaks($inv; $preferred)
       else unchecked(.; "check not yet implemented") end] as $evidence
  | ($evidence | map(select(has("match"))) | unique
      | if $preferred.type == "file" then map(.match = "detection-only") else . end) as $copies
  | ($evidence | map(select(has("reason"))) | unique) as $unchecked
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
      (if .problems != [] then " \(.problems | join(", "))" else "" end)),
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
| {system: ($raw.system | flatpak_inventory), user: ($raw.user | flatpak_inventory)} as $inv
| {apps: ($catalog.apps | map(row($inv)))}
| (if $mode == "json" then . else terminal end),
  (if any(.apps[]; .unchecked != []) then "" | halt_error(1) else empty end)
