def source_label:
  if .type == "flatpak" then "\(.scope) \(.remote) \(.appId)"
  elif .type == "file" then "\(.root)/\(.path)"
  elif .type == "download" then "\(.repository) \(.asset) → \(.package // (.root + "/" + .path))"
  else "\(.type) \(.package)" + (if .repo then " (\(.repo))" else "" end) end;

def preview($app):
  "\($app.name) (\($app.id))" as $name
  | if length != 1 then {text:"\($name) · review · expected one audit row", review:true}
    else .[0]
    | if .status == "missing" and .copies == [] and .findings == [] and .unchecked == []
      then {text:"\($name) · would install · \($app.preferred | source_label)"}
      elif .status == "found" and (.copies | length) > 0 then
        {text:"\($name) · skip · found \([.copies[].source | source_label] | join(", "))",
         review:(.unchecked != [] or .findings - ["different-source"] != [])}
      else {text:"\($name) · review · absence unconfirmed", review:true} end
    end;

if length != 1 or (.[0].apps | type) != "array" then error("invalid audit report") end
| .[0].apps as $rows
| [$selected[] as $app | [$rows[] | select(.id == $app.id)] | preview($app)]
| .[].text, (if any(.[]; .review) then "" | halt_error(1) else empty end)
