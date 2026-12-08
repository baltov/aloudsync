-- Aloud Sync for the Mac: drop a book (EPUB) and its audiobook on the app, or
-- open it and choose them, then choose where the timing files go (the
-- folder dialog can also make a new folder). The work runs in a Terminal
-- window, where its progress shows; build_sync.py is inside the app. When it
-- is done, the folder opens in Finder.

on run
	set picked to choose file with prompt "Choose the book (EPUB) and its audiobook:" with multiple selections allowed
	build(picked)
end run

on open dropped
	build(dropped)
end open

on build(chosen)
	-- the book's folder is offered first
	set firstPath to POSIX path of item 1 of chosen
	repeat with f in chosen
		if POSIX path of f ends with ".epub" then set firstPath to POSIX path of f
	end repeat
	set bookFolder to POSIX file (do shell script "dirname " & quoted form of firstPath) as alias
	set outFolder to choose folder with prompt "Choose where to save the timing files (or make a new folder):" default location bookFolder
	set outPath to POSIX path of outFolder

	set tool to POSIX path of (path to resource "build_sync.py")
	set cmd to "clear; python3 " & quoted form of tool & " -o " & quoted form of outPath
	repeat with f in chosen
		set cmd to cmd & " " & quoted form of POSIX path of f
	end repeat
	set cmd to cmd & " && open " & quoted form of outPath
	tell application "Terminal"
		activate
		do script cmd
	end tell
end build
