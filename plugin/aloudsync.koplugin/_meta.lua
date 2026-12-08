-- KOReader loads this file before the plugin's folder is on package.path, so
-- the translations are loaded from this file's own folder.
local gettext = require("gettext")
local dir = debug.getinfo(1, "S").source:match("^@(.*/)") or "./"
local _ = dofile(dir .. "aloudsync_l10n.lua").translator(gettext.current_lang, gettext)

return {
    fullname = _("Aloud sync"),
    description = _("Plays the audiobook in KOReader and turns the pages with the narrator, from word timings made with aloudsync-build. Kindle only."),
}
