# install — repo conformance surface: build the .oo checkers, run both suites,
# and smoke the install.sh flag contract end to end.
OODA_COMPILER ?= $(HOME)/.openooda/bin/ooda-compiler
RESOLVED_COMP := $(if $(wildcard $(OODA_COMPILER)),$(OODA_COMPILER),$(HOME)/.openooda/bin/ooda-compiler)
export OODA_COMPILER
OODA_READDIR ?= $(HOME)/.openooda:$(CURDIR):/tmp:/usr:/lib:/lib64
OODA_WRITEDIR ?= $(CURDIR):/tmp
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
IW := dist/ooda-install-windows-x86_64.exe
ENV := OO_LIST_AMBIENT_QUOTA=$(OO_LIST_AMBIENT_QUOTA) OO_LINT_ROOTS=$(CURDIR) \
	OODA_COMPILER=$(RESOLVED_COMP) \
	OODA_FS_READDIR=$(OODA_READDIR) OODA_FS_WRITEDIR=$(OODA_WRITEDIR) \
	OODA_RUNTIME_ROOT=$(OODA_RUNTIME_ROOT) OODA_STANDARD_ROOT=$(OODA_STANDARD_ROOT) OODA_NO_JAIL=1
SRC := $(shell find . -name '*.oo' -not -path './.git/*' -not -path './.ooda-cache/*' -not -path './bin/*' -not -path './dist/*' | sort)

.PHONY: all build publish-bin install-bin install-win64 test check clean

all: build test

build: $(TF) $(TR) $(TIF) $(TIR) $(PB)
	@$(ENV) $(RESOLVED_COMP) check anchor.oo
	@$(ENV) $(RESOLVED_COMP) check cli/main.oo

publish-bin: $(PB)

install-bin: $(IB)

install-win64: $(IW)

$(IB): $(SRC)
	@mkdir -p dist
	$(ENV) $(RESOLVED_COMP) build cli/main.oo -o $(IB)

$(IW): $(SRC)
	@mkdir -p dist
	$(ENV) $(RESOLVED_COMP) build --target x86_64-w64-mingw32 cli/main.oo -o $(IW)

$(TIF): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build tests/test_install_functional.oo -o $(TIF)

$(TIR): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build tests/test_install_refusal.oo -o $(TIR)

$(PB): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build core/publish/publish_hub.oo -o $(PB)

$(TF): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build tests/test_functional.oo -o $(TF)

$(TR): $(SRC)
	@mkdir -p .ooda-cache
	$(ENV) $(RESOLVED_COMP) build tests/test_refusal.oo -o $(TR)

test: build
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TF) | grep -q "PASS: functional" && echo "PASS: functional suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TR) | grep -q "PASS: refusal" && echo "PASS: refusal suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TIF) | grep -q "PASS: ooda-install functional" && echo "PASS: ooda-install functional suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@OODA_LEAK_CHECK=1 PATH=/nonexistent $(ENV) ./$(TIR) | grep -q "PASS: ooda-install refusal" && echo "PASS: ooda-install refusal suite (PATH=/nonexistent + OODA_LEAK_CHECK=1)"
	@bash install.sh --help | grep -q -- "--selftest-sha" && echo "PASS: --help documents --selftest-sha"
	@bash install.sh --version | grep -qF "openOODA installer $$(cat VERSION)" && echo "PASS: --version aligns with VERSION"
	@bash install.sh --selftest-sha | grep -q "selftest-sha" && echo "PASS: --selftest-sha"
	@OPENOODA_DRY_RUN=1 NO_COLOR=1 bash install.sh --dry-run | grep -q "dry-run" && echo "PASS: --dry-run"
	@rc=0; bash install.sh --bogus-flag-zzz >/dev/null 2>&1 || rc=$$?; [ "$$rc" = "1" ] && echo "PASS: unknown flag refused (exit 1)"
	@rc=0; bash install.sh --pkg >/dev/null 2>&1 || rc=$$?; [ "$$rc" = "1" ] && echo "PASS: --pkg missing arg refused (exit 1)"
	@rc=0; bash install.sh --pkg --group >/dev/null 2>&1 || rc=$$?; [ "$$rc" = "1" ] && echo "PASS: --pkg swallowed flag refused (exit 1)"
	@grep -q 'shell-init fish | source' install.sh && echo "PASS: installer ships fish shell-init"
	@grep -q 'shell-init pwsh | Out-String' install.sh && echo "PASS: installer ships pwsh shell-init"
	@grep -q 'shell-init nu > ' install.sh && echo "PASS: installer ships nu shell-init"
	@echo "ALL TESTS PASSED"

check:
	@for f in $(SRC); do $(ENV) $(RESOLVED_COMP) check "$$f" > /dev/null || exit 1; done
	@echo "PASS: ooda-compiler check holds on all .oo files"
	@bash -n install.sh && bash -n publish-hub.sh && for f in pkg/*/profile.d.sh; do bash -n "$$f"; done
	@echo "PASS: bash -n on install.sh publish-hub.sh pkg profile fragments"

clean:
	@rm -rf .ooda-cache
