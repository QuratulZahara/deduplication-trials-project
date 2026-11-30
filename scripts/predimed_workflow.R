############################################################
# Script name: PREDIMED Special Deduplication Workflow
# Purpose: Special workflow for selected PREDIMED dataset versions
#          - Handles WOS multiple main files (main1, main2, main3)
#          - Processes each version separately
#          - Final cross-version deduplication
#          - Output: Final deduplicated dataset (.csv & .ris)
############################################################

# ----------------------------------------------------------
# 1. Setup Environment
# ----------------------------------------------------------

resolve_project_root <- function() {
  candidates <- character()

  file_arg <- grep("^--file=", commandArgs(trailingOnly = FALSE), value = TRUE)
  if (length(file_arg) > 0) {
    script_path <- sub("^--file=", "", file_arg[[1]])
    candidates <- c(candidates, dirname(dirname(script_path)))
  }

  source_files <- vapply(sys.frames(), function(frame) {
    if (is.null(frame$ofile)) "" else as.character(frame$ofile[[1]])
  }, character(1))
  source_files <- source_files[nzchar(source_files)]
  if (length(source_files) > 0) {
    candidates <- c(candidates, dirname(dirname(tail(source_files, 1))))
  }
  candidates <- c(candidates, getwd())

  for (candidate in unique(candidates)) {
    current <- normalizePath(candidate, winslash = "/", mustWork = FALSE)
    repeat {
      if (dir.exists(file.path(current, "scripts")) &&
          dir.exists(file.path(current, "data", "raw"))) {
        return(current)
      }
      parent <- dirname(current)
      if (identical(parent, current)) break
      current <- parent
    }
  }

  stop("Could not locate the project root. Run this script from within the project or by its file path.")
}

project_root <- resolve_project_root()

# Load required packages
required_pkgs <- c("synthesisr", "dplyr")
missing_pkgs <- required_pkgs[!required_pkgs %in% rownames(installed.packages())]
if (length(missing_pkgs) > 0) {
  stop(
    "Missing required R package(s): ", paste(missing_pkgs, collapse = ", "),
    ". Install them with install.packages(c(",
    paste(sprintf('"%s"', missing_pkgs), collapse = ", "), "))."
  )
}
library(synthesisr)
library(dplyr)

# Define RIS writer function globally
write_ris_rayyan <- function(df, filepath) {
  sanitize <- function(x) {
    x <- as.character(x)
    x[is.na(x)] <- ""
    x <- gsub("[\r\n]+", " ", x)
    trimws(x)
  }

  lines <- c()
  for (i in seq_len(nrow(df))) {
    row <- df[i, ]
    field <- function(name) {
      if (name %in% names(row)) sanitize(row[[name]]) else ""
    }
    lines <- c(lines, "TY  - JOUR")
    au <- field("author")
    if (nzchar(au)) {
      au_parts <- unlist(strsplit(au, ";\\s*"))
      au_parts <- trimws(au_parts[au_parts != ""])
      if (length(au_parts) > 0) {
        lines <- c(lines, paste0("AU  - ", au_parts))
      }
    }
    ti <- field("title")
    if (nzchar(ti)) lines <- c(lines, paste0("TI  - ", ti))
    jo <- field("publication.title")
    if (nzchar(jo)) lines <- c(lines, paste0("JO  - ", jo))
    py <- field("publication.year")
    if (nzchar(py)) lines <- c(lines, paste0("PY  - ", py))
    vl <- field("volume")
    if (nzchar(vl)) lines <- c(lines, paste0("VL  - ", vl))
    is <- field("issue")
    if (nzchar(is)) lines <- c(lines, paste0("IS  - ", is))
    pg <- field("pages")
    if (nzchar(pg)) lines <- c(lines, paste0("SP  - ", pg))
    ab <- field("abstract.note")
    if (nzchar(ab)) lines <- c(lines, paste0("AB  - ", ab))
    doi <- field("doi")
    if (nzchar(doi)) lines <- c(lines, paste0("DO  - ", doi))
    ur <- field("url")
    if (nzchar(ur)) lines <- c(lines, paste0("UR  - ", ur))
    lines <- c(lines, "ER  - ", "")
  }
  writeLines(lines, filepath, useBytes=TRUE)
}

# ----------------------------------------------------------
# 2. Define PREDIMED Trial Versions and Search Engines
# ----------------------------------------------------------

# Set PREDIMED_VERSIONS to a comma-separated list to process selected versions.
predimed_versions <- trimws(strsplit(
  Sys.getenv("PREDIMED_VERSIONS", "PREDIMED_2013,PREDIMED_2018"),
  ",",
  fixed = TRUE
)[[1]])
if (length(predimed_versions) < 2 ||
    any(!grepl("^[[:alnum:]_.-]+$", predimed_versions)) ||
    anyDuplicated(predimed_versions)) {
  stop("PREDIMED_VERSIONS must contain at least two valid folder names separated by commas.")
}
missing_versions <- predimed_versions[
  !dir.exists(file.path(project_root, "data", "raw", predimed_versions))
]
if (length(missing_versions) > 0) {
  stop("Missing input folder(s): ", paste(missing_versions, collapse = ", "))
}

title_threshold <- as.numeric(Sys.getenv("TITLE_THRESHOLD", "5"))
if (length(title_threshold) != 1 || is.na(title_threshold) || title_threshold < 0) {
  stop("TITLE_THRESHOLD must be a non-negative number.")
}

# Define search engines with special handling for WOS multiple files
search_engines <- list(
  pubmed = list(
    files = c("pubmed_main.csv", "pubmed_protocol.csv"),
    name = "PubMed"
  ),
  wos = list(
    files = c("wos_main1.csv", "wos_main2.csv", "wos_main3.csv", "wos_protocol.csv"),
    name = "Web of Science"
  ),
  openalex = list(
    files = c("openalex_main.csv", "openalex_protocol.csv"),
    name = "OpenAlex"
  )
)

# ----------------------------------------------------------
# 3. Function to Process Single PREDIMED Version
# ----------------------------------------------------------

process_predimed_version <- function(version_name) {
  cat(paste0("\n", strrep("=", 70), "\n"))
  cat("PROCESSING PREDIMED VERSION:", version_name, "\n")
  cat(paste0(strrep("=", 70), "\n\n"))

  # Store deduplicated datasets from each search engine
  phase1_results <- list()
  phase1_stats <- list()

  # Phase 1: Within-Engine Deduplication
  cat("PHASE 1: WITHIN-ENGINE DEDUPLICATION\n")
  cat(paste0(strrep("-", 50), "\n\n"))

  for (engine in names(search_engines)) {
    cat("\n--- Processing", search_engines[[engine]]$name, "---\n")

    # Get expected files for this engine
    expected_files <- search_engines[[engine]]$files
    existing_files <- c()

    # Check for presence of each file
    for (file in expected_files) {
      file_path <- file.path(project_root, "data", "raw", version_name, file)
      if (file.exists(file_path)) {
        existing_files <- c(existing_files, file_path)
      } else {
        cat("Warning: missing", file_path, "\n")
      }
    }

    if (length(existing_files) == 0) {
      cat("No files found for", search_engines[[engine]]$name, "; skipping engine.\n")
      next
    }

    # Read available files
    data_list <- lapply(existing_files, function(f) {
      df <- read.csv(f, stringsAsFactors = FALSE, colClasses = "character")
      df
    })

    # Combine datasets and normalize column names to lowercase
    combined_data <- dplyr::bind_rows(data_list)
    names(combined_data) <- tolower(names(combined_data))
    cat("Combined:", nrow(combined_data), "references\n")

    # First deduplication pass: Exact DOI matching
    cat("  → Running exact DOI deduplication...\n")
    deduplicated_doi <- synthesisr::deduplicate(
      combined_data,
      match_by = "doi",
      method = "exact"
    )
    cat("  → After DOI deduplication:", nrow(deduplicated_doi), "references\n")

    # Second deduplication pass: String similarity on titles
    cat("  → Running string similarity deduplication on titles...\n")
    duplicates_string <- find_duplicates(
      deduplicated_doi$title,
      method = "string_osa",
      to_lower = TRUE,
      rm_punctuation = TRUE,
      threshold = title_threshold
    )

    # Extract unique references
    deduplicated_final <- extract_unique_references(
      deduplicated_doi,
      duplicates_string
    )

    # Clean titles by removing curly braces
    deduplicated_final$title <- gsub("[{}]", "", deduplicated_final$title)

    cat("  → Final unique references:", nrow(deduplicated_final), "\n")

    # Track statistics for summary
    phase1_stats[[engine]] <- list(
      engine_name = search_engines[[engine]]$name,
      input_count = nrow(combined_data),
      after_doi_dedup = nrow(deduplicated_doi),
      after_title_dedup = nrow(deduplicated_final),
      duplicates_removed = nrow(combined_data) - nrow(deduplicated_final)
    )

    # Store result
    phase1_results[[engine]] <- deduplicated_final

    # Save intermediate result
    output_dir <- file.path(project_root, "outputs", version_name)
    if (!dir.exists(output_dir)) dir.create(output_dir, recursive = TRUE)

    write.csv(
      deduplicated_final,
      file.path(output_dir, paste0("Phase1_", engine, "_deduplicated.csv")),
      row.names = FALSE
    )
    cat("  → Saved to: outputs/", version_name, "/Phase1_", engine, "_deduplicated.csv\n")
  }

  cat("\nPHASE 1 COMPLETE for", version_name, "\n")

  # Phase 2: Cross-Engine Deduplication for this version
  cat("\nPHASE 2: CROSS-ENGINE DEDUPLICATION for", version_name, "\n")
  cat(paste0(strrep("-", 50), "\n"))

  # Combine all Phase 1 results
  cat("Combining Phase 1 results from all search engines...\n")
  if (length(phase1_results) == 0) {
    stop("No readable input files were found for ", version_name, ".")
  }
  all_data <- dplyr::bind_rows(phase1_results)
  if (nrow(all_data) == 0) {
    stop("No records were available for deduplication in ", version_name, ".")
  }
  phase2_input <- nrow(all_data)
  cat("Combined dataset size:", phase2_input, "references\n\n")

  # First deduplication pass: Exact DOI matching
  cat("→ Running exact DOI deduplication...\n")
  phase2_doi <- synthesisr::deduplicate(
    all_data,
    match_by = "doi",
    method = "exact"
  )
  phase2_after_doi <- nrow(phase2_doi)
  cat("→ After DOI deduplication:", phase2_after_doi, "references\n")

  # Second deduplication pass: String similarity on titles
  cat("→ Running string similarity deduplication on titles...\n")
  duplicates_phase2 <- find_duplicates(
    phase2_doi$title,
    method = "string_osa",
    to_lower = TRUE,
    rm_punctuation = TRUE,
    threshold = title_threshold
  )

  # Extract unique references
  final_deduplicated <- extract_unique_references(
    phase2_doi,
    duplicates_phase2
  )

  # Clean titles by removing curly braces
  final_deduplicated$title <- gsub("[{}]", "", final_deduplicated$title)

  phase2_final <- nrow(final_deduplicated)
  cat("→ Final unique references:", phase2_final, "\n")

  # Save Final Results for this version
  output_dir <- file.path(project_root, "outputs", version_name)
  if (!dir.exists(output_dir)) dir.create(output_dir, recursive = TRUE)

  # Save as CSV
  csv_file <- file.path(output_dir, "FINAL_deduplicated_trials.csv")
  write.csv(final_deduplicated, csv_file, row.names = FALSE)
  cat("✓ CSV file saved:", csv_file, "\n")

  # Save as RIS (Rayyan-compatible manual writer)
  ris_file <- file.path(output_dir, "FINAL_deduplicated_trials.ris")
  write_ris_rayyan(final_deduplicated, ris_file)

  cat("✓ RIS file saved:", ris_file, "\n")

  # Generate Summary Report for this version
  summary_file <- file.path(output_dir, "SUMMARY.md")

  # Build summary content
  summary_content <- c(
    paste0("# Deduplication Summary - ", version_name),
    "",
    paste0("**Generated:** ", Sys.Date()),
    "**Workflow:** PREDIMED Special Deduplication (Multi-File WOS)",
    "",
    "---",
    "",
    "## Phase 1: Within-Engine Deduplication",
    "",
    "| Search Engine | Input Refs | After DOI | After Title | Duplicates Removed |",
    "|---|---|---|---|---|"
  )

  # Add Phase 1 stats
  for (engine in names(phase1_stats)) {
    stat <- phase1_stats[[engine]]
    line <- paste0("| ", stat$engine_name, " | ", stat$input_count, " | ",
                   stat$after_doi_dedup, " | ", stat$after_title_dedup, " | ",
                   stat$duplicates_removed, " |")
    summary_content <- c(summary_content, line)
  }

  # Calculate Phase 1 totals
  phase1_input_total <- sum(sapply(phase1_stats, function(x) x$input_count))
  phase1_after_doi_total <- sum(sapply(phase1_stats, function(x) x$after_doi_dedup))
  phase1_after_title_total <- sum(sapply(phase1_stats, function(x) x$after_title_dedup))
  phase1_dup_total <- sum(sapply(phase1_stats, function(x) x$duplicates_removed))

  summary_content <- c(
    summary_content,
    paste0("| **TOTAL (Phase 1)** | **", phase1_input_total, "** | **",
           phase1_after_doi_total, "** | **", phase1_after_title_total, "** | **",
           phase1_dup_total, "** |"),
    "",
    "---",
    "",
    "## Phase 2: Cross-Engine Deduplication",
    "",
    "| Stage | References |",
    "|---|---|",
    paste0("| Combined Phase 1 Results | ", phase2_input, " |"),
    paste0("| After DOI Deduplication | ", phase2_after_doi, " |"),
    paste0("| After Title Deduplication (FINAL) | ", phase2_final, " |"),
    paste0("| **Duplicates Removed** | **", (phase2_input - phase2_final), "** |"),
    "",
    "---",
    "",
    "## Overall Summary for ", version_name,
    "",
    paste0("- **Initial Combined References:** ", phase1_input_total),
    paste0("- **Final Unique References:** ", phase2_final),
    paste0("- **Total Duplicates Identified:** ", (phase1_input_total - phase2_final)),
    paste0("- **Deduplication Efficiency:** ",
           round(100 * (phase1_input_total - phase2_final) / phase1_input_total, 1), "%"),
    "",
    "---",
    "",
    "## Output Files",
    "",
    "- `FINAL_deduplicated_trials.csv` - All ", phase2_final, " unique references",
    "- `FINAL_deduplicated_trials.ris` - RIS format (Rayyan-compatible)",
    "- `Phase1_*.csv` - Intermediate Phase 1 results per engine"
  )

  # Write summary file
  writeLines(summary_content, summary_file)
  cat("✓ Summary report saved:", summary_file, "\n")

  cat("\n", version_name, "PROCESSING COMPLETE!\n")
  cat("Final dataset: ", phase2_final, " unique references\n")

  # Return the final deduplicated dataset for cross-version processing
  return(final_deduplicated)
}

# ----------------------------------------------------------
# 4. Process Each PREDIMED Version
# ----------------------------------------------------------

version_results <- list()

for (version in predimed_versions) {
  version_results[[version]] <- process_predimed_version(version)
}

# ----------------------------------------------------------
# 5. Final Cross-Version Deduplication
# ----------------------------------------------------------

cat(paste0("\n", strrep("=", 80), "\n"))
cat("PHASE 3: CROSS-VERSION DEDUPLICATION\n")
cat(paste0(strrep("=", 80), "\n\n"))

# Combine final results from both versions
cat("Combining final deduplicated results from", paste(predimed_versions, collapse = " and "), "...\n")
all_versions_data <- dplyr::bind_rows(version_results)
if (nrow(all_versions_data) == 0) {
  stop("No records were available for cross-version deduplication.")
}
phase3_input <- nrow(all_versions_data)
cat("Combined dataset size:", phase3_input, "references\n\n")

# First deduplication pass: Exact DOI matching
cat("→ Running exact DOI deduplication across versions...\n")
phase3_doi <- synthesisr::deduplicate(
  all_versions_data,
  match_by = "doi",
  method = "exact"
)
phase3_after_doi <- nrow(phase3_doi)
cat("→ After DOI deduplication:", phase3_after_doi, "references\n")

# Second deduplication pass: String similarity on titles
cat("→ Running string similarity deduplication on titles...\n")
duplicates_phase3 <- find_duplicates(
  phase3_doi$title,
  method = "string_osa",
  to_lower = TRUE,
  rm_punctuation = TRUE,
  threshold = title_threshold
)

# Extract unique references
final_combined_deduplicated <- extract_unique_references(
  phase3_doi,
  duplicates_phase3
)

# Clean titles by removing curly braces
final_combined_deduplicated$title <- gsub("[{}]", "", final_combined_deduplicated$title)

phase3_final <- nrow(final_combined_deduplicated)
cat("→ Final unique references across PREDIMED versions:", phase3_final, "\n")

# ----------------------------------------------------------
# 6. Save Final Combined Results
# ----------------------------------------------------------

cat("\nSAVING FINAL COMBINED PREDIMED RESULTS\n")
cat(paste0(strrep("=", 50), "\n\n"))

output_dir <- file.path(project_root, "outputs", "PREDIMED")
if (!dir.exists(output_dir)) dir.create(output_dir, recursive = TRUE)

# Save as CSV
csv_file <- file.path(output_dir, "FINAL_combined_deduplicated_predimed.csv")
write.csv(final_combined_deduplicated, csv_file, row.names = FALSE)
cat("✓ Combined CSV file saved:", csv_file, "\n")

# Save as RIS
ris_file <- file.path(output_dir, "FINAL_combined_deduplicated_predimed.ris")
write_ris_rayyan(final_combined_deduplicated, ris_file)
cat("✓ Combined RIS file saved:", ris_file, "\n")

# Generate Final Summary Report
summary_file <- file.path(output_dir, "SUMMARY.md")

summary_content <- c(
  paste0("# PREDIMED Combined Deduplication Summary (", paste(names(version_results), collapse = " + "), ")"),
  "",
  paste0("**Generated:** ", Sys.Date()),
  "**Workflow:** PREDIMED Special Cross-Version Deduplication",
  "",
  "---",
  "",
  "## Individual Version Results",
  "",
  "| Version | Final References |",
  "|---|---|",
  paste0("| ", names(version_results), " | ", vapply(version_results, nrow, integer(1)), " |"),
  "",
  "---",
  "",
  "## Cross-Version Deduplication",
  "",
  "| Stage | References |",
  "|---|---|",
  paste0("| Combined Version Results | ", phase3_input, " |"),
  paste0("| After DOI Deduplication | ", phase3_after_doi, " |"),
  paste0("| After Title Deduplication (FINAL) | ", phase3_final, " |"),
  paste0("| **Duplicates Removed** | **", (phase3_input - phase3_final), "** |"),
  "",
  "---",
  "",
  "## Overall PREDIMED Summary",
  "",
  paste0("- **Combined References from Both Versions:** ", phase3_input),
  paste0("- **Final Unique References:** ", phase3_final),
  paste0("- **Total Duplicates Identified:** ", (phase3_input - phase3_final)),
  paste0("- **Deduplication Efficiency:** ",
         if (phase3_input > 0) paste0(round(100 * (phase3_input - phase3_final) / phase3_input, 1), "%") else "0%"),
  "",
  "---",
  "",
  "## Output Files",
  "",
  "- `FINAL_combined_deduplicated_predimed.csv` - All ", phase3_final, " unique references across versions",
  "- `FINAL_combined_deduplicated_predimed.ris` - RIS format (Rayyan-compatible)",
  "",
  "## Version-Specific Outputs",
  "",
  paste0("- `outputs/", names(version_results), "/` - Individual version results")
)

# Write summary file
writeLines(summary_content, summary_file)
cat("✓ Combined summary report saved:", summary_file, "\n")

cat("\nPREDIMED WORKFLOW COMPLETE!\n")
cat("Final combined dataset: ", phase3_final, " unique references\n")
cat(paste0(strrep("=", 80), "\n"))

# ----------------------------------------------------------
# END OF SCRIPT
# ----------------------------------------------------------