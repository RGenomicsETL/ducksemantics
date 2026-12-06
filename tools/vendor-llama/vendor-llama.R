#!/usr/bin/env Rscript
# Regenerate third_party/llama.cpp from one pinned ggml-org/llama.cpp commit.
#
# The vendored tree is a selection of upstream files, byte for byte: ggml with
# the CPU, BLAS, CUDA, Vulkan and Metal backends, the llama core library, the
# multimodal library, the Jinja chat-template engine, and the header-only
# third-party code those need. The server, the command-line tools and the rest
# of common/ stay out.
#
# The archive transport is not the pin: GitHub may recompress archives, so the
# recipe hashes the selected extracted files together with their paths.
#
# Usage (from anywhere):
#   Rscript tools/vendor-llama/vendor-llama.R download
#   Rscript tools/vendor-llama/vendor-llama.R vendor
#   Rscript tools/vendor-llama/vendor-llama.R check

args <- commandArgs(trailingOnly = TRUE)
mode <- if (length(args) > 0L) args[[1L]] else "check"
if (!mode %in% c("download", "vendor", "check")) {
  stop("unknown mode: ", mode, ". Use download, vendor, or check")
}

llama_commit <- "7258196bf3df9cd7d78e8a00111f5412cf8c55da"
llama_url <- sprintf(
  "https://github.com/ggml-org/llama.cpp/archive/%s.tar.gz", llama_commit
)
source_tree_sha <- "dc7c83a8a66cba7025fa06f5698196096ddac0704251d5fc7d6bbb36f4cd44bc"

script <- sub("^--file=", "", grep("^--file=", commandArgs(), value = TRUE))
if (length(script) != 1L) {
  stop("can't determine script directory: call this with Rscript")
}
here <- normalizePath(dirname(script))
repo <- normalizePath(file.path(here, "..", ".."))
destination <- file.path(repo, "third_party", "llama.cpp")
cache <- file.path(here, "cache")
archive <- file.path(cache, sprintf("llama.cpp-%s.tar.gz", llama_commit))

whole_directories <- c(
  "cmake", "licenses", "include", "src",
  "ggml/cmake", "ggml/include",
  "ggml/src/ggml-cpu", "ggml/src/ggml-blas", "ggml/src/ggml-cuda",
  "ggml/src/ggml-vulkan", "ggml/src/ggml-metal",
  "tools/mtmd/models",
  "common/jinja",
  "vendor/hash", "vendor/miniaudio", "vendor/nlohmann", "vendor/sheredom",
  "vendor/stb"
)
single_files <- c(
  "CMakeLists.txt", "LICENSE", "ggml/CMakeLists.txt", "vendor/CMakeLists.txt",
  "tools/mtmd/CMakeLists.txt",
  "tools/mtmd/debug/mtmd-debug.h", "tools/mtmd/debug/mtmd-debug.cpp",
  "common/json.h", "common/json.cpp", "common/unicode.h", "common/unicode.cpp"
)
# Directories taken without their subdirectories.
flat_directories <- c("ggml/src", "tools/mtmd")
flat_pattern <- "\\.(c|cpp|h|hpp|in|txt)$"

selected_files <- function(root) {
  whole <- unlist(lapply(whole_directories, function(directory) {
    file.path(directory, list.files(
      file.path(root, directory), recursive = TRUE, all.files = TRUE
    ))
  }))
  flat <- unlist(lapply(flat_directories, function(directory) {
    found <- list.files(file.path(root, directory), pattern = flat_pattern)
    found <- found[!dir.exists(file.path(root, directory, found))]
    file.path(directory, found)
  }))
  selected <- sort(unique(c(whole, flat, single_files)), method = "radix")
  missing <- selected[!file.exists(file.path(root, selected))]
  if (length(missing) > 0L) {
    stop("pinned llama.cpp source is missing: ", missing[[1L]])
  }
  selected
}

tree_sha256 <- function(root, files) {
  record <- tempfile("llama-tree-")
  on.exit(unlink(record), add = TRUE)
  hashes <- unname(tools::sha256sum(file.path(root, files)))
  writeLines(sprintf("%s  %s", hashes, files), record, useBytes = TRUE)
  unname(tools::sha256sum(record))
}

if (!file.exists(archive)) {
  dir.create(cache, showWarnings = FALSE, recursive = TRUE)
  download.file(llama_url, archive, quiet = TRUE, mode = "wb")
}
if (mode == "download") {
  cat("cached ", archive, "\n", sep = "")
  quit(status = 0L)
}

work <- tempfile("llama-vendor-")
dir.create(work)
on.exit(unlink(work, recursive = TRUE), add = TRUE)
utils::untar(archive, exdir = work)
upstream <- file.path(work, sprintf("llama.cpp-%s", llama_commit))
files <- selected_files(upstream)
got <- tree_sha256(upstream, files)
if (!identical(got, source_tree_sha)) {
  stop(
    "selected llama.cpp source tree sha256 mismatch\n",
    "  expected ", source_tree_sha, "\n",
    "  got      ", got
  )
}

if (mode == "check") {
  present <- sort(
    list.files(destination, recursive = TRUE, all.files = TRUE),
    method = "radix"
  )
  if (!identical(present, files)) {
    extra <- setdiff(present, files)
    absent <- setdiff(files, present)
    stop(
      "third_party/llama.cpp does not hold the pinned file set: ",
      length(absent), " missing, ", length(extra), " unexpected (",
      paste(utils::head(c(absent, extra), 3L), collapse = ", "), ")"
    )
  }
  if (!identical(tree_sha256(destination, files), source_tree_sha)) {
    stop("third_party/llama.cpp differs from the pinned source; run vendor")
  }
  cat("third_party/llama.cpp matches ", llama_commit, " (", length(files),
      " files)\n", sep = "")
  quit(status = 0L)
}

unlink(destination, recursive = TRUE)
for (directory in unique(dirname(file.path(destination, files)))) {
  dir.create(directory, showWarnings = FALSE, recursive = TRUE)
}
copied <- file.copy(
  file.path(upstream, files), file.path(destination, files),
  copy.mode = FALSE
)
if (!all(copied)) {
  stop("could not copy ", files[which(!copied)[[1L]]])
}
cat("vendored ", length(files), " files from ", llama_commit, "\n", sep = "")
