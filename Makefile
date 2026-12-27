# make install              build, replace /Applications/Hop.app and start it
# make release VERSION=1.1.0   see release.sh

DERIVED := build/DerivedData
APP := build/Hop.app
DEBUG_APP := $(DERIVED)/Build/Products/Debug/Hop.app

.PHONY: build debug run install clean logs release

build:            ## Release build, signed: build/Hop.app
	./build.sh

debug:            ## Debug build
	@mkdir -p build
	xcodebuild -project Hop.xcodeproj -scheme Hop -configuration Debug -derivedDataPath $(DERIVED) build >build/debug.log 2>&1 \
	  || { grep -E "error:" build/debug.log | head -20; echo "Build failed, see build/debug.log"; exit 1; }

run: debug        ## Build & (re)start the debug app
	-pkill -f "Hop.app/Contents/MacOS/Hop"
	open $(DEBUG_APP)

install: build    ## Copy the release build to /Applications and start it
	-pkill -f "Hop.app/Contents/MacOS/Hop"
	rm -rf /Applications/Hop.app
	ditto $(APP) /Applications/Hop.app
	open /Applications/Hop.app

logs:             ## Stream Hop's log
	/usr/bin/log stream --predicate 'subsystem == "dev.hop.Hop"' --info --style compact

clean:
	rm -rf build

release:          ## Publish a new version, see release.sh
	@test -n "$(VERSION)" || { echo "usage: make release VERSION=1.2.3"; exit 1; }
	./release.sh "$(VERSION)"
