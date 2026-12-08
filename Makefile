PREFIX ?= $(HOME)/.local
APP = dist/Aloud Sync.app

.PHONY: test install app dist
test:
	luajit tests/lua/run.lua
	luajit tests/lua/smoke.lua
	sh tests/test_player.sh
	python3 -m unittest discover -s tests

# the aloudsync-build command, linked into $(PREFIX)/bin
install:
	mkdir -p "$(PREFIX)/bin"
	ln -sf "$(CURDIR)/bin/aloudsync-build" "$(PREFIX)/bin/aloudsync-build"

# the Mac app: drop a book and its audiobook on it
app:
	rm -rf "$(APP)"
	mkdir -p dist
	osacompile -o "$(APP)" mac/AloudSync.applescript
	cp tools/build_sync.py "$(APP)/Contents/Resources/"
	codesign --force --sign - "$(APP)"

# the two release files: the plugin to unzip on the Kindle, and the Mac app
dist: app
	rm -f dist/aloudsync-kindle.zip dist/Aloud-Sync-mac.zip
	python3 tools/package.py dist/aloudsync-kindle.zip
	cd dist && ditto -c -k --norsrc --noextattr --keepParent "Aloud Sync.app" Aloud-Sync-mac.zip
