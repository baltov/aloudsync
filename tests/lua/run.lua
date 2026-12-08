-- Tests for the plugin's pure modules. Run from the repository root:
--   luajit tests/lua/run.lua
-- (or `make test`). Uses no KOReader code.

package.path = "plugin/aloudsync.koplugin/?.lua;" .. package.path

local failures, count = 0, 0

local function check(name, cond, detail)
    count = count + 1
    if not cond then
        failures = failures + 1
        io.stderr:write("FAIL " .. name .. (detail and (": " .. detail) or "") .. "\n")
    end
end

local function eq(name, got, want)
    check(name, got == want, string.format("got %s, want %s", tostring(got), tostring(want)))
end

local function near(name, got, want, eps)
    check(name, got ~= nil and math.abs(got - want) <= (eps or 1e-9),
        string.format("got %s, want %s", tostring(got), tostring(want)))
end

-- little-endian uint32 ms, the words.bin format written by build_sync.py
local function u32(ms)
    return string.char(ms % 256, math.floor(ms / 256) % 256,
        math.floor(ms / 65536) % 256, math.floor(ms / 16777216) % 256)
end

-------------------------------------------------------------------- text
local text = require("aloudsync_text")

eq("norm drops case and punctuation", text.norm("\"Don't!\""), "dont")
eq("norm keeps digits", text.norm("Chapter 12."), "chapter12")
eq("norm of punctuation only is empty", text.norm("—"), "")

check("sentence end by full stop", text.endsSentence("end."))
check("sentence end by question and quote", text.endsSentence("why?\""))
check("sentence end by curly quote", text.endsSentence("go!\226\128\157"))
check("sentence end by ellipsis char", text.endsSentence("and\226\128\166"))
check("sentence end by bracket", text.endsSentence("(so.)"))
check("comma is not sentence end", not text.endsSentence("well,"))

local arr = { 1, 3, 3, 7 }
eq("lastAtOrBelow below first", text.lastAtOrBelow(arr, 0), 1)
eq("lastAtOrBelow exact", text.lastAtOrBelow(arr, 3), 3)
eq("lastAtOrBelow between", text.lastAtOrBelow(arr, 5), 3)
eq("lastAtOrBelow after last", text.lastAtOrBelow(arr, 99), 4)
eq("lastAtOrBelow empty", text.lastAtOrBelow({}, 5), 1)

-- words.txt and words.bin line up one entry per line; a line that normalises
-- to nothing keeps its slot in words.bin but is not a word of the book string
local words = text.parseWords("The\ncat—\n—\nsat.\nThen\n",
    u32(1000) .. u32(1500) .. u32(1700) .. u32(2250) .. u32(4000))
eq("parse word count", #words.times, 4)
eq("parse book string", words.book, "thecatsatthen")
near("parse time of first", words.times[1], 1.0)
near("parse time skips dash slot", words.times[3], 2.25)
eq("parse start of third word", words.starts[3], 7)
check("parse sentence end on sat.", words.sent_end[3] == true)
check("parse no sentence end on cat", words.sent_end[2] == false)

local wa, wb = text.sentenceOf(words.sent_end, 2)
eq("sentence start", wa, 1)
eq("sentence end", wb, 3)
wa, wb = text.sentenceOf(words.sent_end, 4)
eq("last sentence start", wa, 4)
eq("last sentence runs to the end", wb, 4)

eq("parse missing times stop the list",
    #text.parseWords("one\ntwo\nthree\n", u32(1) .. u32(2)).times, 2)

local book = "abcxyzabcxyzabc"
eq("findNear picks occurrence near guess", text.findNear(book, "abc", 8), 7)
eq("findNear from start", text.findNear(book, "abc", 1), 1)
eq("findNear near end", text.findNear(book, "abc", 14), 13)
eq("findNear missing", text.findNear(book, "qqq", 5), nil)

eq("clock format", text.clock(3725.9), "1:02:05")

-------------------------------------------------------------------- clock
local clock = require("aloudsync_clock")

local s, sp = clock.parseStart("125.50 0.8\n")
near("start seconds", s, 125.5)
near("start speed", sp, 0.8)
eq("start garbage", clock.parseStart("x"), nil)

near("last out_time wins", clock.outSeconds(
    "out_time_us=1000000\nprogress=continue\nout_time_us=2500000\nprogress=continue\n"), 2.5)
eq("no out_time yet", clock.outSeconds("progress=continue\n"), nil)

-- what is heard lags what ffmpeg wrote by the buffered audio, counted in
-- output time; the book position is then scaled back by the speed
near("position at speed 1", clock.position(100, 1.0, 11.15, 1.15), 110)
near("position at speed 0.8", clock.position(100, 0.8, 11.15, 1.15), 108)
near("position before buffer fills", clock.position(100, 0.8, 0.5, 1.15), 100)
near("position without progress", clock.position(100, 0.8, nil, 1.15), 100)

-------------------------------------------------------------------- l10n
local l10n = require("aloudsync_l10n")
local tr_bg = l10n.translator("bg_BG", function(x) return x end)
local tr_en = l10n.translator("en", function(x) return "<" .. x .. ">" end)
eq("bg translation", tr_bg("Stop"), "Спри")
eq("other languages go to gettext", tr_en("Stop"), "<Stop>")
eq("unknown string in bg falls back", tr_bg("no such string"), "no such string")

-- every string main.lua and _meta.lua pass to _() has a Bulgarian translation
local missing = {}
for _i, file in ipairs({ "main.lua", "_meta.lua" }) do
    local f = assert(io.open("plugin/aloudsync.koplugin/" .. file))
    local src = f:read("*a")
    f:close()
    for msg in src:gmatch("_%(\"(.-)\"%)") do
        if l10n.bg[msg] == nil then missing[#missing + 1] = msg end
    end
    for msg in src:gmatch("_%(%[%[(.-)%]%]%)") do
        if l10n.bg[msg] == nil then missing[#missing + 1] = msg end
    end
end
check("every UI string has bg", #missing == 0, table.concat(missing, " | "))

-- and the table holds no string the UI no longer uses
local used = {}
for _i, file in ipairs({ "main.lua", "_meta.lua" }) do
    local f = assert(io.open("plugin/aloudsync.koplugin/" .. file))
    used[#used + 1] = f:read("*a")
    f:close()
end
used = table.concat(used)
local unused = {}
for msg in pairs(l10n.bg) do
    if not used:find('"' .. msg .. '"', 1, true) then unused[#unused + 1] = msg end
end
check("no unused bg strings", #unused == 0, table.concat(unused, " | "))

-------------------------------------------------------------------- words files from build_sync.py
local fixture = os.getenv("ALOUDSYNC_WORDS_FIXTURE")
if fixture then
    local ft = assert(io.open(fixture .. ".words.txt", "rb")):read("*a")
    local fb = assert(io.open(fixture .. ".words.bin", "rb")):read("*a")
    local w = text.parseWords(ft, fb)
    eq("fixture book string", w.book, "itwasadarknightshesaidwhy")
    near("fixture first time", w.times[1], 0.5)
    check("fixture sentence end", w.sent_end[5] == true and w.sent_end[4] == false)
    check("fixture closing quote ends sentence", w.sent_end[8] == true)
end

print(string.format("lua: %d checks, %d failed", count, failures))
os.exit(failures == 0 and 0 or 1)
