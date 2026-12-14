# Resolve saved selections before deduplicating, keeping the first occurrence.
if type != "array" or any(.[]; type != "string" or (test("\\A[a-z0-9]+(?:-[a-z0-9]+)*\\z") | not))
then error("expected an array of application IDs")
else
  map(if . == "czkawka" then "krokiet" else . end)
  | reduce .[] as $id ([]; if index($id) then . else . + [$id] end)
end
