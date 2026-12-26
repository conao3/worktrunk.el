## Makefile

REPO_USER    := conao3
PACKAGE_NAME := worktrunk
REPO_NAME    := worktrunk.el

EMACS        ?= emacs
ELSMITH      ?= elsmith
SRCS         := $(filter-out %-autoloads.el,$(wildcard *.el))

##################################################

.PHONY: all help build lint test test-e2e version-check check clean

all: help

help:
	$(info )
	$(info Commands)
	$(info ========)
	$(info   - make               # Show this help)
	$(info   - make build         # Compile Elisp files)
	$(info   - make lint          # Lint Elisp files)
	$(info   - make test          # Compile Elisp files and test $(PACKAGE_NAME))
	$(info   - make test-e2e      # Test $(PACKAGE_NAME) against the real wt binary on PATH)
	$(info   - make version-check # Check uses of functions newer than the minimum Emacs)
	$(info   - make check         # Build, lint, test, test-e2e and version-check)
	$(info )
	$(info Cleaning)
	$(info ========)
	$(info   - make clean         # Clean compiled files)
	$(info )
	$(info This Makefile requires `keg`)
	$(info See https://github.com/$(REPO_USER)/$(REPO_NAME)#contribution)
	$(info )

##############################

build:
	keg build

lint: build
	keg lint

test: build
	keg exec $(EMACS) --batch -L . -l test/$(PACKAGE_NAME)-tests.el -f cort-test-run

test-e2e: build
	keg exec $(EMACS) --batch -L . -l test/$(PACKAGE_NAME)-e2e-tests.el -f ert-run-tests-batch-and-exit
	keg exec $(EMACS) --batch -L . -l test/$(PACKAGE_NAME)-e2e-tests.el -f cort-test-run

version-check:
	@status=0; for f in $(SRCS); do \
	  json=$$($(ELSMITH) check check-file --file "$$f" --output json) || exit 1; \
	  out=$$(printf '%s' "$$json" | jq -r '.Diagnostics[] | select(.Code == "emacs-version-requirement") | "\(.Line + 1):\(.Character + 1): \(.Message)"') || exit 1; \
	  if [ -n "$$out" ]; then printf '%s\n' "$$out" | sed "s|^|$$f:|"; status=1; fi; \
	done; exit $$status

check: build lint test test-e2e version-check

clean:
	keg clean
