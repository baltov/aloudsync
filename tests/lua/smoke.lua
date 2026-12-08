-- Smoke test of main.lua against stand-ins for the KOReader modules it uses
-- and a made-up document of 60 words, 10 per page, 6 per sentence.
-- Run from the repository root: luajit tests/lua/smoke.lua
-- Writes player state to /tmp/aloudsync (the plugin's fixed path) and removes it.

package.path = "plugin/aloudsync.koplugin/?.lua;" .. package.path

local failures, count = 0, 0
local function check(name, cond, detail)
    count = count + 1
    if not cond then
        failures = failures + 1
        io.stderr:write("FAIL " .. name .. (detail and (": " .. tostring(detail)) or "") .. "\n")
    end
end

local TMP = os.tmpname()
os.remove(TMP)
os.execute("mkdir -p '" .. TMP .. "/aloudsync' /tmp/aloudsync")

local function write(path, data)
    local f = assert(io.open(path, "wb"))
    f:write(data)
    f:close()
end

------------------------------------------------------------------ stand-ins
local settings = { aloudsync_speed = 1.0 }
_G.G_reader_settings = {
    readSetting = function(_, k) return settings[k] end,
    saveSetting = function(_, k, v) settings[k] = v end,
    nilOrTrue = function(_, k) return settings[k] == nil or settings[k] == true end,
}

local shown, events, scheduled, refreshes = {}, {}, 0, {}
local function class()
    local c = {}
    c.__index = c
    function c:extend(o) o = o or {}; o.__index = o; return setmetatable(o, self) end
    function c:new(o) o = o or {}; setmetatable(o, self); if o.init then o:init() end; return o end
    return c
end

local stubs = {
    ["datastorage"] = { getSettingsDir = function() return TMP end },
    ["device"] = { isKindle = function() return true end },
    ["ui/event"] = { new = function(_, name, arg) return { name = name, arg = arg } end },
    ["ui/geometry"] = {
        boundingBox = function(boxes)
            return { boxes = boxes, combine = function(self) return self end }
        end,
    },
    ["ui/widget/infomessage"] = { new = function(_, o) return o end },
    ["ui/widget/inputdialog"] = { new = function(_, o) return o end },
    ["ui/uimanager"] = {
        show = function(_, w) shown[#shown + 1] = w.text end,
        scheduleIn = function() scheduled = scheduled + 1 end,
        nextTick = function(_, f) f() end,
        setDirty = function(_, _w, mode) refreshes[#refreshes + 1] = mode end,
        broadcastEvent = function(_, e) events[#events + 1] = e.name end,
        close = function() end,
    },
    ["ui/widget/container/widgetcontainer"] = class(),
    ["gettext"] = setmetatable({ current_lang = "C" }, { __call = function(_, s) return s end }),
    ["logger"] = { dbg = function() end, info = function() end, warn = function(...) io.stderr:write("warn ", table.concat({ ... }, " "), "\n") end },
    ["ui/time"] = { now = function() return os.time() end, to_s = function(t) return t end },
    ["libs/libkoreader-lfs"] = {
        attributes = function(p)
            local rc = os.execute("test -f '" .. p .. "'")
            return (rc == 0 or rc == true) and "file" or nil
        end,
    },
    ["ffi/util"] = {
        template = function(s, ...)
            local a = { ... }
            return (s:gsub("%%(%d)", function(i) return tostring(a[tonumber(i)]) end))
        end,
    },
    ["dispatcher"] = { registerAction = function() end },
    ["ffi/blitbuffer"] = { COLOR_BLACK = "black" },
}
for name, mod in pairs(stubs) do package.loaded[name] = mod end

------------------------------------------------------------------ made-up book
local WORDS = {}
for i = 1, 60 do
    WORDS[i] = (i % 6 == 0) and ("word" .. i .. ".") or ("Word" .. i)
end
local function idx(xp) return tonumber(xp:match("%d+")) end
local function pageOf(i) return math.floor((i - 1) / 10) + 1 end

local current = 1
local doc = {
    file = "/mnt/us/documents/Made Up.epub",
    getPageCount = function() return 6 end,
    getPageXPointer = function(_, p) return "w" .. ((p - 1) * 10 + 1) end,
    getTextFromXPointers = function(_, a, b)
        local last = b:sub(1, 1) == "e" and idx(b) or idx(b) - 1
        return table.concat(WORDS, " ", idx(a), last)
    end,
    getTextFromXPointer = function(_, a) return table.concat(WORDS, " ", idx(a), #WORDS) end,
    getNextVisibleWordStart = function(_, xp) local i = idx(xp) + 1; return i <= #WORDS and ("w" .. i) or nil end,
    getNextVisibleWordEnd = function(_, xp) return "e" .. idx(xp) end,
    isXPointerInCurrentPage = function(_, xp) return pageOf(idx(xp)) == current end,
    getScreenBoxesFromPositions = function(_, a, b) return { { from = idx(a), to = idx(b) } } end,
    compareXPointers = function(_, a, b)
        local d = idx(b) - idx(a)
        return d > 0 and 1 or (d < 0 and -1 or 0)
    end,
}

local drawn = {}
local view = {
    highlight = { temp = {} },
    view_modules = {},
    registerViewModule = function(self, name, m) m.view = self; m.ui = self.ui; self.view_modules[name] = m end,
    pageToScreenTransform = function(_, _page, box) return box end,
    drawHighlightRect = function(_, _bb, _x, _y, rect, drawer, color)
        drawn[#drawn + 1] = { rect = rect, drawer = drawer, color = color }
    end,
}
local ui = {
    document = doc,
    rolling = {},
    menu = { registerToMainMenu = function(_, p) _G.registered = p end },
    crelistener = {
        addAdditionalHeaderContent = function() end,
        removeAdditionalHeaderContent = function() end,
    },
    getCurrentPage = function() return current end,
    handleEvent = function(_, e) if e.name == "GotoPage" then current = e.arg end end,
    highlight = {
        buttons = {},
        addToHighlightDialog = function(self, idx, fn) self.buttons[idx] = fn end,
    },
}

view.ui = ui

-- word i is heard at i seconds
local txt, bin = {}, {}
for i = 1, #WORDS do
    txt[i] = WORDS[i]
    local ms = i * 1000
    bin[i] = string.char(ms % 256, math.floor(ms / 256) % 256, math.floor(ms / 65536) % 256, 0)
end
write(TMP .. "/aloudsync/Made Up.words.txt", table.concat(txt, "\n") .. "\n")
write(TMP .. "/aloudsync/Made Up.words.bin", table.concat(bin))

------------------------------------------------------------------ run
local AloudSync = dofile("plugin/aloudsync.koplugin/main.lua")
local calls = {}
AloudSync.runPlayer = function(_, ...) calls[#calls + 1] = table.concat({ ... }, " ") end
local radios_answer = "wifi=1 cm=CONNECTED bt=2\n"
local headphones_answer = "connected\n"
AloudSync.askPlayer = function(_, cmd)
    if cmd == "radios" then return radios_answer end
    if cmd == "headphones" then return headphones_answer end
    return ""
end

local plugin = AloudSync:new{ ui = ui, view = view, dialog = {}, path = "/plugin" }
check("active on a Kindle with a reflowable book", plugin.active)
check("menu registered", _G.registered == plugin)
local menu = {}
plugin:addToMainMenu(menu)
local items = menu.aloud_sync.sub_item_table
local labels = {}
for i, item in ipairs(items) do labels[i] = item.text or item.text_func() end
check("menu items", table.concat(labels, "|") == table.concat({
    "Play / pause", "Stop", "Back 30 seconds", "Forward 30 seconds", "Speed (voice pitch kept)",
    "Follow the text", "Mark the sentence being read", "Wi-Fi (Bluetooth stays on)",
    "Show Wi-Fi and Bluetooth in the top status bar", "Audiobook path",
}, "|"), table.concat(labels, "|"))
local function item(label)
    for i, it in ipairs(items) do if labels[i] == label then return it end end
end
check("header shows the radios", plugin.radio_header() == "Wi-Fi: connected · BT: connected  ",
    plugin.radio_header())
-- Bluetooth on with the headphones dropped reads differently from connected
radios_answer = "wifi=1 cm=CONNECTED bt=1\n"
plugin:refreshRadios()
check("header shows dropped headphones", plugin.radio_header() == "Wi-Fi: connected · BT: on  ",
    plugin.radio_header())
radios_answer = "wifi=1 cm=CONNECTED bt=2\n"
plugin:refreshRadios()
local wifi = item("Wi-Fi (Bluetooth stays on)")
check("Wi-Fi shown on", wifi.checked_func() == true)
wifi.callback()
check("Wi-Fi item turns it off", calls[#calls] == "wifioff", calls[#calls])
calls = {}
check("play from here in the selection popup", ui.highlight.buttons["12_aloudsync_play"] ~= nil)

local function playerState(status, start, out_s, book)
    write("/tmp/aloudsync/book", (book or "Made Up") .. "\n")
    write("/tmp/aloudsync/status", status .. "\n")
    write("/tmp/aloudsync/start", start .. "\n")
    write("/tmp/aloudsync/progress", string.format("out_time_us=%d\nprogress=continue\n", out_s * 1e6))
end

-- speed 0.8: 25 s of output after the 1.15 s buffer is 20 s of book: word 20, page 2
playerState("playing", "0 0.8", 25 + 1.15)
local msg = plugin:step()
check("follow moves to the heard page", current == 2, current)
check("follow message", msg == "Page 1 → 2", msg)
-- default mark: a black underline in the plugin's own view layer, refreshed
-- black-and-white ("fast"), the reader's grey selection layer untouched
local layer = view.view_modules.aloudsync_mark
check("mark layer registered", layer ~= nil)
check("underline does not use the grey selection", next(view.highlight.temp) == nil)
drawn = {}
layer:paintTo({}, 0, 0)
local marked = drawn[1] and drawn[1].rect
-- the sentence is words 19..24; this page ends at word 20
check("sentence of word 20 underlined on its page", marked and marked.from == 19 and marked.to == 20,
    marked and (marked.from .. ".." .. marked.to))
check("underline drawn black", drawn[1] and drawn[1].drawer == "underscore" and drawn[1].color == "black")
check("underline refreshed black-and-white", refreshes[#refreshes] == "fast", refreshes[#refreshes])
check("in sync on same page", plugin:step() == "In sync (page 2)")

-- the layer draws nothing on another page
current = 3
drawn = {}
layer:paintTo({}, 0, 0)
check("no underline on another page", #drawn == 0)
current = 2

-- grey background, chosen in the menu
local style_menu = item("Mark the sentence being read").sub_item_table
check("mark style menu", #style_menu == 3 and style_menu[1].text == "Underline"
    and style_menu[2].text == "Grey background" and style_menu[3].text == "Off")
check("underline is the default", style_menu[1].checked_func() and not style_menu[2].checked_func())
style_menu[2].callback()
check("style saved", settings.aloudsync_mark_style == "grey")
check("switching style clears the old mark", layer.boxes == nil)
plugin:step()
local grey = view.highlight.temp[2] and view.highlight.temp[2][1]
check("grey mark in the selection layer", grey and grey.from == 19 and grey.to == 20)
check("grey mark refreshed as ui", refreshes[#refreshes] == "ui", refreshes[#refreshes])
plugin:clearMark()
check("grey mark cleared", next(view.highlight.temp) == nil)
style_menu[3].callback()
check("mark off", settings.aloudsync_mark_style == "off" and plugin:step() == "In sync (page 2)"
    and next(view.highlight.temp) == nil and layer.boxes == nil)
style_menu[1].callback()
plugin:step()

-- play/pause from the headphones
plugin:onBluetoothLine("BTavrcpCommand 0")
check("headphone tap pauses", calls[#calls] == "pause", calls[#calls])
plugin:onBluetoothLine("BTavrcpCommand 1")
check("second tap within debounce ignored", #calls == 1, #calls)

-- stopped: play starts at the current page's first word
playerState("stopped", "0 1.0", 0)
write(TMP .. "/book.m4b", "x")
settings["aloudsync_audio_Made Up"] = TMP .. "/book.m4b"
current = 3
msg = plugin:onPlayPause()
check("play from page start", calls[#calls] == "play " .. TMP .. "/book.m4b 21.00 1.00 Made Up", calls[#calls])
check("play message", msg == "Playing from 0:00:21", msg)

-- a folder saved as the audio path is not taken
settings["aloudsync_audio_Made Up"] = TMP
plugin.audio_path = nil
check("folder is not an audiobook", plugin:audioFile() == nil)
settings["aloudsync_audio_Made Up"] = TMP .. "/book.m4b"

-- selected word, from the selection popup
current = 4
local closed
local this = {
    selected_text = { pos0 = "w33" },
    highlightFromHoldPos = function() end,
    onClose = function() closed = true end,
}
ui.highlight.selected_text = this.selected_text
local button = ui.highlight.buttons["12_aloudsync_play"](this)
check("popup button label", button.text == "Play from here", button.text)
button.callback()
check("play from selected word", calls[#calls] == "play " .. TMP .. "/book.m4b 32.70 1.00 Made Up", calls[#calls])
check("popup closed", closed)
ui.highlight.selected_text = nil

-- seek while paused at book second 40
playerState("paused", "30 1.0", 10 + 1.15)
plugin:seekBy(30)
check("seek forward from heard position", calls[#calls]:match(" 70%.00 ") ~= nil, calls[#calls])

-- resume from pause starts again at the sentence that was being heard:
-- book second 40 is word 40, in the sentence of words 37..42, played from
-- a little before word 37; the player reconnects dropped headphones itself
playerState("paused", "30 1.0", 10 + 1.15)
msg = plugin:onPlayPause()
check("resume from the sentence start", calls[#calls] == "play " .. TMP .. "/book.m4b 36.70 1.00 Made Up",
    calls[#calls])
check("resume message", msg == "Playing from 0:00:36", msg)
-- before the first word: from the start; after the last: its sentence
playerState("paused", "0 1.0", 0.5 + 1.15)
plugin:onPlayPause()
check("resume before the first word", calls[#calls] == "play " .. TMP .. "/book.m4b 0.70 1.00 Made Up",
    calls[#calls])
playerState("paused", "90 1.0", 10 + 1.15)
plugin:onPlayPause()
check("resume after the last word", calls[#calls] == "play " .. TMP .. "/book.m4b 54.70 1.00 Made Up",
    calls[#calls])
-- audio paused in another book is not this book's: play starts here
current = 3
playerState("paused", "30 1.0", 10 + 1.15, "Another Book")
check("audio of another book is not this book's position", plugin:audioSeconds() == nil)
plugin:onPlayPause()
check("play over another book's paused audio starts at this page",
    calls[#calls] == "play " .. TMP .. "/book.m4b 21.00 1.00 Made Up", calls[#calls])
headphones_answer = "not connected\n"
-- without a known position it plays from the page shown
write("/tmp/aloudsync/start", "")
current = 3
calls = {}
plugin:onPlayPause()
check("resume without a position plays from the page", calls[#calls] == "play " .. TMP .. "/book.m4b 21.00 1.00 Made Up",
    calls[#calls])
headphones_answer = "connected\n"

-- a player error, at the start or later, is shown once
plugin.closed = false
playerState("playing", "0 1.0", 5)
plugin:tick()
write("/tmp/aloudsync/status", "error\n")
write("/tmp/aloudsync/error", "audio_missing\n")
check("error status is not playing", plugin:audioSeconds() == nil)
local before = #shown
plugin:tick()
check("player error shown", shown[#shown] == "The audiobook file is missing", shown[#shown])
plugin:tick()
check("player error shown once", #shown == before + 1, #shown - before)
-- another book's audio failing is not this book's error
playerState("playing", "0 1.0", 5)
plugin:tick()
write("/tmp/aloudsync/book", "Another Book\n")
write("/tmp/aloudsync/status", "error\n")
before = #shown
plugin:tick()
check("another book's error not shown", #shown == before, shown[#shown])
playerState("playing", "0 1.0", 5)
plugin:tick()
write("/tmp/aloudsync/status", "error\n")
write("/tmp/aloudsync/error", "no_headphones\n")
plugin:tick()
check("no headphones error shown", shown[#shown] == "The headphones are not connected", shown[#shown])

-- the mark goes when the audiobook ends
current = 2
playerState("playing", "0 1.0", 20 + 1.15)
plugin:step()
check("marked while playing", plugin.marked ~= nil)
plugin:tick()
write("/tmp/aloudsync/status", "ended\n")
plugin:tick()
check("mark cleared at the end", plugin.marked == nil)

-- a book without data, and data copied in while it is open
doc.file = "/mnt/us/documents/Other.epub"
check("no data message", plugin:step() == "No word data for this book")
settings["aloudsync_audio_Other"] = TMP .. "/book.m4b"
-- without data there is no sentence: the paused stream goes on, or, once
-- the headphones were dropped, starts again from the heard position
playerState("paused", "30 1.0", 10 + 1.15, "Other")
check("resume without data", plugin:onPlayPause() == "Playing" and calls[#calls] == "resume", calls[#calls])
headphones_answer = "not connected\n"
plugin:onPlayPause()
check("resume without data after the headphones dropped",
    calls[#calls] == "play " .. TMP .. "/book.m4b 40.00 1.00 Other", calls[#calls])
headphones_answer = "connected\n"
playerState("stopped", "0 1.0", 0)
msg = plugin:onPlayPause()
check("playing without data says the page will not follow",
    msg == "Playing from 0:00:00. No word data for this book: the page will not follow", msg)
write(TMP .. "/aloudsync/Other.words.txt", table.concat(txt, "\n") .. "\n")
write(TMP .. "/aloudsync/Other.words.bin", table.concat(bin))
check("data copied later is found", plugin:loadWords() == true)

plugin:onCloseDocument()
check("closed", plugin.closed)

os.execute("rm -rf '" .. TMP .. "' /tmp/aloudsync")
print(string.format("smoke: %d checks, %d failed", count, failures))
os.exit(failures == 0 and 0 or 1)
