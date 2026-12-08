-- Where in the audiobook the listener is, from the player's state files.
-- Pure Lua, no KOReader code.

local M = {}

-- Audio that ffmpeg has written but the headphones have not played yet, in
-- seconds of output (after the speed change): the FIFO plus GStreamer's
-- buffers. Measured on a Paperwhite 5 (firmware 5.19.2, ffmpeg 7.0.2 static,
-- gst-launch-0.10 mixersink): after ffmpeg wrote its last sample, gst-launch
-- played on for 1.15 s, the same in two runs. Bluetooth's own delay comes on
-- top and is not in this number.
M.OUTPUT_LATENCY = 1.15

-- "<start_seconds> <speed>" -> start, speed; nil if unreadable
function M.parseStart(s)
    local start, speed = (s or ""):match("^%s*([%d%.]+)%s+([%d%.]+)")
    if not start then return nil end
    return tonumber(start), tonumber(speed)
end

-- ffmpeg -progress output -> the last out_time in seconds, or nil
function M.outSeconds(progress)
    local us
    for v in (progress or ""):gmatch("out_time_us=(%d+)") do us = tonumber(v) end
    return us and us / 1000000 or nil
end

-- Book position heard now. out_seconds counts output time (after atempo), so
-- the buffered audio is taken off in output time and the rest is scaled back
-- to book time by the speed.
function M.position(start, speed, out_seconds, latency)
    if not out_seconds then return start end
    return start + math.max(0, out_seconds - latency) * speed
end

return M
