# Reproduce the Mondo subset from the exact upstream release bytes.
source("r/Rduckclinsemantics/R/graph.R")
input <- "build/sources/mondo-v2026-10-06.obo"
upstream_sha256 <- "2631e8e165d41def1a46749adb1ce0a336c8aba7f6bc0978729592cee8fed60b"
stopifnot(identical(digest::digest(file = input, algo = "sha256"), upstream_sha256))
lines <- readLines(input, warn = FALSE, encoding = "UTF-8")
stanzas <- dcs_obo_term_stanzas(lines)
ids <- vapply(stanzas, dcs_obo_first, "", tag = "id")
replacements <- vapply(stanzas, dcs_obo_first, "", tag = "replaced_by")
obsolete <- which(startsWith(ids, "MONDO:") & !is.na(replacements) &
                    startsWith(replacements, "MONDO:"))[[1L]]
selected <- unique(c("MONDO:0007947", ids[[obsolete]], replacements[[obsolete]]))
keep <- stanzas[match(selected, ids)]
stopifnot(!anyNA(match(selected, ids)))
header <- lines[seq_len(which(lines == "[Term]")[[1L]] - 1L)]
# Keep only release-identifying header fields in the compact subset.
header <- header[grepl("^(format-version|data-version|ontology):", header)]
output <- "r/Rduckclinsemantics/inst/extdata/mondo-subset.obo"
writeLines(c(header, "", unlist(lapply(keep, function(x) c("[Term]", x, "")))),
           output, useBytes = TRUE)
release <- data.frame(
  provider_id = "Mondo",
  release_id = "v2026-10-06",
  available_at = "2026-10-06T19:55:40Z",
  receipt_id = "mondo-v2026-10-06-subset",
  source_id = "mondo.obo",
  source_uri = "https://github.com/monarch-initiative/mondo/releases/download/v2026-10-06/mondo.obo",
  sha256 = digest::digest(file = output, algo = "sha256"),
  upstream_sha256 = upstream_sha256,
  selection = paste(selected, collapse = ";"),
  stringsAsFactors = FALSE
)
write.csv(release, "r/Rduckclinsemantics/inst/extdata/source-releases.csv", row.names = FALSE)
cat("Mondo subset:", paste(selected, collapse = ", "), "\n")
