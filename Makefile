## SPDX-License-Identifier: GPL-2.0-only

export SHELL := env bash

override target := coreboot

include make/Makefile.targets
include make/Makefile.models
include make/Makefile.nsh_script
include make/Makefile.metadata

all: help

PUSH ?= 1

date = $(shell date '+%Y-%m-%d')

BOARD_DIR = $(model)
OUTPUT_DIR = $(BOARD_DIR)/$(version)

ROMS_DIR = roms

RELEASE_NOTES = $(OUTPUT_DIR)/release_notes.md
METAINFO = $(OUTPUT_DIR)/$(sku).$(target).metainfo.xml
PAYLOAD = $(OUTPUT_DIR)/$(sku).$(file_type)
PAYLOAD_FILENAME = $(notdir $(PAYLOAD))
CAB = $(OUTPUT_DIR)/.work/$(model).cab
ROM = $(ROMS_DIR)/$(sku).bios
RELEASES_README = README.md

SUPPORT_LINK = https://support.starlabs.systems/kb/firmware/getting-started

.SILENT: help $(METAINFO)

$(OUTPUT_DIR):
	mkdir -p $@

$(ROMS_DIR):
	mkdir -p $@

COREBOOT_DIR ?= "../coreboot"

# Keep the release tree and shared coreboot build locked across both copies
# and staging. Only the boards in build-coreboot-release.sh participate.
release_models := adl_horizon lite_adl lite_glkr lite_glk starfighter_mtl starfighter_rpl \
	starbook_mtl starbook_adl_n starbook_rpl starbook_rpl_u starbook_cezanne \
	starbook_adl starbook_tgl labtop_cml labtop_kbl byte_twl byte_adl byte_cezanne

ifeq ($(words $(model)),1)
ifneq ($(filter $(release_models),$(model)),)
release_goals := $(filter release cab push_to_git $(PAYLOAD) $(ROM) $(CAB) \
	$(METAINFO) $(RELEASE_NOTES),$(MAKECMDGOALS))
endif
endif

ifneq ($(release_goals),)
.PHONY: $(release_goals) lock_release
$(release_goals): lock_release

lock_release:
	@set -e; \
	src="$(subst ",,$(COREBOOT_DIR))"; \
	[[ ! "$$src" -ef . ]] || src=; \
	for dir in . "$$src"; do \
		[[ -d "$$dir" ]] || continue; \
		exec {fd}<"$$dir"; \
		flock -n "$$fd" || { echo "ERROR: cannot lock $$dir for release"; exit 1; }; \
	done; \
	exec $(MAKE) --no-print-directory release_goals= $(release_goals)
else

$(PAYLOAD):						| $(OUTPUT_DIR)
	@set -e; if [[ -n "$(binary)" ]]; then \
		if [[ ! -f "$(binary)" ]]; then \
			echo "ERROR: binary file not found: $(binary)"; \
			exit 1; \
		fi; \
		cp "$(binary)" "$@"; \
	else \
		sed -i 's/CONFIG_LOCALVERSION=.*/CONFIG_LOCALVERSION="$(version)"/' $(COREBOOT_DIR)/configs/config.starlabs_$(model); \
		rm -rf $(COREBOOT_DIR)/build 2>/dev/null; \
		make -C $(COREBOOT_DIR) distclean; \
		make -C $(COREBOOT_DIR) defconfig KBUILD_DEFCONFIG=configs/config.starlabs_$(model); \
		make -C $(COREBOOT_DIR) -j $(shell nproc); \
		if [[ ! -f "$(COREBOOT_DIR)/build/coreboot.cap" ]]; then \
			echo "ERROR: $(COREBOOT_DIR)/build/coreboot.cap was not generated."; \
			echo "       Ensure coreboot is configured with CONFIG_DRIVERS_EFI_GENERATE_CAPSULE=y and rebuild."; \
			exit 1; \
		fi; \
		cp "$(COREBOOT_DIR)/build/coreboot.cap" "$@"; \
	fi

$(ROM):						$(PAYLOAD) | $(ROMS_DIR)
	@if [[ -n "$(binary)" ]]; then \
		case "$(binary)" in \
		*.rom|*.bios) \
			cp "$(binary)" "$@"; \
			;; \
		*) \
			if [[ -f "$(COREBOOT_DIR)/build/coreboot.rom" ]]; then \
				cp "$(COREBOOT_DIR)/build/coreboot.rom" "$@"; \
			else \
				echo "ERROR: no raw ROM available for $(sku)"; \
				echo "       provide binary=/path/to/<sku>.bios or build from source so $(COREBOOT_DIR)/build/coreboot.rom exists"; \
				exit 1; \
			fi; \
			;; \
		esac; \
	else \
		if [[ ! -f "$(COREBOOT_DIR)/build/coreboot.rom" ]]; then \
			echo "ERROR: $(COREBOOT_DIR)/build/coreboot.rom was not generated."; \
			exit 1; \
		fi; \
		cp "$(COREBOOT_DIR)/build/coreboot.rom" "$@"; \
	fi

# Standard CAB
METAINFO_DEPS = Makefile make/Makefile.metadata make/Makefile.targets make/Makefile.models
$(METAINFO):					$(METAINFO_DEPS) $(RELEASE_NOTES) | $(OUTPUT_DIR)
	printf '$(metadata)' > $@

$(CAB):						$(METAINFO) $(PAYLOAD) $(RELEASE_NOTES)
	mkdir -p $(dir $@)
	gcab -cn $@ $^


# Release notes
$(RELEASE_NOTES):				| $(OUTPUT_DIR)
	if [[ ! -z "$(release_notes)" && -f "$(release_notes)" ]]; then \
	  cp $(release_notes) $(RELEASE_NOTES); \
	else \
	  nano $(RELEASE_NOTES); \
	fi;

meta_release_notes = $(shell if [[ -f "$(RELEASE_NOTES)" ]]; then \
	awk ' \
		function trim(s) { sub(/^[[:space:]]+/, "", s); sub(/[[:space:]]+$$/, "", s); return s } \
		function xml(s)  { gsub(/&/, "\\&amp;", s); gsub(/</, "\\&lt;", s); gsub(/>/, "\\&gt;", s); return s } \
		BEGIN { in_ul = 0 } \
			{ sub(/\r$$/, "", $$0) } \
		/^[[:space:]]*$$/ { if (in_ul) { printf "        </ul>\\n"; in_ul = 0; } next; } \
		/^[[:space:]]*\*/ { \
			line = $$0; sub(/^[[:space:]]*\*[[:space:]]*/, "", line); line = xml(trim(line)); \
			if (!in_ul) { printf "        <ul>\\n"; in_ul = 1; } \
			printf "          <li>%s</li>\\n", line; \
			next; \
		} \
		{ \
			if (in_ul) { printf "        </ul>\\n"; in_ul = 0; } \
			line = xml(trim($$0)); \
			printf "        <p>%s</p>\\n", line; \
		} \
		END { if (in_ul) printf "        </ul>\\n"; } \
	' "$(RELEASE_NOTES)"; \
fi)


nsh_release_notes = $(shell if [[ -f "$(RELEASE_NOTES)" ]]; then					\
	awk '											\
		{ sub(/\r$$/, "", $$0) }								\
		{ line=$$0; gsub(/"/, "\\\\\"", line); printf "echo \\\"%s\\\"\\n", line }	\
	' "$(RELEASE_NOTES)";									\
fi)

readme_release_notes = $(shell if [[ -f "$(RELEASE_NOTES)" ]]; then	\
	awk '{ sub(/\r$$/, "", $$0); printf ">     %s\\n", $$0 }' "$(RELEASE_NOTES)"; \
fi)

GIT_BRANCH ?= $(shell git rev-parse --abbrev-ref HEAD 2>/dev/null || echo master)
link = https://raw.githubusercontent.com/StarLabsLtd/firmware/$(GIT_BRANCH)/$(OUTPUT_DIR)


push_to_git:
	if ! grep -qE "^[#]+[[:space:]]*\\[$(version)\\]" "$(RELEASES_README)" 2>/dev/null; then \
		printf "\n#### [$(version)] $(date)\n" >> "$(RELEASES_README)"; \
		printf '$(readme_release_notes)\n' >> "$(RELEASES_README)"; \
	fi
	git add $(METAINFO) $(PAYLOAD) $(RELEASE_NOTES) $(ROM) $(RELEASES_README)
	if git diff --cached --quiet; then \
		echo "NOTE: No changes to commit"; \
	else \
		{ \
			printf "firmware: %s %s\n\n" "$(model)" "$(version)"; \
			printf "Board: %s\n" "$(model)"; \
			printf "Model: %s\n" "$(name)"; \
			printf "SKU: %s\n" "$(sku)"; \
			printf "Target: %s\n" "$(target)"; \
			printf "Version: %s\n" "$(version)"; \
			printf "Date: %s\n" "$(date)"; \
			printf "Support: %s\n" "$(SUPPORT_LINK)"; \
			printf "\nArtifacts:\n"; \
			printf "  Capsule: %s\n" "$(link)/$(notdir $(PAYLOAD))"; \
			printf "  Metadata: %s\n" "$(link)/$(notdir $(METAINFO))"; \
			printf "\nRelease notes:\n"; \
			if [[ -f "$(RELEASE_NOTES)" ]]; then awk '{ sub(/\r$$/, ""); print }' "$(RELEASE_NOTES)"; fi; \
		} | git commit -F -; \
	fi

release: 					$(PAYLOAD) $(METAINFO) $(RELEASE_NOTES) $(ROM)

ifeq ($(PUSH),1)
release: push_to_git
endif

cab: 						$(CAB)

endif

help:
	printf "Star Labs Firmware\n\n"
	printf "Usage\n"
	printf "\nThis repo stores coreboot releases as:\n"
	printf "  <board>/<version>/{<sku>.cap, <sku>.coreboot.metainfo.xml, release_notes.md}\n"
	printf "  roms/<sku>.bios\n"

	printf "\nmodel:\n"
	printf "%-25s %s\n"	"lite_apl"		"StarLite Mk II"
	printf "%-25s %s\n"	"lite_glk"		"StarLite Mk III"
	printf "%-25s %s\n"	"lite_glkr"		"StarLite Mk IV"
	printf "%-25s %s\n"	"lite_adl"		"StarLite Mk V"
	printf "%-25s %s\n"	"labtop_kbl"		"StarLabTop Mk III"
	printf "%-25s %s\n" 	"labtop_cml"		"StarLabTop Mk IV"
	printf "%-25s %s\n"	"starbook_tgl"		"StarBook Mk V"
	printf "%-25s %s\n"	"starbook_adl"		"StarBook Mk VI - Intel"
	printf "%-25s %s\n"	"starbook_cezanne"	"StarBook Mk VI - AMD"
	printf "%-25s %s\n"	"starbook_rpl"		"StarBook Mk VI-r2 - Intel"
	printf "%-25s %s\n"	"starbook_adl_n"	"StarBook Mk VII-N"
	printf "%-25s %s\n"	"starbook_mtl"		"StarBook Mk VII-U"
	printf "%-25s %s\n"	"starfighter_rpl"	"StarFighter Mk I"
	printf "%-25s %s\n"	"starfighter_mtl"	"StarFighter Mk II"
	printf "%-25s %s\n"	"adl_horizon"		"StarBook Horizon"
	printf "%-25s %s\n"	"byte_cezanne"		"Byte Mk I"
	printf "%-25s %s\n"	"byte_adl"		"Byte Mk II"
	printf "%-25s %s\n"	"byte_twl"		"Byte Mk III"

	printf "\nversion:\n"
	printf "%-25s %s\n"	"pair"			"1.00"
	printf "%-25s %s\n"	"triplet"		"1.0.0"

	printf "\nExample usage:\n"
	printf "./build-coreboot-release.sh starbook_adl 8.18 /path/to/release_notes.md [/path/to/coreboot.cap]\n"
	printf "\nIf no payload is provided, coreboot is built from COREBOOT_DIR (default: ../coreboot).\n"
	printf "If a .rom/.bios payload is provided, it is also copied to roms/<sku>.bios.\n\n"
	printf "Set meta_no_ux_capsule=1 to add LVFS::DeviceFlags=no-ux-capsule.\n\n"

.PHONY: help release cab push_to_git
