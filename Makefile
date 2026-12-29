APP := build/Fumes.app
INSTALL_DIR ?= /Applications

.PHONY: build install package test clean

build:
	./scripts/build.sh

install: build
	pkill -x Fumes || true
	rm -rf "$(INSTALL_DIR)/Fumes.app"
	ditto "$(APP)" "$(INSTALL_DIR)/Fumes.app"
	open "$(INSTALL_DIR)/Fumes.app"

package: build
	./scripts/package.sh

test:
	cd FumesCore && swift test

clean:
	rm -rf build
