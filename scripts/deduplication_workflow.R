############################################################
#+
#+ Deduplication workflow (refactored)
#+
#+ Purpose:
#+ - Phase 1: Deduplicate within each search-engine export
#+ - Phase 2: Cross-engine deduplication of Phase 1 outputs
#+
#+ Usage:
#+ - Set TRIAL_NAME or pass `--trial=NAME` for a folder under `data/raw/`
#+ - Run from any working directory: `Rscript /path/to/scripts/deduplication_workflow.R`
#+
############################################################

# -----------------------------
# 1. Setup
# -----------------------------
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

required_pkgs <- c("dplyr", "stringdist")
missing_pkgs <- required_pkgs[!required_pkgs %in% rownames(installed.packages())]
if (length(missing_pkgs) > 0) {
  stop(
    "Missing required R package(s): ", paste(missing_pkgs, collapse = ", "),
    ". Install them with install.packages(c(",
    paste(sprintf('"%s"', missing_pkgs), collapse = ", "), "))."
  )
}

library(dplyr)
library(stringdist)


# -----------------------------
# 2. Configuration
# -----------------------------
args <- commandArgs(trailingOnly = TRUE)
trial_arg <- grep("^--trial=", args, value = TRUE)
trial_name <- if (length(trial_arg) > 0) {
  sub("^--trial=", "", trial_arg[[1]])
} else {
  Sys.getenv("TRIAL_NAME", "")
}
if (!nzchar(trial_name)) {
  stop("Specify a dataset folder with --trial=NAME or the TRIAL_NAME environment variable.")
}
if (!grepl("^[[:alnum:]_.-]+$", trial_name)) {
  stop("The trial name must contain only letters, numbers, dots, underscores, and hyphens.")
}
trial_dir <- file.path(project_root, "data", "raw", trial_name)
if (!dir.exists(trial_dir)) {
  stop("Input directory does not exist: ", trial_dir)
}

# Engines to look for. File discovery is flexible (matches filenames containing engine key)
search_engines <- list(
  pubmed = list(name = "PubMed", aliases = c("pubmed")),
  wos = list(name = "Web of Science", aliases = c("wos", "wow")),
  openalex = list(name = "OpenAlex", aliases = c("openalex"))
)

# Set TITLE_THRESHOLD to change the title distance cutoff (default: 5).
title_threshold <- as.numeric(Sys.getenv("TITLE_THRESHOLD", "5"))
if (length(title_threshold) != 1 || is.na(title_threshold) || title_threshold < 0) {
  stop("TITLE_THRESHOLD must be a non-negative number.")
}

# Create outputs directory once (used across phases)
outdir <- file.path(project_root, "outputs", trial_name)
if (!dir.exists(outdir)) dir.create(outdir, recursive = TRUE)


# -----------------------------
# 3. Helper functions
# -----------------------------

read_csv_or_ris <- function(path) {
  ext <- tolower(tools::file_ext(path))
  if (ext == "csv") {
    df <- tryCatch(read.csv(path, stringsAsFactors = FALSE, na.strings = c("", "NA")), error = function(e) NULL)
    if (!is.null(df)) {
      df[] <- lapply(df, function(col) {
        if (is.factor(col)) col <- as.character(col)
        if (is.integer(col) || is.numeric(col) || is.logical(col)) return(as.character(col))
        as.character(col)
      })
    }
    return(df)
  }
  if (ext == "ris") return(parse_ris_to_df(path))
  return(NULL)
}

parse_ris_to_df <- function(path) {
  # Lightweight RIS parser: returns data.frame with standard fields
  lines <- readLines(path, warn = FALSE)
  records <- list()
  cur <- list()
  tagval <- function(line) {
    m <- regexec('^([A-Za-z0-9]{2,})\\s*-\\s*(.*)$', line)
    parts <- regmatches(line, m)[[1]]
    if (length(parts) >= 3) {
      tag <- trimws(parts[2]); val <- trimws(parts[3])
    } else {
      tag <- NA; val <- trimws(line)
    }
    list(tag = tag, val = val)
  }
  for (ln in lines) {
    if (nchar(trimws(ln)) == 0) next
    kv <- tagval(ln); tag <- kv$tag; val <- kv$val
    if (!is.na(tag) && tag == "TY") cur <- list()
    if (!is.na(tag) && tag == "ER") { records[[length(records) + 1]] <- cur; cur <- list(); next }
    if (!is.na(tag)) {
      if (!is.null(cur[[tag]])) cur[[tag]] <- c(cur[[tag]], val) else cur[[tag]] <- val
    } else {
      if (length(cur) > 0) {
        lasttag <- tail(names(cur), 1)
        cur[[lasttag]] <- paste0(cur[[lasttag]], " ", val)
      }
    }
  }
  if (length(records) == 0) return(NULL)
  rows <- lapply(records, function(rec) {
    data.frame(
      title = if (!is.null(rec$TI)) paste(rec$TI, collapse = "; ") else NA_character_,
      author = if (!is.null(rec$AU)) paste(rec$AU, collapse = "; ") else NA_character_,
      publication.title = if (!is.null(rec$JO)) paste(rec$JO, collapse = "; ") else if (!is.null(rec$J1)) paste(rec$J1, collapse = "; ") else NA_character_,
      publication.year = if (!is.null(rec$PY)) rec$PY else if (!is.null(rec$Y1)) rec$Y1 else NA_character_,
      volume = if (!is.null(rec$VL)) rec$VL else NA_character_,
      issue = if (!is.null(rec$IS)) rec$IS else NA_character_,
      pages = if (!is.null(rec$SP)) rec$SP else NA_character_,
      abstract.note = if (!is.null(rec$AB)) paste(rec$AB, collapse = " ") else NA_character_,
      doi = if (!is.null(rec$DO)) rec$DO else NA_character_,
      url = if (!is.null(rec$UR)) rec$UR else NA_character_,
      stringsAsFactors = FALSE
    )
  })
  dplyr::bind_rows(rows)
}

normalize_title <- function(x) {
  x <- tolower(as.character(x)); x[is.na(x)] <- ""
  x <- gsub("[[:punct:]]+", " ", x); x <- gsub("\\s+", " ", x)
  trimws(x)
}

dedup_by_doi <- function(df) {
    if (!"doi" %in% names(df)) df$doi <- NA_character_
    has_doi <- !is.na(df$doi) & df$doi != ""
    if (!any(has_doi)) return(df)
    keep_idx <- !duplicated(tolower(df$doi[has_doi]))
    keep_rows <- rep(TRUE, nrow(df)); doi_rows <- which(has_doi)
    keep_rows[doi_rows[!keep_idx]] <- FALSE
    df[keep_rows, , drop = FALSE]
  }

  metadata_matches <- function(row1, row2) {
    doi1 <- if ("doi" %in% names(row1)) as.character(row1$doi) else ""
    doi2 <- if ("doi" %in% names(row2)) as.character(row2$doi) else ""
    doi1 <- ifelse(is.na(doi1), "", trimws(tolower(doi1)))
    doi2 <- ifelse(is.na(doi2), "", trimws(tolower(doi2)))
    if (nzchar(doi1) && nzchar(doi2) && doi1 == doi2) return(TRUE)

    same_author <- FALSE
    if ("author" %in% names(row1) && "author" %in% names(row2)) {
      a1 <- as.character(row1$author); a2 <- as.character(row2$author)
      a1 <- ifelse(is.na(a1), "", trimws(tolower(a1)))
      a2 <- ifelse(is.na(a2), "", trimws(tolower(a2)))
      same_author <- nzchar(a1) && nzchar(a2) && a1 == a2
    }

    same_journal <- FALSE
    if ("publication.title" %in% names(row1) && "publication.title" %in% names(row2)) {
      j1 <- as.character(row1$publication.title); j2 <- as.character(row2$publication.title)
      j1 <- ifelse(is.na(j1), "", trimws(tolower(j1)))
      j2 <- ifelse(is.na(j2), "", trimws(tolower(j2)))
      same_journal <- nzchar(j1) && nzchar(j2) && j1 == j2
    }

    same_year <- FALSE
    if ("publication.year" %in% names(row1) && "publication.year" %in% names(row2)) {
      y1 <- as.character(row1$publication.year); y2 <- as.character(row2$publication.year)
      y1 <- ifelse(is.na(y1), "", trimws(y1))
      y2 <- ifelse(is.na(y2), "", trimws(y2))
      same_year <- nzchar(y1) && nzchar(y2) && y1 == y2
    }

    if (same_author && same_year) return(TRUE)
    if (same_journal && same_year) return(TRUE)
    FALSE
  }

  dedup_by_title <- function(df, threshold = 5) {
    if (!"title" %in% names(df)) df$title <- NA_character_
    titles <- normalize_title(df$title)
    n <- length(titles); keep <- rep(TRUE, n)
    if (n > 1) {
      for (i in seq_len(n)) {
        if (!keep[i]) next
        for (j in seq_len(n)) {
          if (j <= i) next
          if (!keep[j]) next
          d <- stringdist::stringdist(titles[i], titles[j], method = "osa")
          if (d <= threshold && titles[i] != "") {
            if (metadata_matches(df[i, ], df[j, ])) {
              keep[j] <- FALSE
            }
          }
        }
      }
    }
    res <- df[keep, , drop = FALSE]
    res$title <- gsub("[{}]", "", res$title)
    res
  }

  write_ris_rayyan <- function(df, filepath) {
    sanitize <- function(x) { x <- as.character(x); x[is.na(x)] <- ""; x <- gsub("[\r\n]+", " ", x); trimws(x) }
    lines <- character()
    for (i in seq_len(nrow(df))) {
      row <- df[i, ]
      field <- function(name) {
        if (name %in% names(row)) sanitize(row[[name]]) else ""
      }
      lines <- c(lines, "TY  - JOUR")
      au <- field("author")
      if (nzchar(au)) {
        au_parts <- unlist(strsplit(au, ";\\s*")); au_parts <- trimws(au_parts[au_parts != ""])
        if (length(au_parts) > 0) lines <- c(lines, paste0("AU  - ", au_parts))
      }
      ti <- field("title"); if (nzchar(ti)) lines <- c(lines, paste0("TI  - ", ti))
      jo <- field("publication.title"); if (nzchar(jo)) lines <- c(lines, paste0("JO  - ", jo))
      py <- field("publication.year"); if (nzchar(py)) lines <- c(lines, paste0("PY  - ", py))
      vl <- field("volume"); if (nzchar(vl)) lines <- c(lines, paste0("VL  - ", vl))
      is <- field("issue"); if (nzchar(is)) lines <- c(lines, paste0("IS  - ", is))
      pg <- field("pages"); if (nzchar(pg)) lines <- c(lines, paste0("SP  - ", pg))
      ab <- field("abstract.note"); if (nzchar(ab)) lines <- c(lines, paste0("AB  - ", ab))
      doi <- field("doi"); if (nzchar(doi)) lines <- c(lines, paste0("DO  - ", doi))
      ur <- field("url"); if (nzchar(ur)) lines <- c(lines, paste0("UR  - ", ur))
      lines <- c(lines, "ER  - ", "")
    }
    writeLines(as.character(lines), filepath, useBytes = TRUE)
  }


  ## -----------------------------
  ## 4. Phase 1: per-engine processing
  ## -----------------------------
  cat(rep("=", 70), "\n")
  cat("PHASE 1: WITHIN-ENGINE DEDUPLICATION\n")
  cat(rep("=", 70), "\n\n")

  phase1_results <- list(); phase1_stats <- list()
  all_files <- list.files(trial_dir, recursive = TRUE, full.names = TRUE)

  for (engine in names(search_engines)) {
    engine_name <- search_engines[[engine]]$name
    cat("\n--- Processing", engine_name, "---\n")
    # Match files by engine aliases and require main/protocol in filename
    aliases <- search_engines[[engine]]$aliases
    alias_pattern <- paste0("(", paste(aliases, collapse = "|"), ")")
    engine_files <- all_files[grepl(alias_pattern, basename(all_files), ignore.case = TRUE)]
    engine_files <- engine_files[grepl("main|protocol|_main|_protocol", basename(engine_files), ignore.case = TRUE)]
    if (length(engine_files) == 0) { cat("No files found for", engine_name, "- skipping.\n"); next }

    data_list <- lapply(engine_files, read_csv_or_ris)
    data_list <- Filter(Negate(is.null), data_list)
    if (length(data_list) == 0) { cat("No readable files for", engine_name, "- skipping.\n"); next }

    combined <- dplyr::bind_rows(data_list); names(combined) <- tolower(names(combined))
    cat("Combined:", nrow(combined), "references\n")

    after_doi <- dedup_by_doi(combined)
    cat(" → After DOI deduplication:", nrow(after_doi), "references\n")

    after_title <- dedup_by_title(after_doi, threshold = title_threshold)
    cat(" → After title deduplication:", nrow(after_title), "references\n")

    phase1_stats[[engine]] <- list(
      engine_name = engine_name,
      input_count = nrow(combined),
      after_doi_dedup = nrow(after_doi),
      after_title_dedup = nrow(after_title),
      duplicates_removed = nrow(combined) - nrow(after_title)
    )

    phase1_results[[engine]] <- after_title

    # write intermediate Phase 1 file (outdir created earlier)
    write.csv(after_title, file.path(outdir, paste0("Phase1_", engine, "_deduplicated.csv")), row.names = FALSE)
    cat(" → Saved Phase1 output for", engine_name, "to", file.path(outdir, paste0("Phase1_", engine, "_deduplicated.csv")), "\n")
  }

  if (length(phase1_results) == 0) {
    stop("No readable input files were found in: ", trial_dir)
  }

  cat("\nPHASE 1 COMPLETE\n")


  ## -----------------------------
  ## 5. Phase 2: cross-engine deduplication
  ## -----------------------------
  cat(rep("=", 70), "\n")
  cat("PHASE 2: CROSS-ENGINE DEDUPLICATION\n")
  cat(rep("=", 70), "\n\n")

  all_data <- dplyr::bind_rows(phase1_results)
  if (nrow(all_data) == 0) {
    cat("No data to process in Phase 2.\n")
    final_deduplicated <- all_data; phase2_input <- 0; phase2_after_doi <- 0; phase2_final <- 0
  } else {
    phase2_input <- nrow(all_data); cat("Combined Phase1 size:", phase2_input, "references\n")
    p2_doi <- dedup_by_doi(all_data); phase2_after_doi <- nrow(p2_doi); cat(" → After DOI:", phase2_after_doi, "\n")
    final_deduplicated <- dedup_by_title(p2_doi, threshold = title_threshold); phase2_final <- nrow(final_deduplicated); cat(" → Final unique:", phase2_final, "\n")
  }


  ## -----------------------------
  ## 6. Save outputs and summary
  ## -----------------------------
  outdir <- file.path(project_root, "outputs", trial_name); if (!dir.exists(outdir)) dir.create(outdir, recursive = TRUE)

  csv_file <- file.path(outdir, "FINAL_deduplicated_trials.csv")
  write.csv(final_deduplicated, csv_file, row.names = FALSE)
  cat("CSV saved:", csv_file, "\n")

  ris_file <- file.path(outdir, "FINAL_deduplicated_trials.ris")
  write_ris_rayyan(final_deduplicated, ris_file)
  cat("RIS saved:", ris_file, "\n")

  # Summary markdown
  summary_file <- file.path(outdir, "SUMMARY.md")
  if (length(phase1_stats) == 0) {
    phase1_input_total <- 0
    phase1_after_doi_total <- 0
    phase1_after_title_total <- 0
    phase1_dup_total <- 0
  } else {
    phase1_input_total <- sum(sapply(phase1_stats, function(x) as.numeric(x$input_count)))
    phase1_after_doi_total <- sum(sapply(phase1_stats, function(x) as.numeric(x$after_doi_dedup)))
    phase1_after_title_total <- sum(sapply(phase1_stats, function(x) as.numeric(x$after_title_dedup)))
    phase1_dup_total <- sum(sapply(phase1_stats, function(x) as.numeric(x$duplicates_removed)))
  }

  summary_content <- c(
    paste0("# Deduplication Summary - ", trial_name),
    "",
    paste0("**Generated:** ", Sys.Date()),
    "**Workflow:** Multi-Engine Trial Reference Deduplication",
    "",
    "---",
    "",
    "## Phase 1: Within-Engine Deduplication",
    "",
    "| Search Engine | Input Refs | After DOI | After Title | Duplicates Removed |",
    "|---|---|---|---|---|"
  )
  for (engine in names(phase1_stats)) {
    stat <- phase1_stats[[engine]]
    line <- paste0("| ", stat$engine_name, " | ", stat$input_count, " | ", stat$after_doi_dedup, " | ", stat$after_title_dedup, " | ", stat$duplicates_removed, " |")
    summary_content <- c(summary_content, line)
  }
  summary_content <- c(summary_content, paste0("| **TOTAL (Phase 1)** | **", phase1_input_total, "** | **", phase1_after_doi_total, "** | **", phase1_after_title_total, "** | **", phase1_dup_total, "** |"))

  summary_content <- c(summary_content,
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
    "## Overall Summary",
    "",
    paste0("- **Initial Combined References:** ", phase1_input_total),
    paste0("- **Final Unique References:** ", phase2_final),
    paste0("- **Total Duplicates Identified:** ", (phase1_input_total - phase2_final)),
    paste0("- **Deduplication Efficiency:** ", if (phase1_input_total > 0) paste0(round(100 * (phase1_input_total - phase2_final) / phase1_input_total, 1), "%") else "0%"),
    "",
    "---",
    "",
    "## Output Files",
    "",
    paste0("- FINAL_deduplicated_trials.csv - All ", phase2_final, " unique references"),
    "- FINAL_deduplicated_trials.ris - RIS format (Rayyan-compatible)",
    "- Phase1_*.csv - Intermediate Phase 1 results per engine"
  )

  writeLines(summary_content, summary_file)
  cat("Summary saved:", summary_file, "\n")

  cat(rep("=", 70), "\n")
  cat("DEDUPLICATION WORKFLOW COMPLETE!\n")
  cat("Final dataset size:", phase2_final, "unique references\n")
  cat(rep("=", 70), "\n")

  ## End
