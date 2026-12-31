-- Pixel art adapted from toZyn/burpy-cli, Apache-2.0. Each change is a one-based pixel offset and palette key.
local palette = {
  [" "] = "39;41;43",
  ["O"] = "66;84;64",
  ["A"] = "104;142;91",
  ["B"] = "137;174;115",
  ["C"] = "169;195;143",
  ["D"] = "195;215;169",
  ["E"] = "220;233;202",
  ["X"] = "103;138;88",
  ["K"] = "33;43;36",
  ["W"] = "242;244;219",
  ["P"] = "221;215;184",
  ["R"] = "194;171;139",
  ["L"] = "114;102;86",
  ["M"] = "151;133;109",
  ["H"] = "192;174;146",
  ["S"] = "49;69;63",
  ["V"] = "91;126;107",
  ["T"] = "177;212;161",
  ["Z"] = "33;35;36",
}
local mini = {
  pixels = table.concat({
    "    XX      ",
    "   DDCBX    ",
    "  DECCBAO   ",
    "  CWKCWKO   ",
    "  CPCKBRO   ",
    "   CDDCO    ",
    "  CCDDBAO   ",
    "  EDHHMD    ",
    "   SVVSL    ",
    " BBHHHMLL   ",
    "  CBLLLBO   ",
    "   ZZZZZ    ",
  }),
  idle = {
    cycle = { 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2 },
    "",
    "40K43K",
  },
  thinking = { cycle = { 1, 1, 1, 1, 2, 2, 2, 2 }, "11D", "23D" },
  typing = { cycle = { 1, 1, 2, 3, 4, 4 }, "101T", "102T", "92E102T", "92E103T" },
  sleep = { cycle = { 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2 }, "11D40K43K", "23D40K43K" },
  speaking = { cycle = { 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2 }, "66K", "" },
}
local large = {
  pixels = table.concat({
    "                            ",
    "               XX           ",
    "          XEEEEED           ",
    "         EEEEEEEDDDXX       ",
    "        EDDDEEEEDDDDX       ",
    "       OEEEEEEEEDDDDO       ",
    "       EEEWKEEEDDWKDC       ",
    "       EEEKKEEDDDKKCC       ",
    "       EEEKKEEEODKKCC       ",
    "       EEEEEEEEDDDCCC       ",
    "       OPPEEAEDDADRRO       ",
    "        EEEEDKKKCCCC        ",
    "         DDDDDDCCCC         ",
    "         EEOCCCOCDD         ",
    "       EEDEEEEEDDDEED       ",
    "       EELHHHHHHHHHLD       ",
    "      OEDLVSSSSSSSOLDO      ",
    "       DDLVSSVVVSSOLC       ",
    "    EEEDDDVSSSTSSSOCC       ",
    "   OEEEDDLSSSSSSSSOL        ",
    "    DDDDDLLLLLLLLLLL        ",
    "       OMHHHLLLLLHHMM       ",
    "    ZZZZZLLLLLLLLLLLZZZZZ   ",
    "              Z             ",
  }),
  idle = {
    cycle = { 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 1, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 2, 1, 1, 1, 1, 1, 1, 1, 3, 3, 3 },
    "",
    "405D406D407D",
    "179E180E186D187D206K213K235E236O242D243C",
  },
  thinking = {
    cycle = {
      1,
      1,
      1,
      1,
      2,
      2,
      2,
      2,
      3,
      3,
      3,
      3,
      4,
      4,
      4,
      4,
      2,
      2,
      2,
      2,
      5,
      5,
      5,
      5,
      4,
      4,
      4,
      4,
      6,
      6,
      6,
      6,
      5,
      5,
      5,
      5,
      1,
      1,
      1,
      1,
      6,
      6,
      6,
      6,
      3,
      3,
      3,
      3,
    },
    "108E138A140A405D406D407D",
    "110E136A140A405D406D407D",
    "112E136A138A179E180W181K186D187W188K207E209K214D216K235E237K242D244K405D406D407D",
    "108E138A140A179E180W181K186D187W188K207E209K214D216K235E237K242D244K405D406D407D",
    "112E136A138A405D406D407D",
    "110E136A140A179E180W181K186D187W188K207E209K214D216K235E237K242D244K405D406D407D",
  },
  typing = {
    cycle = { 1, 1, 2, 2, 3, 3, 4, 4, 5, 5, 6, 6 },
    "405D406D407D488V489V496D497D513E514E516T519S524L",
    "405D406D407D485E486E488V489V513C514L517T519S524D525D",
    "405D406D407D485E486E488V489V496D497D513C514L518T519S524L",
    "405D406D407D488V489V496D497D513E514E524L",
    "405D406D407D485E486E488V489V513C514L519S520T524D525D",
    "405D406D407D485E486E488V489V496D497D513C514L516T519S524L",
  },
  sleep = {
    cycle = {
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      1,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      2,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      3,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
      4,
    },
    "136D137D138D165D179E180E186D187D192D193D194D206K213K235E236O242D243C",
    "108D109D110D137D164D165D166D179E180E186D187D206K213K235E236O242D243C405D406D407D",
    "26A27A28A55A82A83A84A136D137D138D165D179E180E186D187D192D193D194D206K213K235E236O242D243C",
    "26A27A28A55A82A83A84A108D109D110D137D164D165D166D179E180E186D187D206K213K235E236O242D243C405D406D407D",
  },
  speaking = {
    cycle = { 1, 1, 1, 2, 2, 2, 3, 3, 3, 4, 4, 4 },
    "324C350C351C405D406D407D",
    "350K351K352K405D406D407D",
    "350K351P352K405D406D407D",
    "350C351C405D406D407D",
  },
}
local cache = {}
return function(small, state, frame, color)
  local art, w = small and mini or large, small and 12 or 28
  local motion = art[state]
  local patch = motion[motion.cycle[frame % #motion.cycle + 1]]
  local id = w .. tostring(color) .. patch
  if cache[id] then
    return cache[id]
  end
  local pixels, rows = {}, {}
  for i, c in patch:gmatch("(%d+)(.)") do
    pixels[tonumber(i)] = c
  end
  local function pixel(i)
    return pixels[i] or art.pixels:sub(i, i)
  end
  for row = 0, #art.pixels - 1, 2 * w do
    local line, last = "", ""
    for i = row + 1, row + w do
      local a, b = pixel(i), pixel(i + w)
      if color then
        local style = "\27[38;2;" .. palette[a] .. "m\27[48;2;" .. palette[b] .. "m"
        line = line .. (style == last and "" or style) .. "▀"
        last = style
      else
        line = line .. (a == " " and b == " " and " " or (a == " " or b == " ") and "▒" or "█")
      end
    end
    rows[#rows + 1] = line
  end
  cache[id] = rows
  return rows
end
