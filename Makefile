# install — repo conformance surface: build the .oo installer & suites,
# and smoke the pure-.oo ooda-install flag contract end to end.
OODA_COMPILER ?= $(HOME)/.openooda/bin/ooda-compiler
RESOLVED_COMP := $(if $(wildcard $(OODA_COMPILER)),$(OODA_COMPILER),$(HOME)/.openooda/bin/ooda-compiler)
export OODA_COMPILER
OODA_READDIR ?= $(HOME)/.openooda:$(CURDIR):/usr:/lib:/lib64
OODA_WRITEDIR ?= $(CURDIR)
OO_LIST_AMBIENT_QUOTA ?= 8589934592
OODA_RUNTIME_ROOT ?= $(HOME)/.openooda/bin
export OODA_RUNTIME_ROOT
OODA_STANDARD_ROOT ?= $(HOME)/.openooda/ooda-standard
export OODA_STANDARD_ROOT
TF := .ooda-cache/test_functional
TR := .ooda-cache/test_refusal
TIF := .ooda-cache/test_install_functional
TIR := .ooda-cache/test_install_refusal
PB := .ooda-cache/publish-hub
IB := dist/ooda-install-linux-x86_64
IO := dist/ooda-install-openooda-x86_64
IW := dist/ooda-install-windows-x86_64.exe
ENV := OO_LIST_AMBIENT_QUOTA=$(OO_LIST_AMBIENT_QUOTA) OO_LINT_ROOTS=$(CURDIR) \
	OODA_COMPILER=$(RESOLVED_COMP) \
	OODA_FS_READDIR=$(OODA_READDIR) OODA_FS_WRITEDIR=$(OODA_WRITEDIR) \
	OODA_RUNTIME_ROOT=$(OODA_RUNTIME_ROOT) OODA_STANDARD_ROOT=$(OODA_STANDARD_ROOT)
SRC := $(shell find . -name '*.oo' -not -path './.git/*' -not -path './.ooda-cache/*' -not -path './bin/*' -not -path './dist/*' | sort)

.PHONY: all build build-openooda build-windows publish-bin install-bin install-win64 test check verify det clean

all: build test

build: $(TF) $(TR) $(TIF) $(TIR) $(PB) $(IB)
	@$(ENV) $(RESOLVED_COMP) check anchor.oo
	@$(ENV) $(RESOLVED_COMP) check cli/main.oo

publish-bin: $(PB)

install-bin: $(IB)

build-openooda: $(IO)

build-windows: $(IW)

install-win64: $(IW)

$(IB): $(SRC)
	@mkdir -p dist bin
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux cli/main.oo -o $(IB)
	@install -m 0755 $(IB) bin/ooda-install

$(IO): $(SRC)
	@mkdir -p dist
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-openooda cli/main.oo -o $(IO)

$(IW): $(SRC)
	@mkdir -p dist
	$(ENV) $(RESOLVED_COMP) build --target x86_64-w64-mingw32 cli/main.oo -o $(IW)

$(TIF): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux tests/test_install_functional.oo -o $(TIF)

$(TIR): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux tests/test_install_refusal.oo -o $(TIR)

$(PB): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux core/publish/publish_hub.oo -o $(PB)

$(TF): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux tests/test_functional.oo -o $(TF)

$(TR): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build --forbid-recursion --target x86_64-linux tests/test_refusal.oo -o $(TR)

test: build
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TF) | grep -q "PASS: functional" && echo "PASS: functional suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TR) | grep -q "PASS: refusal" && echo "PASS: refusal suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TIF) | grep -q "PASS: ooda-install functional" && echo "PASS: ooda-install functional suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TIR) | grep -q "PASS: ooda-install refusal" && echo "PASS: ooda-install refusal suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@$(ENV) ./$(IB) --help | grep -q -- "--selftest-sig" && echo "PASS: --help documents --selftest-sig"
	@$(ENV) ./$(IB) --version | grep -qF "openOODA installer $$(cat VERSION)" && echo "PASS: --version aligns with VERSION"
	@$(ENV) ./$(IB) --selftest-sha | grep -q "selftest-sha" && echo "PASS: --selftest-sha"
	@$(ENV) ./$(IB) --selftest-sig | grep -q "selftest-sig" && echo "PASS: --selftest-sig"
	@$(ENV) ./$(IB) --dry-run --yes --profile desktop --no-path | grep -q "dry-run" && echo "PASS: --dry-run --profile desktop"
	@OODA_OS=openooda $(ENV) ./$(IB) --dry-run --yes --no-path | grep -q "target=openooda" && echo "PASS: OODA_OS=openooda auto-detects target=openooda"
	@rc=0; out=$$(OODA_OS=darwin $(ENV) ./$(IB) --dry-run --yes --no-path 2>/dev/null) || rc=$$?; [ "$$rc" = "2" ] && [ -z "$$out" ] && echo "PASS: invalid OODA_OS=darwin refused (exit 2, stdout 0B)"
	@rc=0; out=$$($(ENV) ./$(IB) --bogus-flag-zzz 2>/dev/null) || rc=$$?; [ "$$rc" = "2" ] && [ -z "$$out" ] && echo "PASS: unknown flag refused (exit 2, stdout 0B)"
	@rc=0; out=$$($(ENV) ./$(IB) --pkg 2>/dev/null) || rc=$$?; [ "$$rc" = "2" ] && [ -z "$$out" ] && echo "PASS: --pkg missing arg refused (exit 2, stdout 0B)"
	@rc=0; out=$$($(ENV) ./$(IB) --pkg --group 2>/dev/null) || rc=$$?; [ "$$rc" = "2" ] && [ -z "$$out" ] && echo "PASS: --pkg swallowed flag refused (exit 2, stdout 0B)"
	@echo "ALL TESTS PASSED"

verify: check test

det: $(IB)
	@$(ENV) $(RESOLVED_COMP) build --deterministic --target x86_64-linux cli/main.oo -o .ooda-cache/det_a > /dev/null
	@$(ENV) $(RESOLVED_COMP) build --deterministic --target x86_64-linux cli/main.oo -o .ooda-cache/det_b > /dev/null
	@cmp -s .ooda-cache/det_a .ooda-cache/det_b && sha256sum .ooda-cache/det_a && echo "PASS: deterministic build (byte-identical)" || (echo "FAIL: nondeterministic build"; exit 1)

check:
	@for f in $(SRC); do $(ENV) $(RESOLVED_COMP) check "$$f" > /dev/null || exit 1; done
	@echo "PASS: ooda-compiler check holds on all .oo files"
	@bash -n publish-hub.sh && for f in pkg/*/profile.d.sh pkg/apt/debian/profile.d.sh; do bash -n "$$f"; done
	@echo "PASS: bash -n on publish-hub.sh pkg profile fragments"

clean:
	@rm -rf .ooda-cache
