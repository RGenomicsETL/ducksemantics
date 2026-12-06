# DuckClinSemantics: DuckDB extension over the stable C API (v1.5.6), so one
# artifact loads in DuckDB 1.5.6 and later. The extension code is C; the model
# runtime is the vendored llama.cpp, built with CMake and a C++17 compiler and
# reached only through src/dcs_llm.h.
EXTENSION     = duckclinsemantics
VERSION       = $(shell sed -n 's/^version:[[:space:]]*//p' description.yml)
ABI_VERSION   = v1.5.6
DUCKDB       ?= duckdb
PLATFORM     ?= $(shell $(DUCKDB) -noheader -list -c 'PRAGMA platform' 2>/dev/null || echo linux_amd64)

CC           ?= cc
# -ffp-contract=off keeps float reductions bit-identical across ISAs.
CFLAGS       ?= -O3
override CFLAGS += -std=c11 -fPIC -fvisibility=hidden -ffp-contract=off \
                -Wall -Wextra -Wpedantic -Wshadow -Wno-unused-parameter
override CPPFLAGS += -D_POSIX_C_SOURCE=200809L -Iduckdb_capi -DDUCKDB_EXTENSION_NAME=$(EXTENSION) \
                -DDUCKDB_EXTENSION_API_VERSION_MAJOR=1 -DDUCKDB_EXTENSION_API_VERSION_MINOR=5 \
                -DDUCKDB_EXTENSION_API_VERSION_PATCH=6
SHLIB_LDFLAGS ?= -shared
LDLIBS       += -lm -lpthread

# Model runtime: static, hidden-visibility llama.cpp plus the C++ behind
# src/dcs_llm.h. Its symbols stay private to the extension, so another copy of
# ggml or llama.cpp in the host process cannot collide with it.
CXX          ?= c++
CMAKE        ?= cmake
CXXFLAGS     ?= -O2
CXX_STDLIB   ?= -lstdc++
LLAMA_DIR     = third_party/llama.cpp
LLAMA_BUILD   = build/llama
LLAMA_CMAKE_FLAGS ?=
LLAMA_LIBS    = $(LLAMA_BUILD)/src/libllama.a $(LLAMA_BUILD)/ggml/src/libggml.a \
                $(LLAMA_BUILD)/ggml/src/libggml-cpu.a $(LLAMA_BUILD)/ggml/src/libggml-base.a
LLM_SOURCES   = src/dcs_llm.cpp $(wildcard $(LLAMA_DIR)/common/jinja/*.cpp) \
                $(LLAMA_DIR)/common/json.cpp $(LLAMA_DIR)/common/unicode.cpp
LLM_OBJECTS   = $(patsubst %.cpp,build/llm/%.o,$(notdir $(LLM_SOURCES)))
LLM_LIBRARY   = build/llm/libdcs_llm.a
LLM_LDLIBS    = $(LLM_LIBRARY) $(LLAMA_LIBS) $(CXX_STDLIB) -ldl
LLM_LDFLAGS  ?= -Wl,--exclude-libs,ALL
vpath %.cpp src $(LLAMA_DIR)/common $(LLAMA_DIR)/common/jinja
SANITIZE      = -O1 -g -ffp-contract=off -fno-omit-frame-pointer -fsanitize=address,undefined -fno-sanitize-recover=undefined

SOURCES = $(shell tr '\n' ' ' < src/sources.list)
HEADERS = src/gguf.h src/quant.h src/tokenizer.h src/tokenizer_unicode.h src/embeddinggemma.h \
          src/lfm2.h src/dcs_llm.h src/dcs_sql.h \
          duckdb_capi/duckdb_extension.h duckdb_capi/duckdb.h
LIBRARY = build/lib$(EXTENSION).so
ARTIFACT = build/$(EXTENSION).duckdb_extension
ASAN_ARTIFACT = build/asan/$(EXTENSION).duckdb_extension
# Real model files for `make audit` (Rscript with duckdb and Rgguf installed).
GGUF_FILES ?= $(wildcard /root/bebelm/*.gguf)

TEST_EXTENSION ?= $(ARTIFACT)

.PHONY: all test native-tests native-test-artifacts test-prebuilt fixtures sanitize fuzz audit quant-oracle prefill-test prefill-bench prefill-sanitize clean vendor-check choose-bench decision-bench calibration-bench
all: $(ARTIFACT)

# GGML_NATIVE=OFF keeps the artifact portable: x86-64 builds assume AVX2.
# The artifact links the generic CPU backend only. ggml enables Metal, BLAS and
# Accelerate by default on macOS, so they are switched off by name.
$(LLAMA_BUILD)/.built: $(LLAMA_DIR)/CMakeLists.txt Makefile
	@mkdir -p build
	$(CMAKE) -S $(LLAMA_DIR) -B $(LLAMA_BUILD) -DCMAKE_BUILD_TYPE=Release -DBUILD_SHARED_LIBS=OFF \
	  -DCMAKE_POSITION_INDEPENDENT_CODE=ON -DCMAKE_C_VISIBILITY_PRESET=hidden \
	  -DCMAKE_CXX_VISIBILITY_PRESET=hidden -DCMAKE_VISIBILITY_INLINES_HIDDEN=ON \
	  -DLLAMA_BUILD_COMMON=OFF -DLLAMA_BUILD_TOOLS=OFF -DLLAMA_BUILD_EXAMPLES=OFF -DLLAMA_BUILD_TESTS=OFF \
	  -DLLAMA_BUILD_SERVER=OFF -DLLAMA_BUILD_APP=OFF -DLLAMA_BUILD_MTMD=OFF \
	  -DGGML_NATIVE=OFF -DGGML_OPENMP=OFF -DGGML_CCACHE=OFF \
	  -DGGML_METAL=OFF -DGGML_BLAS=OFF -DGGML_ACCELERATE=OFF $(LLAMA_CMAKE_FLAGS) > $(LLAMA_BUILD).configure.log 2>&1 || \
	  { tail -40 $(LLAMA_BUILD).configure.log >&2; exit 1; }
	$(CMAKE) --build $(LLAMA_BUILD) --parallel > $(LLAMA_BUILD).build.log 2>&1 || \
	  { tail -40 $(LLAMA_BUILD).build.log >&2; exit 1; }
	for library in $(LLAMA_LIBS); do test -f $$library || exit 1; done
	touch $@

$(LLAMA_LIBS): $(LLAMA_BUILD)/.built ;

# The header is committed so CMake and R builds compile it without a generator.
SQL_SOURCES = $(shell tr '\n' ' ' < sql/load.list)
src/dcs_sql.h: $(SQL_SOURCES) sql/load.list scripts/embed_sql.sh
	sh scripts/embed_sql.sh dcs_sql $(SQL_SOURCES) > $@.tmp && mv $@.tmp $@

build/llm/%.o: %.cpp src/dcs_llm.h Makefile
	@mkdir -p build/llm
	$(CXX) -std=c++17 $(CXXFLAGS) -fPIC -fvisibility=hidden -fvisibility-inlines-hidden -Isrc \
	  -I$(LLAMA_DIR)/common -I$(LLAMA_DIR)/vendor -I$(LLAMA_DIR)/include -I$(LLAMA_DIR)/src \
	  -I$(LLAMA_DIR)/ggml/include -c $< -o $@

$(LLM_LIBRARY): $(LLM_OBJECTS)
	rm -f $@
	$(AR) rcs $@ $(LLM_OBJECTS)

$(LIBRARY): $(SOURCES) $(HEADERS) $(LLM_LIBRARY) $(LLAMA_LIBS) src/sources.list Makefile
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) $(SHLIB_LDFLAGS) $(LDFLAGS) $(LLM_LDFLAGS) -o $@ $(SOURCES) $(LLM_LDLIBS) $(LDLIBS)

vendor-check:
	Rscript tools/vendor-llama/vendor-llama.R check

$(ARTIFACT): $(LIBRARY) scripts/append_metadata.sh description.yml
	sh scripts/append_metadata.sh $< $@ $(PLATFORM) $(ABI_VERSION) $(VERSION)

build/make_fixtures: test/make_fixtures.c
	@mkdir -p build
	$(CC) -std=c11 -Wall -Wextra -Wpedantic -O1 -o $@ $<

build/make_quant_fixtures: test/make_quant_fixtures.c src/quant.c src/gguf.c src/quant.h src/gguf.h Makefile
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ test/make_quant_fixtures.c src/quant.c src/gguf.c $(LDLIBS)

build/make_tokenizer_fixtures: test/make_tokenizer_fixtures.c
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $<

build/tokenizer_test: test/tokenizer_test.c src/tokenizer.c src/tokenizer.h src/tokenizer_unicode.h src/gguf.c src/gguf.h
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ test/tokenizer_test.c src/tokenizer.c src/gguf.c $(LDLIBS)

build/make_embeddinggemma_fixtures: test/make_embeddinggemma_fixtures.c
	@mkdir -p build
	$(CC) $(CFLAGS) -o $@ $<

build/embeddinggemma_test: test/embeddinggemma_test.c src/embeddinggemma.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS)
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -Isrc -o $@ test/embeddinggemma_test.c src/embeddinggemma.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS)

fixtures: build/make_fixtures build/make_quant_fixtures build/make_tokenizer_fixtures build/tokenizer_test build/make_embeddinggemma_fixtures
	@mkdir -p build/fixtures
	build/make_fixtures build/fixtures
	build/make_quant_fixtures build/fixtures
	build/make_tokenizer_fixtures build/fixtures
	build/make_embeddinggemma_fixtures build/fixtures

build/test_quant: test/quant.c src/quant.c src/gguf.c src/quant.h src/gguf.h Makefile
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ test/quant.c src/quant.c src/gguf.c $(LDLIBS)

build/bench_quant: scripts/bench_quant.c src/quant.c src/gguf.c src/quant.h src/gguf.h Makefile
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ scripts/bench_quant.c src/quant.c src/gguf.c $(LDLIBS)

build/lfm2_test: test/lfm2_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS)
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ test/lfm2_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS) -lpthread

build/lfm2_oracle: test/lfm2_oracle.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS)
	$(CC) $(CPPFLAGS) $(CFLAGS) -o $@ test/lfm2_oracle.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS) -lpthread

build/lfm2_prefill_test: test/lfm2_prefill_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS) Makefile
	@mkdir -p build
	$(CC) $(CPPFLAGS) $(CFLAGS) -Isrc -o $@ test/lfm2_prefill_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS)

# Model-backed parity and timing stay separate from the weight-free ABI suite.
LFM2_MODEL ?= $(DCS_GENERATE_MODEL)
prefill-test: build/lfm2_prefill_test
	build/lfm2_prefill_test "$(LFM2_MODEL)" parity
prefill-bench: build/lfm2_prefill_test
	build/lfm2_prefill_test "$(LFM2_MODEL)" bench
# One Parquet file of per-row dcs_choose measurements per run. DCS_THREADS
# sets dcs_threads; 0 uses half of the hardware threads.
DCS_THREADS ?= 0
choose-bench: $(ARTIFACT)
	@test -f "$(DCS_CHOOSE_MODEL)" || { echo "set DCS_CHOOSE_MODEL to a chat model GGUF" >&2; exit 1; }
	@mkdir -p build/bench
	{ echo "LOAD '$(ARTIFACT)'; SET dcs_threads = $(DCS_THREADS);"; cat test/bench/dcs_choose.sql; } | \
	  DCS_BENCH_OUT=build/bench/dcs_choose-$$(date +%Y%m%dT%H%M%S).parquet $(DUCKDB) -unsigned
# Labelled decisions answered by every model in DCS_DECISION_MODELS, a
# colon-separated list of chat model GGUF paths; one Parquet file per run.
decision-bench: $(ARTIFACT)
	@test -n "$(DCS_DECISION_MODELS)" || { echo "set DCS_DECISION_MODELS to chat model GGUF paths separated by ':'" >&2; exit 1; }
	@mkdir -p build/bench
	{ echo "LOAD '$(ARTIFACT)'; SET dcs_threads = $(DCS_THREADS);"; \
	  cat test/bench/seizure_cases.sql test/bench/dcs_decisions.sql; } | \
	  DCS_BENCH_OUT=build/bench/dcs_decisions-$$(date +%Y%m%dT%H%M%S).parquet $(DUCKDB) -unsigned
# Option probabilities on the same labelled cases, from chat models
# (DCS_CHOOSE_MODELS) and decision models (DCS_DECIDE_MODELS), with accuracy,
# confidence, Brier score and log loss; one Parquet file per run.
calibration-bench: $(ARTIFACT)
	@test -n "$(DCS_CHOOSE_MODELS)$(DCS_DECIDE_MODELS)" || \
	  { echo "set DCS_CHOOSE_MODELS or DCS_DECIDE_MODELS to GGUF paths separated by ':'" >&2; exit 1; }
	@mkdir -p build/bench
	{ echo "LOAD '$(ARTIFACT)'; SET dcs_threads = $(DCS_THREADS); SET dcs_context_tokens = 2048;"; \
	  cat test/bench/seizure_cases.sql test/bench/dcs_calibration.sql; } | \
	  DCS_BENCH_OUT=build/bench/dcs_calibration-$$(date +%Y%m%dT%H%M%S).parquet $(DUCKDB) -unsigned
prefill-sanitize: build/asan/lfm2_prefill_test
	ASAN_OPTIONS=detect_leaks=0:abort_on_error=1 UBSAN_OPTIONS=halt_on_error=1 build/asan/lfm2_prefill_test "$(LFM2_MODEL)" smoke

build/asan/lfm2_prefill_test: test/lfm2_prefill_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS) Makefile
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -Isrc -o $@ test/lfm2_prefill_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS)

build/asan/lfm2_test: test/lfm2_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS)
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -ffp-contract=off -o $@ test/lfm2_test.c src/lfm2.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS) -lpthread

test: $(ARTIFACT)
	$(MAKE) native-tests

native-test-artifacts: fixtures build/test_quant build/embeddinggemma_test build/lfm2_test

native-tests: native-test-artifacts
native-tests test-prebuilt:
	build/test_quant
	build/embeddinggemma_test
	build/lfm2_test
	DUCKDB='$(DUCKDB)' sh test/run.sh $(TEST_EXTENSION)

# The same suite against an ASan/UBSan build, run inside the DuckDB CLI.
$(ASAN_ARTIFACT): $(SOURCES) $(HEADERS) $(LLM_LIBRARY) $(LLAMA_LIBS) Makefile
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -fPIC -fvisibility=hidden -shared $(LLM_LDFLAGS) \
	  -o build/asan/lib$(EXTENSION).so $(SOURCES) $(LLM_LDLIBS) $(LDLIBS)
	sh scripts/append_metadata.sh build/asan/lib$(EXTENSION).so $@ $(PLATFORM) $(ABI_VERSION) $(VERSION)
	printf '#!/bin/sh\nLD_PRELOAD="%s:%s" ASAN_OPTIONS=detect_leaks=0:abort_on_error=1 UBSAN_OPTIONS=halt_on_error=1 exec %s "$$@"\n' \
	  "$$($(CC) -print-file-name=libasan.so)" "$$($(CC) -print-file-name=libubsan.so)" "$$(command -v $(DUCKDB))" \
	  > build/asan/duckdb && chmod +x build/asan/duckdb

build/asan/tokenizer_test: test/tokenizer_test.c src/tokenizer.c src/tokenizer.h src/tokenizer_unicode.h src/gguf.c src/gguf.h
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -o $@ test/tokenizer_test.c src/tokenizer.c src/gguf.c $(LDLIBS) -lpthread

build/asan/embeddinggemma_test: test/embeddinggemma_test.c src/embeddinggemma.c src/quant.c src/tokenizer.c src/gguf.c $(HEADERS)
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -Isrc -o $@ test/embeddinggemma_test.c src/embeddinggemma.c src/quant.c src/tokenizer.c src/gguf.c $(LDLIBS)

sanitize: $(ASAN_ARTIFACT) build/asan/tokenizer_test build/asan/embeddinggemma_test build/asan/lfm2_test fixtures
	build/asan/embeddinggemma_test
	ASAN_OPTIONS=detect_leaks=0:abort_on_error=1 UBSAN_OPTIONS=halt_on_error=1 build/asan/lfm2_test
	TOKENIZER_TEST=build/asan/tokenizer_test DUCKDB=build/asan/duckdb sh test/run.sh $(ASAN_ARTIFACT)

build/asan/fuzz_gguf: test/fuzz_gguf.c src/gguf.c src/gguf.h
	@mkdir -p build/asan
	$(CC) $(CPPFLAGS) $(SANITIZE) -std=c11 -o $@ test/fuzz_gguf.c src/gguf.c

fuzz: build/asan/fuzz_gguf fixtures
	build/asan/fuzz_gguf 20000 build/fixtures/valid.gguf build/fixtures/many.gguf

audit: $(ARTIFACT)
	Rscript scripts/audit_gguf.R $(ARTIFACT) $(GGUF_FILES)

# Developer oracle only: compiles ggml's reference quant code from an external
# source tree (Rfmalloc's pinned vendored ggml) next to ours.
GGML_DIR ?= /root/Rfmalloc/packages/Rggml/inst/ggml
ORACLE_FLAGS = -D_POSIX_C_SOURCE=200809L -O2 -std=c11 -ffp-contract=off -fPIC \
               -fvisibility=hidden -ffunction-sections -fdata-sections \
               -I$(GGML_DIR) -I$(GGML_DIR)/../include
ORACLE_SOURCES = test/ggml_oracle.c src/quant.c src/gguf.c $(GGML_DIR)/ggml-quants.c

build/oracle/ggml.so: $(ORACLE_SOURCES) src/quant.h src/gguf.h Makefile
	@mkdir -p build/oracle
	$(CC) $(ORACLE_FLAGS) -shared -Wl,--gc-sections -Wl,-z,defs -o $@ $(ORACLE_SOURCES) -lm

build/oracle/test_ggml: $(ORACLE_SOURCES) src/quant.h src/gguf.h Makefile
	@mkdir -p build/oracle
	$(CC) $(ORACLE_FLAGS) -Wl,--gc-sections -o $@ $(ORACLE_SOURCES) -lm

quant-oracle: build/oracle/ggml.so build/oracle/test_ggml
	build/oracle/test_ggml

# The source package is self-contained after bootstrap; installation never
# reaches into the repository or downloads a model.
R_PACKAGE = r/Rduckclinsemantics
R_BUILD = build/r
R_LIB = $(abspath $(R_BUILD)/library)

.PHONY: r-bootstrap r-sync-check r-build r-install r-test r-check package-readme readme site
r-bootstrap:
	Rscript $(R_PACKAGE)/tools/bootstrap.R

r-sync-check:
	Rscript $(R_PACKAGE)/tools/bootstrap.R --check

r-build: r-bootstrap
	@mkdir -p $(R_BUILD)
	rm -f $(R_BUILD)/Rduckclinsemantics_*.tar.gz
	cd $(R_BUILD) && R CMD build ../../$(R_PACKAGE)

r-install: r-build
	@mkdir -p $(R_LIB)
	R CMD INSTALL --library=$(R_LIB) $(R_BUILD)/Rduckclinsemantics_*.tar.gz

r-test: r-install
	R_LIBS=$(R_LIB) Rscript -e 'tinytest::test_package("Rduckclinsemantics")'

r-check: r-build
	cd $(R_BUILD) && R CMD check --no-manual --no-build-vignettes Rduckclinsemantics_*.tar.gz

package-readme: r-install
	cd $(R_PACKAGE) && R_LIBS=$(R_LIB) Rscript tools/render-readme.R

# Evaluates every README query in one DuckDB CLI session; DCS_README_INPUTS
# names the directory that holds the files listed under Tour.
readme: $(ARTIFACT)
	DUCKDB_CLI=$(DUCKDB) Rscript scripts/render-readme.R

# The helper owns distribution packaging, not the self-contained R build.
# Includes are absent in the R source bundle; `make all` needs C, C++17, cmake and sh.
EXTENSION_NAME := $(EXTENSION)
EXTENSION_CANONICAL := $(EXTENSION)
EXTENSION_LIB_FILENAME := lib$(EXTENSION).so
EXTENSION_VERSION := $(VERSION)
TARGET_DUCKDB_VERSION := $(ABI_VERSION)
DUCKDB_TEST_VERSION := 1.5.6
PROJ_DIR := $(CURDIR)
CI_TOOLS_MAKEFILES := extension-ci-tools/makefiles/c_api_extensions

ifneq ($(wildcard $(CI_TOOLS_MAKEFILES)/base.Makefile),)
# The project tests its real CLI artifact, so upstream wheel-based skips do not
# apply. These overrides replace SQLLogicTest with the existing C/CLI suite.
override SKIP_TESTS := 0
include $(CI_TOOLS_MAKEFILES)/base.Makefile
include $(CI_TOOLS_MAKEFILES)/c_cpp.Makefile
override TEST_RUNNER_RELEASE = $(MAKE) test-prebuilt DUCKDB=$(CURDIR)/configure/cli/duckdb TEST_EXTENSION=build/release/$(EXTENSION).duckdb_extension
override TEST_RUNNER_DEBUG = $(MAKE) test-prebuilt DUCKDB=$(CURDIR)/configure/cli/duckdb TEST_EXTENSION=build/debug/$(EXTENSION).duckdb_extension

# Builds can reuse one workspace across source roots. Drop a CMake cache only
# when its recorded source path belongs to the other host.
.PHONY: clean_foreign_cmake_release clean_foreign_cmake_debug
clean_foreign_cmake_release:
	@if test -f cmake_build/release/CMakeCache.txt && \
	   ! grep -Fqx 'CMAKE_HOME_DIRECTORY:INTERNAL=$(CURDIR)' cmake_build/release/CMakeCache.txt; then \
		rm -rf cmake_build/release; \
	fi
clean_foreign_cmake_debug:
	@if test -f cmake_build/debug/CMakeCache.txt && \
	   ! grep -Fqx 'CMAKE_HOME_DIRECTORY:INTERNAL=$(CURDIR)' cmake_build/debug/CMakeCache.txt; then \
		rm -rf cmake_build/debug; \
	fi
build_extension_library_release: clean_foreign_cmake_release
build_extension_library_debug: clean_foreign_cmake_debug

.PHONY: configure configure_cli distribution-directory release debug test_release test_debug
distribution-directory:
	@mkdir -p configure
platform configure/extension_version.txt: | distribution-directory
configure: venv platform extension_version configure_cli
configure_cli: | distribution-directory
	sh scripts/install-duckdb-cli.sh $(if $(DUCKDB_PLATFORM),$(DUCKDB_PLATFORM),$(PLATFORM))
# The reusable Linux workflow uses a nop configure inside its container.
# The CLI remains a required, digest-verified host for the native test runner.
configure_ci: configure_cli
# Distribution builds prepare the native test assets. Test steps consume those
# assets and the packaged binary without invoking a compiler or CMake.
release: build_extension_with_metadata_release native-test-artifacts
debug: build_extension_with_metadata_debug native-test-artifacts
test_release: test_extension_release
test_debug: test_extension_debug
else
configure release debug test_release test_debug:
	@echo 'Run git submodule update --init extension-ci-tools for distribution targets.' >&2
	@exit 1
endif

site: readme

clean:
	rm -rf build
