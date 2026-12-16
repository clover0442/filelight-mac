# SPDX-License-Identifier: GPL-2.0-only OR GPL-3.0-only OR LicenseRef-KDE-Accepted-GPL
# SPDX-FileCopyrightText: 2026 Filelight for macOS contributors

PROJECT     := Filelight.xcodeproj
SCHEME      := Filelight
BUILD_DIR   := build
DERIVED     := $(BUILD_DIR)/DerivedData
APP         := $(DERIVED)/Build/Products/Release/Filelight.app
XCODEBUILD  := xcodebuild -project $(PROJECT) -scheme $(SCHEME) -derivedDataPath $(DERIVED)

.PHONY: all project build debug run test test-core test-app test-ui check-archs clean fixtures

all: build

## Generate Filelight.xcodeproj from project.yml (needs `brew install xcodegen`).
## Always regenerated, because the project lists source files and new ones appear often.
project:
	xcodegen generate --spec project.yml --quiet

## Universal (arm64 + x86_64) release build: build/DerivedData/Build/Products/Release/Filelight.app
build: project
	$(XCODEBUILD) -configuration Release -destination 'generic/platform=macOS' build
	@$(MAKE) --no-print-directory check-archs

debug: project
	$(XCODEBUILD) -configuration Debug -destination 'platform=macOS' build

run: build
	open "$(APP)"

check-archs:
	@archs="$$(lipo -archs "$(APP)/Contents/MacOS/Filelight")"; echo "Filelight architectures: $$archs"; \
	case "$$archs" in *arm64*x86_64*|*x86_64*arm64*) ;; *) echo "expected a Universal binary" >&2; exit 1;; esac

## All tests: the core package, then the app's unit and UI tests.
test: test-core test-app test-ui

test-core:
	swift test --package-path Packages/FilelightCore

test-app: project
	$(XCODEBUILD) -configuration Debug -destination 'platform=macOS' -only-testing:FilelightTests test

test-ui: project
	$(XCODEBUILD) -configuration Debug -destination 'platform=macOS' -only-testing:FilelightUITests test

## Regenerate the layout golden files from the upstream reference implementation.
fixtures:
	python3 -I Tools/reference-layout/generate_fixtures.py

clean:
	rm -rf $(BUILD_DIR) $(PROJECT)
