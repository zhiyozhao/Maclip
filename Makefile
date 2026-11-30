APP := .build/Maclip.app
VERSION := $(shell Scripts/version.sh 2>/dev/null)
DMG := Artifacts/Maclip-$(VERSION).dmg
RELEASE_VERSION ?= 1.0.0
RELEASE_DMG := Artifacts/Maclip-$(RELEASE_VERSION).dmg
TEST_ARGS ?=
SWIFTPM_ARGS ?=

.PHONY: check lint build test test-ui perf-search run package release demo shots security clean

## check: 静态检查 + 单元测试 + 构建（CI 使用同一入口）
check: lint test build

lint:
	plutil -lint Info.plist
	ruby Scripts/verify-deployment-target.rb
	bash -n Scripts/build-app.sh
	bash -n Scripts/version.sh
	bash -n Scripts/release.sh
	bash -n Scripts/verify-release-strings.sh

build:
	swift build $(SWIFTPM_ARGS)

test:
	# AppKit integration tests share NSApp/key-window state; CPU benchmarks
	# also need to avoid competing with unrelated long-document workers.
	MACLIP_TEST_PROCESS=1 swift test $(SWIFTPM_ARGS) --no-parallel $(TEST_ARGS)

test-ui:
	@echo "Maclip has no separate UI test target; UI regressions are covered by Swift Testing integration suites."

## perf-search: 合成语料 release 性能；串行运行，避免共享原生 scheme 锁互相干扰
perf-search:
	MACLIP_TEST_PROCESS=1 MACLIP_FZFP_PROFILE=1 swift test $(SWIFTPM_ARGS) -c release --no-parallel --filter firstAppendAndBackspaceSearchLatency
	MACLIP_TEST_PROCESS=1 MACLIP_FZFP_PROFILE=1 swift test $(SWIFTPM_ARGS) -c release --no-parallel --filter longDocumentCostBreakdown

## run: 打包 DEV X 签名的 release app，做 5 秒启动冒烟后只关闭本次启动的进程
run:
	Scripts/build-app.sh
	@set -eu; \
	"$(APP)/Contents/MacOS/Maclip" & pid=$$!; \
	trap 'kill $$pid 2>/dev/null || true' EXIT INT TERM; \
	sleep 5; \
	kill -0 $$pid; \
	echo "Maclip launch smoke test passed (5s)"

## package: 产出 DEV X 签名的 .app 和 DMG
package:
	Scripts/version.sh >/dev/null
	Scripts/build-app.sh
	rm -rf Artifacts/dmg
	mkdir -p Artifacts/dmg
	cp -R "$(APP)" Artifacts/dmg/
	ln -s /Applications Artifacts/dmg/Applications
	hdiutil create -volname Maclip -srcfolder Artifacts/dmg -ov -format UDZO "$(DMG)"
	@echo "built $(APP) + $(DMG)"

release: check
	Scripts/release.sh "$(RELEASE_VERSION)"

## demo: serve the synthetic website demo on loopback only
demo:
	node Scripts/serve-site.mjs

## shots: render synthetic promotional images at 2x (requires playwright-cli)
shots:
	playwright-cli -s=maclip-artwork open --config=Scripts/artwork.config.json
	playwright-cli -s=maclip-artwork run-code --filename=Scripts/render-artwork.js
	playwright-cli -s=maclip-artwork close

security:
	@command -v gitleaks >/dev/null || { echo "gitleaks is required for make security" >&2; exit 2; }
	gitleaks git --redact --exit-code=1 --log-opts='--all'

clean:
	swift package clean
	rm -rf .build Artifacts
