-- aloudsync: the audiobook plays inside KOReader on a Kindle and the page
-- follows the voice.
--
-- aloudplayer.sh plays the audiobook (ffmpeg into the Kindle's GStreamer).
-- build_sync.py makes two files per book: words.txt, the book's words one per
-- line, and words.bin, when each of them is heard. Following works on the text
-- itself, not on percentages: the book's words are joined into one string of
-- letters and digits, the first letters of a page are found in that string, so
-- every page knows which word it starts with, and the heard word names its
-- page whatever the font, images or margins.

local Blitbuffer = require("ffi/blitbuffer")
local DataStorage = require("datastorage")
local Device = require("device")
local Event = require("ui/event")
local Geom = require("ui/geometry")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local gettext = require("gettext")
local logger = require("logger")
local time = require("ui/time")
local lfs = require("libs/libkoreader-lfs")
local T = require("ffi/util").template

local clock = require("aloudsync_clock")
local text = require("aloudsync_text")
local _ = require("aloudsync_l10n").translator(gettext.current_lang, gettext)

local BASE = "/tmp/aloudsync/"   -- the player's state, see aloudplayer.sh
local SYNC_DIR = DataStorage:getSettingsDir() .. "/aloudsync/"
local TICK_PLAYING = 1           -- seconds between follow checks while audio plays
local TICK_IDLE = 3              -- seconds between checks otherwise
local PROBE_LEN = 40             -- letters taken from a page to find it in the book
local MIN_PROBE = 12             -- fewer letters than this cannot place a page
local PROBE_OFFSETS = { 0, 20, 60, 120, 240 }
local MAX_PAGE_WORDS = 600       -- bound when walking the words of a page
local BUTTON_POLL = 0.5          -- seconds between reads of the Bluetooth event file
local BUTTON_DEBOUNCE = 0.8      -- seconds: one press can arrive twice
local RADIO_POLL = 20            -- seconds between Wi-Fi/Bluetooth state reads
local SEEK_STEP = 30             -- seconds for back/forward
local WORD_LEAD_IN = 0.3         -- seconds of audio played before a word started at
-- How the sentence being read is shown, and the screen refresh for it.
-- A grey background passes through black on e-ink before it settles, in
-- every refresh mode (seen on a Paperwhite 5; the framebuffer itself is grey
-- throughout). A black underline is black and white only and appears cleanly.
local MARK_STYLES = {
    underline = { refresh = "fast" },
    grey = { refresh = "ui" },
    off = {},
}
local DEFAULT_MARK_STYLE = "underline"
local SPEEDS = { 0.8, 0.9, 1.0, 1.1, 1.25, 1.5, 1.75, 2.0 }
-- AVRCP play and pause as the Kindle's btfd reports them; both toggle, as the
-- headphones only know that a tap means "play/pause"
local AVRCP_PLAYPAUSE = { ["0"] = true, ["1"] = true }


local PLAYER_ERRORS = {
    ffmpeg_missing = _("ffmpeg is missing: copy ffmpeg-armhf to /mnt/us/aloud/bin/"),
    audio_missing = _("The audiobook file is missing"),
    no_gstreamer = _("This Kindle has no GStreamer player (gst-launch)"),
    no_headphones = _("The headphones are not connected"),
    ffmpeg_failed = _("The audiobook stopped with an error"),
}

local function isFile(path)
    return path ~= nil and lfs.attributes(path, "mode") == "file"
end

-- The underline is drawn by a view module of the plugin's own: the reader's
-- temporary highlight layer is shared with the reader's text selection.
local MarkLayer = {}
MarkLayer.__index = MarkLayer

function MarkLayer:set(page, boxes)
    self.page, self.boxes = page, boxes
end

function MarkLayer:paintTo(bb, x, y)
    if not self.boxes or self.ui:getCurrentPage() ~= self.page then return end
    for _i, box in ipairs(self.boxes) do
        local rect = self.view:pageToScreenTransform(self.page, box)
        if rect then
            self.view:drawHighlightRect(bb, x, y, rect, "underscore", Blitbuffer.COLOR_BLACK)
        end
    end
end

local function readAll(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

local function shq(s)
    return "'" .. tostring(s):gsub("'", "'\\''") .. "'"
end

local function notify(msg)
    UIManager:show(InfoMessage:new{ text = msg, timeout = 3 })
end

local function nowSeconds()
    return time.to_s(time.now())
end

local AloudSync = WidgetContainer:extend{
    name = "aloudsync",
    is_doc_only = true,
}

function AloudSync:init()
    -- the player needs the Kindle's lipc and GStreamer; following needs a
    -- reflowable document (EPUB, FB2, ...)
    if not Device:isKindle() or not self.ui.rolling then return end
    self.active = true
    self.player = self.path .. "/aloudplayer.sh"
    self.follow = G_reader_settings:nilOrTrue("aloudsync_follow")
    self.mark_style = G_reader_settings:readSetting("aloudsync_mark_style")
    if not MARK_STYLES[self.mark_style] then self.mark_style = DEFAULT_MARK_STYLE end
    self.mark_layer = setmetatable({}, MarkLayer)
    self.view:registerViewModule("aloudsync_mark", self.mark_layer)
    self.show_radios = G_reader_settings:nilOrTrue("aloudsync_show_radios")
    self.speed = tonumber(G_reader_settings:readSetting("aloudsync_speed")) or 1.0
    self.audio_path = nil
    -- a state left from before this document was opened is not news
    self.last_status = self:status()
    self:resetLayout()
    self:onDispatcherRegisterActions()
    -- "Play from here" in the popup shown for selected text; the key sorts it
    -- just before KOReader's own last item, 12_search
    self.ui.highlight:addToHighlightDialog("12_aloudsync_play", function(this)
        return {
            text = _("Play from here"),
            callback = function()
                this:highlightFromHoldPos()
                local msg = self:playSelectedWord()
                this:onClose()
                notify(msg)
            end,
        }
    end)
    self.ui.menu:registerToMainMenu(self)
    UIManager:scheduleIn(TICK_IDLE, function() self:tick() end)
    self:startButtons()
    self.radio_text = nil
    -- shown in the top status bar (crengine's header)
    self.radio_header = function()
        if self.show_radios and self.radio_text then return self.radio_text .. "  " end
    end
    if self.ui.crelistener then
        self.ui.crelistener:addAdditionalHeaderContent(self.radio_header)
    end
    self:pollRadios()
end

-- the shell command line for a player command, every argument quoted
function AloudSync:playerCommand(...)
    local args = { "sh", shq(self.player) }
    for _i, a in ipairs({ ... }) do args[#args + 1] = shq(a) end
    return table.concat(args, " ")
end

-- run a player command in the background
function AloudSync:runPlayer(...)
    os.execute(self:playerCommand(...) .. " >/dev/null 2>&1 &")
end

-- run a player command and return what it prints
function AloudSync:askPlayer(...)
    local f = io.popen(self:playerCommand(...) .. " 2>/dev/null")
    if not f then return "" end
    local out = f:read("*a") or ""
    f:close()
    return out
end

------------------------------------------------------------------ radios

-- Wi-Fi and Bluetooth state, as the Kindle's own daemons report it
function AloudSync:refreshRadios()
    local out = self:askPlayer("radios")
    local wifi, cm, bt = out:match("wifi=(%S*) cm=(%S*) bt=(%S*)")
    self.wifi_on = wifi == "1"
    local w
    if wifi == "0" then w = _("off")
    elseif wifi == "1" and cm == "CONNECTED" then w = _("connected")
    elseif wifi == "1" then w = _("on")
    else w = "?" end
    local b
    if bt == "2" then b = _("connected")
    elseif bt == "1" then b = _("on")
    elseif bt == "0" then b = _("off")
    else b = "?" end
    local msg = T(_("Wi-Fi: %1 · BT: %2"), w, b)
    if msg ~= self.radio_text then
        self.radio_text = msg
        UIManager:broadcastEvent(Event:new("UpdateHeader"))
    end
end

function AloudSync:pollRadios()
    if self.closed then return end
    self:refreshRadios()
    UIManager:scheduleIn(RADIO_POLL, function() self:pollRadios() end)
end

-- read the radios again a little after something changed them
function AloudSync:refreshRadiosSoon()
    for _i, d in ipairs({ 2, 6, 12 }) do
        UIManager:scheduleIn(d, function()
            if not self.closed then self:refreshRadios() end
        end)
    end
end

------------------------------------------------------------------ headphone buttons

-- The player runs one lipc listener that writes every Bluetooth event to
-- BASE/bt; the new lines are read a few times a second.
function AloudSync:startButtons()
    self:askPlayer("listen")
    local f = io.open(BASE .. "bt", "r")
    self.bt_offset = f and f:seek("end") or 0
    if f then f:close() end
    self.last_button = 0
    UIManager:scheduleIn(BUTTON_POLL, function() self:pollButtons() end)
end

function AloudSync:pollButtons()
    if self.closed then return end
    local f = io.open(BASE .. "bt", "r")
    if f then
        local size = f:seek("end")
        if size < self.bt_offset then self.bt_offset = 0 end -- listener restarted
        if size > self.bt_offset then
            f:seek("set", self.bt_offset)
            local chunk = f:read(size - self.bt_offset) or ""
            -- a partial last line waits for the next read
            local last_nl = chunk:match(".*()\n")
            if last_nl then
                self.bt_offset = self.bt_offset + last_nl
                for line in chunk:sub(1, last_nl):gmatch("[^\n]+") do
                    self:onBluetoothLine(line)
                end
            end
        end
        f:close()
    end
    UIManager:scheduleIn(BUTTON_POLL, function() self:pollButtons() end)
end

function AloudSync:onBluetoothLine(line)
    local code = line:match("^BTavrcpCommand%s+(%d+)")
    if code and AVRCP_PLAYPAUSE[code] then
        local now = nowSeconds()
        if now - self.last_button < BUTTON_DEBOUNCE then return end
        self.last_button = now
        self:onPlayPause()
    elseif line:find("^BTstateChanged") or line:find("^Connect_Result")
            or line:find("^Disconnect_Result") then
        self:refreshRadiosSoon()
    end
end

------------------------------------------------------------------ document events

-- page starts depend on font, margins and screen: forget them on any re-layout
function AloudSync:resetLayout()
    self.page_start = {}
    self.page_count = nil
    self.page_words = nil
    self.marked = nil
end

function AloudSync:onDocumentRerendered()
    if self.active then self:resetLayout() end
end

function AloudSync:onUpdatePos()
    if self.active then self:resetLayout() end
end

-- the view drops temporary marks on every page change; the underline goes too
function AloudSync:onPageUpdate()
    if not self.active then return end
    self.marked = nil
    self.mark_layer:set(nil, nil)
end

function AloudSync:onCloseDocument()
    if not self.active then return end
    self.closed = true
    self:askPlayer("unlisten")
    if self.ui.crelistener then
        self.ui.crelistener:removeAdditionalHeaderContent(self.radio_header)
    end
end

function AloudSync:tick()
    if self.closed or not self.ui.document then return end
    local st = self:status()
    if st ~= self.last_status then self:onPlayerStatus(st) end
    local playing = st == "playing"
    if self.follow and playing then
        local ok, err = pcall(self.step, self)
        if not ok then logger.warn("aloudsync: follow failed:", err) end
    end
    UIManager:scheduleIn(playing and TICK_PLAYING or TICK_IDLE, function() self:tick() end)
end

------------------------------------------------------------------ player state

function AloudSync:docStem()
    local file = self.ui.document and self.ui.document.file
    local name = file and file:match("([^/]+)$")
    return name and (name:gsub("%.[^%.]+$", "")) or nil
end

-- The player's status, for this book: the player's state is shared by all
-- books, and audio started from another book (playing, paused, ended or
-- failed) is nothing to this one. Stop still stops any audio.
function AloudSync:status()
    local s = readAll(BASE .. "status")
    s = s and s:match("(%a+)") or "stopped"
    local book = (readAll(BASE .. "book") or ""):match("^([^\n]*)")
    if book ~= (self:docStem() or "") then return "stopped" end
    return s
end

-- the book position heard now, in seconds, or nil when nothing plays
function AloudSync:audioSeconds()
    local st = self:status()
    if st ~= "playing" and st ~= "paused" then return nil end
    local start, speed = clock.parseStart(readAll(BASE .. "start"))
    if not start then return nil end
    return clock.position(start, speed or 1.0, clock.outSeconds(readAll(BASE .. "progress")),
        clock.OUTPUT_LATENCY)
end

-- the player's status changed: say why it failed, and take the mark away
-- when nothing plays any more
function AloudSync:onPlayerStatus(st)
    self.last_status = st
    if st == "error" then
        local reason = (readAll(BASE .. "error") or ""):match("(%S+)")
        logger.warn("aloudsync: player error:", reason)
        notify(PLAYER_ERRORS[reason] or PLAYER_ERRORS.ffmpeg_failed)
    end
    if st ~= "playing" and st ~= "paused" then self:clearMark() end
end

------------------------------------------------------------------ book words

-- the book's word data, read once; while it is missing it is looked for again
-- on every call, so files copied in with the book open are found
function AloudSync:loadWords()
    local stem = self:docStem()
    if not stem then return false end
    if self.words and self.words_stem == stem then return true end
    self.words_stem = stem
    self.words = nil
    local txt = readAll(SYNC_DIR .. stem .. ".words.txt")
    local bin = readAll(SYNC_DIR .. stem .. ".words.bin")
    if not txt or not bin then return false end
    local words = text.parseWords(txt, bin)
    if #words.times == 0 then return false end
    self.words = words
    logger.dbg("aloudsync: words loaded:", #words.times)
    return true
end

function AloudSync:pageCount()
    local n = self.ui.document:getPageCount()
    if self.page_count ~= n then
        self.page_start = {}
        self.page_words = nil
        self.page_count = n
    end
    return n
end

-- letters of page p, normalised
function AloudSync:pageLetters(p)
    local doc = self.ui.document
    local xp0 = doc:getPageXPointer(p)
    if not xp0 then return "" end
    local xp1 = p < self:pageCount() and doc:getPageXPointer(p + 1) or nil
    local ok, txt
    if xp1 then
        ok, txt = pcall(doc.getTextFromXPointers, doc, xp0, xp1, false)
    else
        ok, txt = pcall(doc.getTextFromXPointer, doc, xp0)
    end
    if not ok or type(txt) ~= "string" then return "" end
    return text.norm(txt)
end

-- where page p starts in the book string; false for a page without text we
-- know (picture, blank)
function AloudSync:pageStartRaw(p)
    local cached = self.page_start[p]
    if cached ~= nil then return cached end
    local book = self.words.book
    local pages = self:pageCount()
    local letters = self:pageLetters(p)
    local found = false
    if #letters >= MIN_PROBE then
        local guess
        if self.page_start[p - 1] then
            guess = self.page_start[p - 1] + math.floor(#book / pages)
        else
            guess = math.floor(#book * (p - 1) / pages) + 1
        end
        -- a page can start with letters the book data does not have (a
        -- header, a footnote mark): try a few probes further in
        for _i, off in ipairs(PROBE_OFFSETS) do
            local probe = letters:sub(off + 1, off + PROBE_LEN)
            if #probe < MIN_PROBE then break end
            local hit = text.findNear(book, probe, guess + off)
            if hit then
                found = math.max(1, hit - off)
                break
            end
        end
    end
    self.page_start[p] = found
    return found
end

-- start of page p; a page without known text takes the next page's start
function AloudSync:pageStart(p)
    local pages = self:pageCount()
    for q = p, math.min(pages, p + 5) do
        local s = self:pageStartRaw(q)
        if s then return s end
    end
    return #self.words.book + 1
end

-- the page that holds book letter c, searched from from_page
function AloudSync:pageOfChar(c, from_page)
    local book_len = #self.words.book
    local pages = self:pageCount()
    local per_page = math.max(1, book_len / pages)
    local p = math.max(1, math.min(pages, from_page))
    for _i = 1, 40 do
        local s = self:pageStart(p)
        if c < s then
            if p == 1 then return 1 end
            p = math.max(1, p - math.max(1, math.floor((s - c) / per_page)))
        else
            local s2 = p < pages and self:pageStart(p + 1) or (book_len + 1)
            if c < s2 then return p end
            p = math.min(pages, p + math.max(1, math.floor((c - s2) / per_page) + 1))
        end
    end
    return nil
end

-- the words on the current page, each with its xpointers and its letters in
-- the book string; built once per page
function AloudSync:currentPageWords()
    local doc = self.ui.document
    local page = self.ui:getCurrentPage()
    if self.page_words and self.page_words.page == page then return self.page_words end
    local list = { page = page }
    self.page_words = list
    local c = self:pageStartRaw(page)
    if not c then return list end
    local book = self.words.book
    local ws = doc:getPageXPointer(page)
    local first = true
    for _i = 1, MAX_PAGE_WORDS do
        if not ws then break end
        if not first then
            local nx = doc:getNextVisibleWordStart(ws)
            if not nx or nx == ws then break end
            ws = nx
        end
        first = false
        if not doc:isXPointerInCurrentPage(ws) then break end
        local we = doc:getNextVisibleWordEnd(ws)
        if not we then break end
        local w = text.norm(doc:getTextFromXPointers(ws, we) or "")
        if w ~= "" then
            -- keep the letter count honest: if the book string does not have
            -- this word here, look for it a little further on
            if #w >= 4 and book:sub(c, c + #w - 1) ~= w then
                local h = book:find(w, math.max(1, c - 10), true)
                if h and h - c < 200 then c = h end
            end
            list[#list + 1] = { ws = ws, we = we, c0 = c, c1 = c + #w - 1 }
            c = c + #w
        end
    end
    return list
end

-- index in the page word list of the word holding book letter c; a letter in
-- a gap gives the next word
local function pageWordAt(list, c)
    for i = 1, #list do
        if c <= list[i].c1 then return i end
    end
    return nil
end

------------------------------------------------------------------ marking and following

-- put the mark on the page in the current style; region is what to refresh
function AloudSync:showMark(page, boxes, region)
    if self.mark_style == "underline" then
        self.mark_layer:set(page, boxes)
    else
        self.view.highlight.temp = { [page] = boxes }
    end
    UIManager:setDirty(self.dialog, MARK_STYLES[self.mark_style].refresh, region)
end

function AloudSync:clearMark()
    if not self.marked then return end
    if self.mark_style == "underline" then
        self.mark_layer:set(nil, nil)
    else
        self.view.highlight.temp = {}
    end
    UIManager:setDirty(self.dialog, MARK_STYLES[self.mark_style].refresh, self.marked.box)
    self.marked = nil
end

function AloudSync:setMarkStyle(style)
    self:clearMark()
    self.mark_style = style
    G_reader_settings:saveSetting("aloudsync_mark_style", style)
end

-- mark the sentence that holds word k on the current page
function AloudSync:markSentence(k)
    local view = self.view
    if not view or not view.highlight then return end
    -- the reader's own selection wins
    if self.ui.highlight and self.ui.highlight.selected_text then return end
    local words = self.words
    local a, b = text.sentenceOf(words.sent_end, k)
    local list = self:currentPageWords()
    if #list == 0 then return end
    local page = list.page
    if self.marked and self.marked.page == page and self.marked.a == a then return end
    local ca = words.starts[a]
    local cb = (b < #words.starts) and (words.starts[b + 1] - 1) or #words.book
    local i0 = (ca <= list[1].c0) and 1 or pageWordAt(list, ca)
    local i1
    for i = #list, 1, -1 do
        if list[i].c0 <= cb then i1 = i break end
    end
    if not i0 or not i1 or i1 < i0 then
        self:clearMark()
        return
    end
    local boxes = self.ui.document:getScreenBoxesFromPositions(list[i0].ws, list[i1].we, true)
    if not boxes or #boxes == 0 then return end
    local box = Geom.boundingBox(boxes)
    local old = self.marked and self.marked.box
    self.marked = { page = page, a = a, box = box }
    self:showMark(page, boxes, old and box:combine(old) or box)
end

-- bring the page (and the mark) to the word being heard; returns a message
function AloudSync:step()
    if not self:loadWords() then return _("No word data for this book") end
    local t = self:audioSeconds()
    if not t then
        self:clearMark()
        return _("The audiobook is not playing")
    end
    local k = text.lastAtOrBelow(self.words.times, t)
    local cur = self.ui:getCurrentPage()
    local p = self:pageOfChar(self.words.starts[k], cur)
    if not p then
        logger.warn("aloudsync: no page for word", k, "at", t)
        return _("Cannot find the place in the book")
    end
    if p ~= cur then
        self.marked = nil
        self.ui:handleEvent(Event:new("GotoPage", p))
        if self.mark_style ~= "off" then
            UIManager:nextTick(function() self:markSentence(k) end)
        end
        return T(_("Page %1 → %2"), cur, p)
    end
    if self.mark_style ~= "off" then self:markSentence(k) end
    return T(_("In sync (page %1)"), cur)
end

------------------------------------------------------------------ playing

-- the time at which the current page starts being read
function AloudSync:timeForCurrentPage()
    if not self:loadWords() then return 0 end
    local s = self:pageStart(self.ui:getCurrentPage())
    if s > #self.words.book then return 0 end
    return self.words.times[text.lastAtOrBelow(self.words.starts, s)] or 0
end

function AloudSync:audioSettingKey()
    return "aloudsync_audio_" .. (self:docStem() or "")
end

-- the audiobook for this book: the path set in the menu, or the audio file
-- named like the book anywhere on the Kindle (searched once per document)
function AloudSync:audioFile()
    local set = G_reader_settings:readSetting(self:audioSettingKey())
    if set and isFile(set) then return set end
    if self.audio_path and isFile(self.audio_path) then return self.audio_path end
    local found = self:askPlayer("findaudio", self:docStem() or ""):match("^([^\n]+)")
    if found and isFile(found) then
        self.audio_path = found
        return found
    end
    return nil
end

function AloudSync:startAt(seconds)
    local audio = self:audioFile()
    if not audio then
        return _("No audiobook named like this book: set its path in the menu")
    end
    -- keep the fraction: a page starts mid-second, and a floored start would
    -- belong to the page before
    local t = math.max(0, seconds or 0)
    self:runPlayer("play", audio, string.format("%.2f", t), string.format("%.2f", self.speed),
        self:docStem() or "")
    local msg = T(_("Playing from %1"), text.clock(t))
    if not self:loadWords() then
        msg = msg .. ". " .. _("No word data for this book: the page will not follow")
    end
    return msg
end

function AloudSync:onPlayPause()
    local st = self:status()
    if st == "playing" then
        self:runPlayer("pause")
        return _("Paused")
    elseif st == "paused" then
        -- after a pause the listener takes the thread again at the start of
        -- the sentence that was being heard (play also brings back
        -- headphones the Kindle dropped during the pause)
        local t = self:audioSeconds()
        local from = self:sentenceStartTime(t)
        if from then return self:startAt(from) end
        -- without word data the paused stream goes on, unless the headphones
        -- were dropped: the stopped stream cannot follow them back
        if self:askPlayer("headphones"):match("^connected") then
            self:runPlayer("resume")
            return _("Playing")
        end
        return self:startAt(t or self:timeForCurrentPage())
    end
    return self:startAt(self:timeForCurrentPage())
end

function AloudSync:stop()
    self:runPlayer("stop")
    self:clearMark()
    return _("Stopped")
end

function AloudSync:seekBy(delta)
    local t = self:audioSeconds()
    if not t then return _("The audiobook is not playing") end
    return self:startAt(t + delta)
end

function AloudSync:setSpeed(v)
    self.speed = v
    G_reader_settings:saveSetting("aloudsync_speed", v)
    local t = self:audioSeconds()
    if t then return self:startAt(t) end
    return string.format("%.2f×", v)
end

-- start the audio at the word the reader selected on the page
function AloudSync:playSelectedWord()
    local sel = self.ui.highlight and self.ui.highlight.selected_text
    if not sel or type(sel.pos0) ~= "string" then return _("Select a word first") end
    if not self:loadWords() then return _("No word data for this book") end
    local list = self:currentPageWords()
    local doc = self.ui.document
    local k
    for i = 1, #list do
        -- the selected word is the last page word that starts at or before it
        local cmp = doc:compareXPointers(list[i].ws, sel.pos0)
        if cmp == nil or cmp < 0 then break end
        k = text.lastAtOrBelow(self.words.starts, list[i].c0)
    end
    if not k then return _("Cannot find this word in the book data") end
    return self:startAt(self:timeOfWord(k))
end

-- where to start the audio for word k: a little before it, so that the
-- word's beginning is heard
function AloudSync:timeOfWord(k)
    return self.words.times[k] - WORD_LEAD_IN
end

-- where to start the audio for the sentence heard at book second t; nil
-- without a position or word data
function AloudSync:sentenceStartTime(t)
    if not t or not self:loadWords() then return nil end
    -- sentenceOf looks back at most 120 words: a longer sentence starts there
    local first = text.sentenceOf(self.words.sent_end, text.lastAtOrBelow(self.words.times, t))
    return self:timeOfWord(first)
end

------------------------------------------------------------------ gestures and menu

function AloudSync:onDispatcherRegisterActions()
    local Dispatcher = require("dispatcher")
    local actions = {
        { "toggle", "AloudSyncToggle", _("Audiobook: play/pause") },
        { "forward", "AloudSyncForward", _("Audiobook: forward 30 seconds") },
        { "back", "AloudSyncBack", _("Audiobook: back 30 seconds") },
        { "word", "AloudSyncWord", _("Audiobook: play from the selected word") },
    }
    for _i, a in ipairs(actions) do
        Dispatcher:registerAction("aloudsync_" .. a[1], {
            category = "none", event = a[2], title = a[3], reader = true,
        })
    end
end

function AloudSync:onAloudSyncToggle()
    if self.active then notify(self:onPlayPause()) end
    return true
end

function AloudSync:onAloudSyncForward()
    if self.active then notify(self:seekBy(SEEK_STEP)) end
    return true
end

function AloudSync:onAloudSyncBack()
    if self.active then notify(self:seekBy(-SEEK_STEP)) end
    return true
end

function AloudSync:onAloudSyncWord()
    if self.active then notify(self:playSelectedWord()) end
    return true
end

function AloudSync:toggleSetting(field, key, after)
    return {
        checked_func = function() return self[field] end,
        callback = function()
            self[field] = not self[field]
            G_reader_settings:saveSetting(key, self[field])
            if after then after() end
        end,
    }
end

local function withText(item, label)
    item.text = label
    return item
end

function AloudSync:showAudioPathDialog()
    local dlg
    dlg = InputDialog:new{
        title = _("Audiobook path"),
        input = self:audioFile() or "/mnt/us/audiobooks/",
        buttons = { {
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dlg) end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    G_reader_settings:saveSetting(self:audioSettingKey(), dlg:getInputText())
                    UIManager:close(dlg)
                    notify(_("Saved"))
                end,
            },
        } },
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function AloudSync:addToMainMenu(menu_items)
    local speed_items = {}
    for _i, v in ipairs(SPEEDS) do
        speed_items[#speed_items + 1] = {
            text = string.format("%.2f×", v),
            checked_func = function() return math.abs(self.speed - v) < 0.001 end,
            callback = function() notify(self:setSpeed(v)) end,
        }
    end
    local mark_items = {}
    for _i, m in ipairs({ { "underline", _("Underline") }, { "grey", _("Grey background") }, { "off", _("Off") } }) do
        mark_items[#mark_items + 1] = {
            text = m[2],
            checked_func = function() return self.mark_style == m[1] end,
            callback = function() self:setMarkStyle(m[1]) end,
        }
    end
    menu_items.aloud_sync = {
        text = _("Audiobook (Aloud sync)"),
        sub_item_table = {
            {
                text = _("Play / pause"),
                callback = function() notify(self:onPlayPause()) end,
            },
            {
                text = _("Stop"),
                callback = function() notify(self:stop()) end,
            },
            {
                text = _("Back 30 seconds"),
                callback = function() notify(self:seekBy(-SEEK_STEP)) end,
            },
            {
                text = _("Forward 30 seconds"),
                callback = function() notify(self:seekBy(SEEK_STEP)) end,
            },
            {
                text = _("Speed (voice pitch kept)"),
                sub_item_table = speed_items,
            },
            withText(self:toggleSetting("follow", "aloudsync_follow", function()
                if not self.follow then self:clearMark() end
            end), _("Follow the text")),
            {
                text = _("Mark the sentence being read"),
                sub_item_table = mark_items,
            },
            {
                -- KOReader's own Wi-Fi switch takes Bluetooth down with it
                text = _("Wi-Fi (Bluetooth stays on)"),
                checked_func = function() return self.wifi_on end,
                callback = function()
                    self:runPlayer(self.wifi_on and "wifioff" or "wifion")
                    self.wifi_on = not self.wifi_on
                    self:refreshRadiosSoon()
                end,
            },
            withText(self:toggleSetting("show_radios", "aloudsync_show_radios", function()
                UIManager:broadcastEvent(Event:new("UpdateHeader"))
            end), _("Show Wi-Fi and Bluetooth in the top status bar")),
            {
                text = _("Audiobook path"),
                keep_menu_open = true,
                callback = function() self:showAudioPathDialog() end,
            },
        },
    }
end

return AloudSync
