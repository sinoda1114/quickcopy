APP_NAME := QuickCopy
BUILD_DIR := .build
APP_DIR := $(BUILD_DIR)/$(APP_NAME).app
MACOS_DIR := $(APP_DIR)/Contents/MacOS
RESOURCES_DIR := $(APP_DIR)/Contents/Resources
ICONSET_DIR := $(BUILD_DIR)/$(APP_NAME).iconset
ICON_FILE := $(BUILD_DIR)/$(APP_NAME).icns
INSTALL_DIR := /Applications
INSTALLED_APP := $(INSTALL_DIR)/$(APP_NAME).app

.PHONY: build test icon bundle install run clean

build:
	swift build -c release

test:
	swift test

icon:
	swift Tools/GenerateIcon.swift "$(ICONSET_DIR)"
	iconutil -c icns "$(ICONSET_DIR)" -o "$(ICON_FILE)"

bundle: build icon
	rm -rf "$(APP_DIR)"
	mkdir -p "$(MACOS_DIR)" "$(RESOURCES_DIR)"
	cp "$$(swift build -c release --show-bin-path)/$(APP_NAME)" "$(MACOS_DIR)/$(APP_NAME)"
	cp Resources/Info.plist "$(APP_DIR)/Contents/Info.plist"
	cp "$(ICON_FILE)" "$(RESOURCES_DIR)/$(APP_NAME).icns"
	codesign --force --deep --sign - "$(APP_DIR)"

install: bundle
	mkdir -p "$(INSTALL_DIR)"
	rm -rf "$(INSTALLED_APP)"
	ditto "$(APP_DIR)" "$(INSTALLED_APP)"

# 起動中のままだと open は古いアプリを前面に出すだけなので、先に終了させる。
run: install
	pkill -x "$(APP_NAME)" || true
	for i in $$(seq 50); do pgrep -x "$(APP_NAME)" >/dev/null || break; sleep 0.1; done
	open "$(INSTALLED_APP)"

clean:
	rm -rf "$(BUILD_DIR)"
