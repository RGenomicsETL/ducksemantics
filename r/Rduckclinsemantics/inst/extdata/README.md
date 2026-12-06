# Example resources

`source-releases.csv` declares the pinned Mondo source receipt.
`mondo-subset.obo` contains complete upstream term stanzas.
The import API verifies its bytes against the declared SHA-256 digest.

The `readme-*.csv` files are synthetic examples for the R-package walkthrough:

- `readme-hpo-*` provides one document and its exact phenotype observation.
- `readme-monarch-*` provides two miniature release snapshots and their facts.
  These rows demonstrate release selection, not biological associations.
- `readme-literature-*` provides two versions of one synthetic article.
  Its identifiers and text are not a publication evidence source.

Model weights are not included.
