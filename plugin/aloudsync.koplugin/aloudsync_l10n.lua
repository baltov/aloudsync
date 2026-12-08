-- The plugin's own translations. KOReader's gettext catalogues do not hold a
-- plugin's strings, so the plugin keeps its own table per language and falls
-- back to gettext (which returns the English text) for anything else.

local M = {}

M.bg = {
    ["Aloud sync"] = "Aloud sync",
    ["Plays the audiobook in KOReader and turns the pages with the narrator, from word timings made with aloudsync-build. Kindle only."] =
        "Пуска аудиокнигата в KOReader и обръща страниците с гласа по времената на думите от aloudsync-build. Само за Kindle.",
    ["Audiobook (Aloud sync)"] = "Аудиокнига (Aloud sync)",
    ["Audiobook path"] = "Път до аудиокнигата",
    ["Audiobook: back 30 seconds"] = "Аудио: назад 30 секунди",
    ["Audiobook: forward 30 seconds"] = "Аудио: напред 30 секунди",
    ["Audiobook: play from the selected word"] = "Аудио: пусни от избраната дума",
    ["Audiobook: play/pause"] = "Аудио: пусни/пауза",
    ["Back 30 seconds"] = "Назад 30 секунди",
    ["Cancel"] = "Отказ",
    ["Cannot find the place in the book"] = "Не намирам мястото в книгата",
    ["Cannot find this word in the book data"] = "Не намирам думата в данните за книгата",
    ["Follow the text"] = "Следвай текста",
    ["Forward 30 seconds"] = "Напред 30 секунди",
    ["In sync (page %1)"] = "В синхрон (стр. %1)",
    ["Mark the sentence being read"] = "Маркирай изречението, което се чете",
    ["Underline"] = "Подчертаване",
    ["Grey background"] = "Сив фон",
    ["Off"] = "Изключено",
    ["Play from here"] = "Пусни оттук",
    ["Wi-Fi (Bluetooth stays on)"] = "Wi-Fi (Bluetooth остава)",
    ["No word data for this book: the page will not follow"] =
        "Няма данни за думите на тази книга: страницата няма да следва гласа",
    ["No audiobook named like this book: set its path in the menu"] =
        "Няма аудиокнига със същото име като книгата: задай пътя в менюто",
    ["No word data for this book"] = "Няма данни за думите на тази книга",
    ["Page %1 → %2"] = "Стр. %1 → %2",
    ["Paused"] = "Пауза",
    ["Play / pause"] = "Пусни / пауза",
    ["Playing from %1"] = "Пускам от %1",
    ["Playing"] = "Продължавам",
    ["Save"] = "Запази",
    ["Saved"] = "Записано",
    ["Select a word first"] = "Първо избери дума",
    ["Show Wi-Fi and Bluetooth in the top status bar"] = "Показвай Wi-Fi и Bluetooth в горната лента",
    ["Speed (voice pitch kept)"] = "Скорост (без промяна на гласа)",
    ["Stop"] = "Спри",
    ["Stopped"] = "Спряно",
    ["The audiobook file is missing"] = "Файлът на аудиокнигата липсва",
    ["The audiobook is not playing"] = "Аудиокнигата не върви",
    ["The audiobook stopped with an error"] = "Аудиокнигата спря с грешка",
    ["The headphones are not connected"] = "Слушалките не са свързани",
    ["This Kindle has no GStreamer player (gst-launch)"] = "Този Kindle няма плеър GStreamer (gst-launch)",
    ["Wi-Fi: %1 · BT: %2"] = "Wi-Fi: %1 · BT: %2",
    ["connected"] = "свързан",
    ["ffmpeg is missing: copy ffmpeg-armhf to /mnt/us/aloud/bin/"] =
        "Няма ffmpeg: копирай ffmpeg-armhf в /mnt/us/aloud/bin/",
    ["off"] = "изкл.",
    ["on"] = "вкл.",
}

local TABLES = { bg = M.bg }

-- lang is KOReader's language code ("bg_BG", "en", "C"); gettext is the
-- fallback for languages and strings the plugin has no table for
function M.translator(lang, gettext)
    local tbl = TABLES[tostring(lang or ""):match("^(%a%a)")]
    return function(msg)
        return tbl and tbl[msg] or gettext(msg)
    end
end

return M
