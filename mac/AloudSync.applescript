-- Aloud Sync for the Mac: drop a book (EPUB) and its audiobook on the app, or
-- open it and choose them. The work runs in a Terminal window, where its
-- progress shows; build_sync.py is inside the app.

on run
	set picked to choose file with prompt "Choose the book (EPUB) and its audiobook:" with multiple selections allowed
	build(picked)
end run

on open dropped
	build(dropped)
end open

on build(chosen)
	set tool to POSIX path of (path to resource "build_sync.py")
	set cmd to "clear; python3 " & quoted form of tool
	repeat with f in chosen
		set cmd to cmd & " " & quoted form of POSIX path of f
	end repeat
	tell application "Terminal"
		activate
		do script cmd
	end tell
end build
