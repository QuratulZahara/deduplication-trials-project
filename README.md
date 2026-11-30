# Multi-Engine Trial Reference Deduplication Project

## Project Overview
This project implements a two-phase deduplication workflow for trial datasets from multiple search engines (PubMed, Web of Science, OpenAlex).

**Workflow:**
1. **Phase 1**: Deduplicate Main + Protocol datasets WITHIN each search engine (3 separate deduplication runs)
2. **Phase 2**: Deduplicate the 3 Phase 1 results together to get final unique dataset
3. **Output**: Final deduplicated dataset in both `.csv` and `.ris` formats

---

## File Structure

```
deduplication-trials-project/
├── data/
│   └── raw/
│       ├── Davis_2017/
│       │   ├── pubmed_main.csv
│       │   ├── pubmed_protocol.csv
│       │   ├── wos_main.csv
│       │   ├── wos_protocol.csv
│       │   ├── openalex_main.csv
│       │   └── openalex_protocol.csv
│       ├── Delgado-Lista_2016/
│       │   ├── pubmed_main.csv
│       │   ├── pubmed_protocol.csv
│       │   ├── wos_protocol.csv
│       │   ├── openalex_main.csv
│       │   └── openalex_protocol.csv
│       └── Sofi_Dinu_2018/
│           ├── pubmed_main.csv
│           ├── pubmed_protocol.csv
│           ├── wos_main.csv
│           ├── wos_protocol.csv
│           └── openalex_protocol.csv
├── outputs/
│   ├── Davis_2017/
│   │   ├── Phase1_pubmed_deduplicated.csv
│   │   ├── Phase1_wos_deduplicated.csv
│   │   ├── Phase1_openalex_deduplicated.csv
│   │   ├── FINAL_deduplicated_trials.csv
│   │   ├── FINAL_deduplicated_trials.ris
│   │   └── SUMMARY.md
│   ├── Delgado-Lista_2016/
│   │   └── ...
│   └── Sofi_Dinu_2018/
│       └── ...
├── scripts/
│   └── deduplication_workflow.R          ← Main R script
├── WORKFLOW_EXECUTION_LOG.md
├── SUMMARY.md
└── README.md
```

---

## Input File Requirements

### File Format
The general workflow accepts CSV and RIS files. The PREDIMED workflow accepts CSV files.

### Column Requirements
Each CSV file should contain the following columns (minimum required):
- `title` - Title of the reference (REQUIRED)
- `doi` - Digital Object Identifier (recommended)
- `author` - Author names
- `year` - Publication year
- `journal` - Journal name
- Other relevant bibliographic fields

### General workflow files
Create a folder for each dataset under `data/raw/` (for example, `data/raw/Davis_2017/`). Add files whose names include a search-engine name (`pubmed`, `wos`/`wow`, or `openalex`) and `main` or `protocol`. Missing engine files are allowed; at least one readable input file is required.

### PREDIMED workflow files
The PREDIMED workflow expects folders named `PREDIMED_2013` and `PREDIMED_2018` by default. In each folder, use these filenames where available:
- PubMed: `pubmed_main.csv`, `pubmed_protocol.csv`
- Web of Science: `wos_main1.csv`, `wos_main2.csv`, `wos_main3.csv`, `wos_protocol.csv`
- OpenAlex: `openalex_main.csv`, `openalex_protocol.csv`

Missing individual files are reported and skipped. Each selected version must contain at least one readable input file.

---

## Running the Script

### Prerequisites
- R installed and available as `Rscript` in your terminal (or through RStudio)
- General workflow packages: `dplyr`, `stringdist`
- PREDIMED workflow packages: `synthesisr`, `dplyr`

### Installation of Required Packages (if not installed)
```r
install.packages(c("dplyr", "stringdist", "synthesisr"))
```

### General workflow
Run from the project directory, providing the input folder name:

```powershell
Rscript scripts/deduplication_workflow.R --trial=Davis_2017
```

Alternatively, set `TRIAL_NAME` and run the script:

```powershell
$env:TRIAL_NAME = "Davis_2017"
Rscript scripts/deduplication_workflow.R
```

The script also works when sourced from RStudio after setting `TRIAL_NAME` in the R session. Set `TITLE_THRESHOLD` to change the title-distance cutoff (default: `5`). Paths are resolved from the script/project location, so no working-directory edit is needed.

### PREDIMED workflow
Run the dedicated workflow with the default 2013 and 2018 folders:

```powershell
Rscript scripts/predimed_workflow.R
```

Set `PREDIMED_VERSIONS` to a comma-separated list of at least two version folders to compare a different set. The same `TITLE_THRESHOLD` setting applies.

Both workflows write results beneath `outputs/`. The general workflow writes to `outputs/[TrialName]/`; the PREDIMED workflow writes per-version results and combined results to `outputs/PREDIMED/`.

> Note: If a trial is missing one of the engine files (for example `openalex_main.csv`), the script still runs. It will use the available files for that engine and continue deduplication across all valid Phase 1 results.
---

## Deduplication Process Details

### Phase 1: Within-Engine Deduplication (Per Search Engine)
- **Step 1**: Load Main and Protocol datasets
- **Step 2**: Combine both datasets
- **Step 3**: Exact DOI matching deduplication
- **Step 4**: String similarity matching (titles) with configurable threshold (default = 5)
- **Step 5**: Extract unique references
- **Step 6**: Save intermediate result

### Phase 2: Cross-Engine Deduplication
- **Step 1**: Load all 3 Phase 1 results
- **Step 2**: Combine all datasets
- **Step 3**: Exact DOI matching deduplication
- **Step 4**: String similarity matching (titles)
- **Step 5**: Extract unique references
- **Step 6**: Save final results (CSV & RIS)

### Deduplication Methods Used
1. **Exact DOI Matching**: Perfect matches on DOI field
2. **String Similarity (OSA)**: Optimal String Alignment distance
   - Ignores capitalization (`to_lower = TRUE`)
   - Ignores punctuation (`rm_punctuation = TRUE`)
   - Threshold = 5 (max allowable distance for match)

---

## Output Files

### Phase 1 Intermediate Files
- `outputs/[TrialName]/Phase1_pubmed_deduplicated.csv`
- `outputs/[TrialName]/Phase1_wos_deduplicated.csv`
- `outputs/[TrialName]/Phase1_openalex_deduplicated.csv`

### Final Output Files
- **`FINAL_deduplicated_trials.csv`** - Final dataset in CSV format
- **`FINAL_deduplicated_trials.ris`** - Final dataset in RIS format (compatible with Rayyan, Zotero, etc.)

---

## GitHub / Zenodo

The public source repository is [QuratulZahara/deduplication-trials-project](https://github.com/QuratulZahara/deduplication-trials-project). Versioned releases are archived on Zenodo; the current concept DOI is [10.5281/zenodo.24686739](https://doi.org/10.5281/zenodo.24686739). The first archived release is [V1.0.0](https://doi.org/10.5281/zenodo.24686740).

For a future publication, commit and push the source changes, create a new GitHub release with a new version tag, and confirm the Zenodo GitHub integration archives that release. Cite the version-specific Zenodo DOI for reproducibility. Raw input data and generated outputs are excluded from the software release; publish them separately only when licensing and privacy allow.

## License

The source code and project documentation in this repository are licensed under the [MIT License](./LICENSE). This license does not grant rights to raw input datasets or generated outputs; check their respective sources and terms before reusing or redistributing them. Existing Zenodo records retain the license stated in each record; a new release is needed for Zenodo to archive this MIT license.

---

## Manual Review (Optional)

Review the generated CSV and RIS files before using them. Title similarity is a candidate-matching step, and the general workflow also requires matching author/year or journal/year metadata before removing a title match. Adjust `TITLE_THRESHOLD` if a stricter or looser title-distance cutoff is appropriate.

---

## Next Steps

1. **Place input files** in a dataset folder under `data/raw/`
2. **Run the appropriate workflow** from the project directory
3. **Check the outputs** in the `outputs/` folder
4. **Import the final .ris file** into Rayyan (https://new.rayyan.ai/) if needed

---

## Troubleshooting

### "Input directory does not exist" error
- Check that the selected dataset folder exists under `data/raw/`
- Pass its exact folder name with `--trial=NAME` or set `TRIAL_NAME`

### "Could not locate the project root" error
- Run the script from inside the project directory, or invoke it using its full file path

### Missing columns error
- Ensure your CSV files contain at least `title` column
- Check for proper CSV formatting

### Package not found error
- Install missing packages: `install.packages("package_name")`

---

## Questions or Modifications?
If you need to adjust deduplication parameters (e.g., string similarity threshold), edit the script values:
- Set `TITLE_THRESHOLD` in the environment (lower = stricter; default = `5`)
- `match_by = "doi"` (change matching field)
- `method = "string_osa"` (different string distance algorithms available)
