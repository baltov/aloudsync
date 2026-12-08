-- Text matching between the book's words (words.txt/words.bin from
-- build_sync.py) and the pages KOReader shows. Pure Lua, no KOReader code.

local M = {}

-- How far around the expected place a page's letters are searched for first.
local NEAR_WINDOW = 20000
-- A sentence is never taken to be longer than this many words either side.
local MAX_SENTENCE_SIDE = 120

-- The one normalisation used on both sides: lower-case ASCII letters and
-- digits only. Quotes, dashes, soft hyphens and accented letters drop out of
-- both the book string and the page text, so they never break a match.
function M.norm(s)
    return (s:lower():gsub("[^%w]", ""))
end

-- A word that closes a sentence: ends in . ! ? or an ellipsis, maybe followed
-- by closing quotes or brackets (straight or curly).
function M.endsSentence(w)
    local t = w:gsub("[\"')%]]+$", ""):gsub("\226\128[\157\153]+$", "")
    return t:find("[%.!%?]$") ~= nil or t:find("\226\128\166$") ~= nil
end

-- Last index i with arr[i] <= v (arr ascending), or 1.
function M.lastAtOrBelow(arr, v)
    local lo, hi = 1, #arr
    if hi == 0 or v < arr[1] then return 1 end
    while lo < hi do
        local mid = math.floor((lo + hi + 1) / 2)
        if arr[mid] <= v then lo = mid else hi = mid - 1 end
    end
    return lo
end

-- words.txt (one word per line) and words.bin (one little-endian uint32 of
-- milliseconds per line) -> the words that have letters, with
--   times[k]    seconds into the audiobook where word k is heard
--   starts[k]   where word k starts in `book`
--   sent_end[k] whether word k closes a sentence
--   book        all words joined, normalised
function M.parseWords(txt, bin)
    local raw_times = {}
    local n = #bin - (#bin % 4)
    for i = 1, n, 4 do
        local a, b, c, d = bin:byte(i, i + 3)
        raw_times[#raw_times + 1] = (a + b * 256 + c * 65536 + d * 16777216) / 1000
    end
    local times, starts, sent_end, parts = {}, {}, {}, {}
    local pos, i = 1, 0
    for w in txt:gmatch("[^\r\n]+") do
        i = i + 1
        if not raw_times[i] then break end
        local nw = M.norm(w)
        if nw ~= "" then
            local k = #times + 1
            times[k] = raw_times[i]
            starts[k] = pos
            sent_end[k] = M.endsSentence(w)
            parts[k] = nw
            pos = pos + #nw
        end
    end
    return { times = times, starts = starts, sent_end = sent_end, book = table.concat(parts) }
end

-- First and last word of the sentence that holds word k.
function M.sentenceOf(sent_end, k)
    local a = k
    while a > 1 and not sent_end[a - 1] and k - a < MAX_SENTENCE_SIDE do a = a - 1 end
    local b = k
    while b < #sent_end and not sent_end[b] and b - k < MAX_SENTENCE_SIDE do b = b + 1 end
    return a, b
end

-- Where `probe` occurs in `book`, taking the occurrence nearest to `guess`.
-- Outside the window around `guess`, the first occurrence in the book is taken.
function M.findNear(book, probe, guess)
    local before
    local h = book:find(probe, math.max(1, guess - NEAR_WINDOW), true)
    while h and h < guess do
        before = h
        h = book:find(probe, h + 1, true)
    end
    local after = h
    if after and after - guess > NEAR_WINDOW then after = nil end
    if before and after then
        return (after - guess < guess - before) and after or before
    end
    return before or after or book:find(probe, 1, true)
end

-- 3725.9 -> "1:02:05"
function M.clock(seconds)
    local s = math.floor(seconds)
    return string.format("%d:%02d:%02d", math.floor(s / 3600), math.floor(s / 60) % 60, s % 60)
end

return M
