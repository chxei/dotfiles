# Run with jq -e -s -f scripts/validate-apps.jq apps.json
def check(condition; message):
  if condition then . else error(message) end;

def fields($required; $optional):
  check(type == "object"; "expected an object")
  | ($required - keys) as $missing
  | (keys - $required - $optional) as $unknown
  | check($missing == []; "missing \($missing | join(", "))")
  | check($unknown == []; "unknown fields \($unknown | join(", "))");

def matches($pattern):
  type == "string" and test("\\A(?:" + $pattern + ")\\z");

def file_key:
  check(.root | IN("home", "data-bin", "opt"); "invalid root")
  | check(.path | type == "string" and
      (split("/") | length > 0 and all(.[]; matches("[A-Za-z0-9_.+ -]+") and . != "." and . != ".."));
      "expected a safe relative path")
  | ["file", .root, .path];

def rpm_key:
  check(.package | matches("[A-Za-z0-9][A-Za-z0-9_.+-]*"); "invalid RPM package")
  | ["dnf", .package];

def download_key:
  ["type","version","url","sha256","format"] as $required
  | check(.format | IN("binary","archive","rpm","appimage"); "invalid download format")
  | fields($required + (if .format == "rpm" then ["package"] else ["root","path"] end); [])
  | check(.version | matches("v?[0-9][A-Za-z0-9.+_~-]*"); "expected a pinned version")
  | check(.url | matches("https://[A-Za-z0-9][A-Za-z0-9.-]*(?::[0-9]+)?/[^[:space:][:cntrl:]]+"); "invalid HTTPS url")
  | check(.sha256 | matches("[A-Fa-f0-9]{64}"); "invalid sha256")
  | check(.format == "appimage" or
      ([.url, .path // ""] | all(.[]; test("\\.appimage(?:[?#]|$)"; "i") | not));
      "AppImage requires format appimage")
  | if .format == "rpm" then rpm_key else file_key end;

def manager_key:
  fields(["type","package"]; [])
  | (if .type == "npm" then "(?:@[a-z0-9][a-z0-9._-]*/)?[a-z0-9][a-z0-9._-]*"
     elif .type == "pipx" then "[A-Za-z0-9](?:[A-Za-z0-9._-]*[A-Za-z0-9])?"
     elif .type == "go" then "[a-z0-9][a-z0-9.-]*\\.[a-z0-9-]+(?:/[A-Za-z0-9_][A-Za-z0-9_.-]*)+"
     else "[A-Za-z0-9][A-Za-z0-9_-]*"
     end) as $pattern
  | check(.package | matches($pattern); "invalid \(.type) package")
  # Python distribution names are case-insensitive with equivalent separators.
  | if .type == "pipx" then .package |= (ascii_downcase | gsub("[-_.]+"; "-")) else . end
  | [.type, .package];

# Compare installation targets even when sources use different delivery methods.
def source_key:
  check(type == "object" and has("type"); "missing source type")
  | if .type == "dnf" then
      fields(["type","package"]; ["repo"])
      | check((has("repo") | not) or (.repo | matches("[A-Za-z0-9][A-Za-z0-9._-]*(?:/[A-Za-z0-9][A-Za-z0-9._-]*)?")); "invalid repo")
      | rpm_key
    elif .type == "flatpak" then
      fields(["type","appId","remote","scope"]; [])
      | check(.appId | matches("[a-zA-Z_][a-zA-Z0-9_]*(?:\\.[a-zA-Z_][a-zA-Z0-9_]*)+\\.[a-zA-Z_][a-zA-Z0-9_-]*"); "invalid appId")
      | check(.remote | matches("[A-Za-z0-9][A-Za-z0-9_.-]*"); "invalid remote")
      | check(.scope | IN("system","user"); "invalid scope")
      | ["flatpak", .scope, .appId]
    elif .type | IN("npm","pipx","go","cargo") then manager_key
    elif .type == "file" then
      fields(["type","root","path"]; []) | file_key
    elif .type == "download" then download_key
    else error("unknown source type \(.type)") end;

def source_keys($role):
  .[$role] | to_entries[] | .key as $n | .value
  | try (check($role != "fallbacks" or .type != "file"; "file cannot be a fallback")
         | source_key)
    catch error("\($role)[\($n)]: \(.)");

def validate_app:
  fields(["id","name","default","preferred","alternatives"]; ["fallbacks"])
  | {fallbacks: []} + .
  | check(.id | matches("[a-z0-9]+(?:-[a-z0-9]+)*"); "invalid id")
  | check(.name | type == "string" and test("\\S") and (test("[[:cntrl:]]") | not); "invalid name")
  | check(.default | type == "boolean"; "default must be boolean")
  | check(.alternatives | type == "array"; "alternatives must be an array")
  | check(.fallbacks | type == "array"; "fallbacks must be an array")
  | (.preferred | try source_key catch error("preferred: \(.)")) as $preferred
  | check(.default == false or .preferred.type != "file"; "file cannot be a default")
  | check(.preferred.type != "file" or .fallbacks == []; "detection-only app cannot have fallbacks")
  | check((.id | IN("graalvm","jdk-11") | not) or .preferred.type == "file";
          "\(.id) is detection-only")
  | check(.id != "jdk-latest" or
          (.preferred == {type:"dnf", package:"java-latest-openjdk-jmods", repo:"fedora"}
           and .fallbacks == []); "jdk-latest requires Fedora OpenJDK JMODs without fallbacks")
  | {id, sources: [$preferred, source_keys("fallbacks"), source_keys("alternatives")]};

check(length == 1; "expected exactly one JSON document")
| .[0] | fields(["apps"]; [])
| check(.apps | type == "array"; "apps must be an array")
| [.apps | to_entries[] | .key as $n | .value
   | try validate_app catch error("apps[\($n)]: \(.)")]
| group_by(.id)
| map(check(length == 1; "duplicate id \(.[0].id)") | .[0])
| [.[] | .id as $id | .sources[] | {id: $id, key: .}]
| group_by(.key)
| map(check(length == 1; "duplicate source \(.[0].key) in \(map(.id) | join(", "))"))
| true
