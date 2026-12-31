-- Each cell combines two vertical pixels. Keep the silhouette legible at 12 columns.
local colors = {
  ["."] = "26;29;34",
  e = "142;99;77",
  E = "193;140;101",
  f = "245;216;169",
  F = "255;236;201",
  w = "255;250;235",
  n = "45;39;40",
  b = "232;152;132",
  c = "104;200;183",
  g = "250;199;102",
}
local face = {
  "...EEffEE...",
  ".EEffffffEE.",
  "EEfffFFfffEE",
  "EefffFFfffeE",
  "EefwnFFnwfeE",
  "eefnnFFnnfee",
  ".ebFwwwwFbe.",
  "..FwwnnwwF..",
  "...FwnnwF...",
  "...cFbbFc...",
  "....ccgc....",
  "......g.....",
}
local cache = {}
return function(state, frame, rgb)
  local blink = state == "sleep" or frame % 72 >= 69
  local active = state == "typing" and frame % 10 < 5
  local id = tostring(blink) .. tostring(active) .. tostring(rgb)
  if cache[id] then
    return cache[id]
  end
  local lines = {}
  local function pixel(x, y)
    if blink and (x == 4 or x == 5 or x == 8 or x == 9) and y == 5 then
      return "f"
    end
    if active and y == 10 and (x == 6 or x == 7) then
      return "F"
    end
    return face[y]:sub(x, x)
  end
  for y = 1, 12, 2 do
    local row, last = "", ""
    for x = 1, 12 do
      local a, b = pixel(x, y), pixel(x, y + 1)
      if rgb then
        local style = "\27[38;2;" .. colors[a] .. "m\27[48;2;" .. colors[b] .. "m"
        row = row .. (style == last and "" or style) .. "▀"
        last = style
      else
        row = row .. (a == "." and b == "." and " " or (a == "n" or b == "n") and "█" or "░")
      end
    end
    lines[#lines + 1] = row
  end
  cache[id] = lines
  return lines
end
