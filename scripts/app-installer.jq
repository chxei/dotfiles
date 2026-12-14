def source_label:
  if .type == "flatpak" then "\(.scope) \(.remote) \(.appId)"
  elif .type == "file" then "\(.root)/\(.path)"
  elif .type == "download" then "\(.repository) \(.asset) → \(.package // (.root + "/" + .path))"
  else "\(.type) \(.package)" + (if .repo then " (\(.repo))" else "" end) end;

def string_array:
  type == "array" and all(.[]; type == "string");

# Validate the selected evidence independently. A gap elsewhere in the report
# does not affect this app, even when the audit exits 1.
def valid_row($app):
  .name == $app.name and .default == $app.default and .preferred == $app.preferred
  and (.findings | string_array)
  and (.copies | type == "array" and all(.[];
      type == "object" and (.source | type == "object" and (.type | type == "string"))
      and (.match | IN("preferred","other","unverified"))
      and (.paths | string_array) and (.problems | string_array)))
  and (.unchecked | type == "array" and all(.[];
      type == "object" and (.source | type == "object") and (.reason | type == "string")));

def copy_label:
  (.source | source_label)
  + (if .paths != [] and .source.type != "file" then " [\(.paths | join(", "))]" else "" end)
  + (if .match == "unverified" then " (unverified)" else "" end)
  + (if .problems != [] then " (\(.problems | join(", ")))" else "" end);

def decision($app):
  if length != 1 then {text:"review · expected one audit row, found \(length)", review:true}
  elif (.[0] | valid_row($app) | not) then {text:"review · inconsistent audit row", review:true}
  else .[0]
  | if .status == "missing" and .copies == [] and .findings == [] and .unchecked == [] then
      {text:"would install · \($app.preferred | source_label)"}
    elif .copies != [] then
      (.status != "found" or (.copies | length) != 1 or .unchecked != [] or
       .findings - ["different-source"] != [] or
       any(.copies[]; .match == "unverified" or .problems != [])) as $review
      | {review:$review, text:(["skip", (if $review then "review" else empty end),
          "found \([.copies[] | copy_label] | join(", "))",
          (.findings[] | if . == "legacy" then "legacy (migration review)" else . end)]
          | join(" · "))}
    else {text:"review · absence unconfirmed", review:true} end
    + {details:[.unchecked[] | "Unchecked \(.source | source_label) — \(.reason)"]}
  end;

if length != 1 or (.[0].apps | type) != "array" then error("invalid audit report") end
| .[0].apps as $rows
| [$selected[] as $app
   | [$rows[] | select(type == "object" and .id == $app.id)]
   | decision($app)
   | .text = "\($app.name) (\($app.id)) · \(.text)"]
| (.[] | .text, (.details[]? | "  " + .)),
  (if any(.[]; .review) then "" | halt_error(1) else empty end)
