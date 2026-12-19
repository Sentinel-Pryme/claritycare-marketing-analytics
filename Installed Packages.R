# ClarityCare Telehealth (R Edition) — Package Installer & Environment Lock
# Installs missing CRAN Windows binaries cleanly without overwriting pre-installed user libs.

required_pkgs <- c(
  "data.table",
  "duckdb",
  "DBI",
  "arrow",
  "testthat",
  "shiny",
  "bslib",
  "plotly",
  "ggplot2",
  "dplyr",
  "tidyr",
  "DT",
  "nloptr",
  "scales",
  "jsonlite",
  "gt",
  "rmarkdown",
  "knitr",
  "Matrix",
  "quarto"
)

cran_repo <- "https://cloud.r-project.org"
pkg_type <- if (.Platform$OS.type == "windows") "win.binary" else getOption("pkgType")

installed <- rownames(installed.packages())
missing_pkgs <- setdiff(required_pkgs, installed)

if (length(missing_pkgs) > 0) {
  message("Installing missing packages (", pkg_type, "): ", paste(missing_pkgs, collapse = ", "))
  install.packages(missing_pkgs, repos = cran_repo, type = pkg_type)
} else {
  message("All required packages are already installed.")
}

load_ok <- vapply(required_pkgs, requireNamespace, logical(1), quietly = TRUE)
if (!all(load_ok)) {
  stop("Failed to load required packages: ", paste(names(load_ok)[!load_ok], collapse = ", "))
}
message("Verified ", length(required_pkgs), "/", length(required_pkgs), " packages load cleanly.")

# Optionally record renv.lock without mutating user .Rprofile
if (requireNamespace("renv", quietly = TRUE)) {
  tryCatch(
    {
      renv::snapshot(
        lockfile = "renv.lock",
        packages = required_pkgs,
        prompt = FALSE
      )
      message("Updated renv.lock cleanly.")
    },
    error = function(e) {
      message("renv snapshot skipped: ", conditionMessage(e))
    }
  )
}

