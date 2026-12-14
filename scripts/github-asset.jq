# One /releases/latest response supplies both the download ID and digest.
select(length == 1) | .[0]
| select(.draft == false and .prerelease == false and
    (.tag_name | type == "string" and test("\\S") and (test("[[:cntrl:]]") | not)) and
    (.published_at | type == "string" and (. == (fromdateiso8601 | todateiso8601))) and
    (.assets | type == "array"))
| .tag_name as $tag
| [.assets[] | select(.name == $asset)] | select(length == 1) | .[0]
| select(.state == "uploaded" and
    (.id | type == "number" and (tostring | test("\\A[1-9][0-9]*\\z"))) and
    (.digest | type == "string" and test("\\Asha256:[0-9a-fA-F]{64}\\z")))
| [$tag, .id, (.digest[7:] | ascii_downcase)] | @tsv
