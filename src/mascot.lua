-- A 16 x 12 sprite, drawn in pairs of pixels per terminal cell.
local palette = {
  ["."] = "16;17;20",
  e = "125;74;50",
  E = "196;121;70",
  f = "242;178;110",
  F = "255;217;163",
  w = "255;245;223",
  n = "36;28;29",
  b = "249;144;126",
  c = "113;223;195",
  g = "255;201;110",
  s = "124;139;163",
  d = "55;66;86",
  k = "87;102;126",
  h = "193;207;226",
}
local sprite = {
  "..EEffffEE......",
  ".EEfffFFfEE.....",
  "EEefffFFffeE....",
  "EeewnFFFnweE....",
  "EeennFFFnnEE....",
  ".efwwwnnwwf.....",
  "..FwwwbbwwF.....",
  "..Effcccccssssss",
  ".EEffFffFsdhhhhs",
  ".eFwwffwwsddddds",
  ".eeFFwwFFsddcdds",
  "...hhhhhhhhhhhhk",
}
local cache = {}
return function(state, frame, rgb, compact)
  local beat = math.floor(frame / 3) % 4
  local eyes = state == "sleep" or state == "idle" and frame % 56 >= 54
  local id = state .. beat .. tostring(eyes) .. tostring(rgb) .. tostring(compact)
  if cache[id] then
    return cache[id]
  end
  if compact then
    local symbol = ({ waiting = "?", error = "!", sleep = "z", thinking = ("."):rep(beat % 3 + 1) })[state]
      or ""
    local left = state == "typing" and beat % 2 == 0
    if not rgb then
      local face = eyes and "- -" or "• •"
      local rows = {
        "  /‾‾‾\\ " .. symbol,
        " / " .. face .. " \\",
        "(_ ᴥ _)╭───╮",
        "  " .. (left and "ᵕ o" or "o ᵕ") .. "──┴───┘",
      }
      for i, row in ipairs(rows) do
        local _, n = row:gsub("[^\128-\191]", "")
        rows[i] = row .. (" "):rep(12 - n)
      end
      cache[id] = rows
      return rows
    end
    local px = {
      "..EfffEE....",
      ".EfFFFFfE...",
      "EefnFFnfe...",
      "Eefnwwnfe...",
      ".efwnnwfssss",
      "..FwbbFsddds",
      ".eefccfsdcds",
      "..hhhhhhhhhh",
    }
    local function point(x, y)
      if eyes and (x == 4 or x == 7) and y == 3 then
        return "F"
      end
      if y == 1 and x >= 10 and x < 10 + #symbol then
        return state == "error" and "b" or "g"
      end
      if y == 6 and state == "search" and x == 9 + beat % 3 then
        return "c"
      end
      if y == 6 and state == "tool" and x >= 9 and x <= 9 + beat % 3 then
        return "g"
      end
      if y == 7 and x == (left and 4 or 7) then
        return "w"
      end
      return px[y]:sub(x, x)
    end
    local rows = {}
    for y = 1, 8, 2 do
      local row = ""
      for x = 1, 12 do
        row = row .. "\27[38;2;" .. palette[point(x, y)] .. "m\27[48;2;" .. palette[point(x, y + 1)] .. "m▀"
      end
      rows[#rows + 1] = row
    end
    cache[id] = rows
    return rows
  end
  if not rgb then
    local symbol = ({ thinking = "...", waiting = "?", sleep = "Zz", error = "!", search = "o", tool = "+" })[state]
      or ""
    local eyesText = eyes and "- -" or "• •"
    local screen = state == "search" and (" "):rep(beat) .. "o" .. (" "):rep(3 - beat)
      or state == "tool" and ("="):rep(beat + 1) .. (" "):rep(3 - beat)
      or " <> "
    local rows = {
      "  /‾‾‾‾‾\\  " .. symbol,
      " /| " .. eyesText .. " |\\",
      "(_|  ᴥ  |_)",
      "  / ╰─╯ ╭────╮",
      " ( " .. (state == "typing" and beat % 2 == 0 and "ᵕ" or "o") .. "  o│" .. screen .. "│",
      "  ╰─────┴────┴─",
    }
    for i, row in ipairs(rows) do
      local _, n = row:gsub("[^\128-\191]", "")
      rows[i] = row .. (" "):rep(16 - n)
    end
    cache[id] = rows
    return rows
  end
  local function pixel(x, y)
    if eyes and (x == 4 or x == 5 or x == 9 or x == 10) and y == 4 then
      return "f"
    end
    if state == "thinking" and y == 2 and x >= 12 and x % 2 == 0 and x <= 12 + beat * 2 then
      return "g"
    end
    if
      state == "waiting"
      and beat ~= 3
      and ((y == 1 and x >= 13 and x <= 15) or (x == 15 and y == 2) or (x == 14 and (y == 3 or y == 5)))
    then
      return "g"
    end
    if state == "search" and y == 10 and x == 11 + beat then
      return "c"
    end
    if state == "tool" and y == 10 and x > 10 and x <= 11 + beat then
      return "g"
    end
    if state == "typing" and y == 10 and x == (beat % 2 == 0 and 5 or 8) then
      return "f"
    end
    if state == "typing" and y == 9 and x == (beat % 2 == 0 and 5 or 8) then
      return "w"
    end
    if state == "sleep" and y == 2 and x >= 13 and x <= 15 then
      return "s"
    end
    if state == "error" and x == 14 and (y == 1 or y == 2 or y == 4) then
      return "b"
    end
    return sprite[y]:sub(x, x)
  end
  local lines = {}
  for y = 1, 12, 2 do
    local row, last = "", ""
    for x = 1, 16 do
      local a, b = pixel(x, y), pixel(x, y + 1)
      local style = "\27[38;2;" .. palette[a] .. "m\27[48;2;" .. palette[b] .. "m"
      row = row .. (style == last and "" or style) .. "▀"
      last = style
    end
    lines[#lines + 1] = row
  end
  cache[id] = lines
  return lines
end
