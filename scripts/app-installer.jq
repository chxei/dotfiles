def source_label:
  if .type == "flatpak" then "\(.scope) \(.remote) \(.appId)"
  elif .type == "file" then "\(.root)/\(.path)"
  elif .type == "download" then
    "GitHub \(.format) \(.repository) \(.asset) → \(.package // "\(.root)/\(.path)")"
  else "\(.type) \(.package)" + (if .repo then " (\(.repo))" else "" end) end;

# Repository limits apply to new requests. Existing copies keep the exact
# origin observed by the audit, even when it differs from this policy.
def proposal:
  if .type == "dnf" then
    "dnf \(.package) · " +
    (if (.repo // "fedora") == "fedora" then "fedora or updates"
     else .repo + (if .repo | IN("rpmfusion-free","rpmfusion-nonfree") then " or \(.repo)-updates" else "" end)
          + " · dependencies also from fedora or updates" end)
  elif .type == "cargo" then "cargo \(.package) --locked"
  elif .type == "npm" then "npm install --global \(.package)"
  elif .type == "pipx" then "pipx install \(.package)"
  elif .type == "go" then "go install \(.package)@latest"
  elif .format == "rpm" then source_label + " · dependencies from fedora or updates"
  else source_label end;

def prerequisites:
  if .type == "dnf" then ($dnf_tools | split(" "))
  elif .type == "npm" then ["npm","realpath"]
  elif .type | IN("pipx","go") then [.type] + ($bin_tools | split(" "))
  elif .type == "download" then
    ($download_tools | split(" ")) +
      (if .format == "rpm" then ($dnf_tools | split(" ")) + ["rpmkeys"]
       else ($publish_tools | split(" ")) + (if .format == "archive" then ["python3"] else [] end) end)
  else [.type] end;

def plan:
  (.preferred | prerequisites - $ARGS.positional) as $missing
  | (if $missing != [] then "missing \($missing | join(", "))" else $blockers[.id] end) as $reason
  | {proposed:true, review:($reason != null),
     text:((if $reason then "blocked · " + $reason else "would install" end) + " · " + (.preferred | proposal)),
     details:[.fallbacks[]? | "Conditional fallback · \(proposal)"]};

def string_array:
  type == "array" and all(.[]; type == "string");

def observed_source:
  type == "object" and
  (if .type == "flatpak" then [.scope, .remote, .appId]
   elif .type == "file" then [.root, .path]
   elif .type | IN("dnf", "cargo", "go", "npm", "pipx") then [.package]
   else [null] end | all(.[]; type == "string" and length > 0));

# Validate the selected evidence independently. A gap elsewhere in the report
# does not affect this app, even when the audit exits 1.
def valid_row($app):
  .name == $app.name and .default == $app.default and .preferred == $app.preferred
  and (.findings | string_array)
  and (.copies | type == "array" and all(.[];
      type == "object" and (.source | observed_source)
      and (.match | IN("preferred","other","unverified"))
      and (.paths | string_array) and (.problems | string_array)))
  and (.unchecked | type == "array" and all(.[];
      type == "object" and (.source | type == "object") and (.reason | type == "string")));

def copy_label:
  (.source | source_label)
  + (if .ref then " [\(.ref)]" else "" end)
  + (if .paths != [] and .source.type != "file" then " [\(.paths | join(", "))]" else "" end)
  + (if .match == "unverified" then " (unverified)" else "" end)
  + (if .problems != [] then " (\(.problems | join(", ")))" else "" end);

# A single RPM can confirm the transaction's origin even when the rest of
# the evidence requires review. Only a healthy copy can verify an install.
def found_decision:
  (if (.copies | length) == 1 then .copies[0] else null end) as $single
  | (.status != "found" or $single == null or .unchecked != [] or
     .findings - ["different-source"] != [] or
     $single.match == "unverified" or $single.problems != []) as $review
  | {found:true, review:$review,
     copy:(if $review then null else $single end),
     rpm:(if $single.source.type == "dnf" then $single.source else null end),
     text:([
       (if $apply then empty else "skip" end),
       (if $review then "review" else empty end),
       "found \([.copies[] | copy_label] | join(", "))",
       (.findings[] | if . == "legacy" then "legacy (migration review)" else . end)
     ] | join(" · "))};

def decision($app):
  if length != 1 then {text:"review · expected one audit row, found \(length)", review:true}
  elif (.[0] | valid_row($app) | not) then {text:"review · inconsistent audit row", review:true}
  else .[0]
  | if .status == "missing" and .copies == [] and .findings == [] and .unchecked == [] then
      {missing:true, text:"confirmed missing"}
    elif .copies != [] then found_decision
    else {text:"review · absence unconfirmed", review:true} end
    + {gaps:[.unchecked[] | "Unchecked \(.source | source_label) — \(.reason)"]}
  end;

if length != 1 or (.[0].apps | type) != "array" then error("invalid audit report") end
| .[0].apps as $rows
| [$selected[] as $app
   | [$rows[] | select(type == "object" and .id == $app.id)] | decision($app)
   | if $apply then .
     else (if .missing then $app | plan else . end)
       | .text = "\($app.name) (\($app.id)) · \(.text)" end]
| if $apply then .[0]
  else (.[] | .text, ((.details[]?, .gaps[]?) | "  " + .)),
    (if any(.[]; .proposed) then
      "  Deferred to apply · remote availability, repository trust and release verification"
     else empty end),
    (if any(.[]; .review) then "" | halt_error(1) else empty end)
  end
