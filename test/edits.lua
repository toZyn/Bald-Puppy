local edit = require("edit")
local json = require("cjson.safe")
local n = 0
for line in io.lines("test/edits.jsonl") do
  local row = assert(json.decode(line))
  local ok, result = pcall(edit.apply, row[1], row[2])
  n = n + 1
  assert((ok and result or json.null) == row[3], "Pi edit fixture " .. n)
end
assert(n == 288)
local spec = edit.prepare({ oldText = "a", newText = "b", edits = '{"oldText":"c","newText":"d"}' })
assert(#spec.edits == 2 and spec.oldText == nil)
assert(edit.apply("\239\187\191ac", spec.edits) == "\239\187\191bd")
assert(edit.apply("ﬃ test", { { oldText = "ffi", newText = "Y" } }) == "Y test")
print(n .. " differential edits ok")
