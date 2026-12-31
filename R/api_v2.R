# Publicación de API v2 directamente desde los tabulados normalizados en R.
# La identidad estadística es independiente del Excel de origen.

.v2_regions <- c(nacional = "Nacional", arica_parinacota = "Arica y Parinacota",
  tarapaca = "Tarapacá", antofagasta = "Antofagasta", atacama = "Atacama",
  coquimbo = "Coquimbo", valparaiso = "Valparaíso",
  metropolitana = "Región Metropolitana", ohiggins = "O’Higgins", maule = "Maule",
  nuble = "Ñuble", biobio = "Biobío", araucania = "La Araucanía",
  los_rios = "Los Ríos", los_lagos = "Los Lagos", aysen = "Aysén",
  magallanes = "Magallanes")
.v2_sexes <- c(total = "ambos sexos", hombre = "hombres", mujer = "mujeres")
.v2_dims <- c("indicator", "region", "sex", "age_group", "branch", "education_level", "occupational_status", "occupation_group")
.v2_period <- "^[0-9]{4}-(0[1-9]|1[0-2])$"

v2_id <- function(x) {
  parts <- unlist(x[c("indicator", "region", "sex")], use.names = FALSE)
  if (length(parts) != 3L || anyNA(parts) ||
      any(!grepl("^[a-z0-9_]+$", parts)) ||
      !x$region %in% names(.v2_regions) || !x$sex %in% names(.v2_sexes)) {
    stop("Dimensiones canónicas inválidas.", call. = FALSE)
  }
  if (!is.null(x$age_group)) {
    age <- x$age_group
    if (grepl("^[0-9]+-[0-9]+$", age)) {
      parts <- c(parts, paste0("edad_", sub("-", "_", age, fixed = TRUE)))
    } else if (grepl("^[0-9]+[+]$", age)) {
      parts <- c(parts, paste0("edad_", sub("[+]$", "_mas", age)))
    } else stop("Tramo etario no reconocido: ", age, call. = FALSE)
  }
  if (!is.null(x$branch)) {
    if (!grepl("^[a-z0-9_]+$", x$branch)) stop("Rama inválida.", call. = FALSE)
    parts <- c(parts, paste0("rama_", x$branch))
  }
  if (!is.null(x$education_level)) {
    if (!x$education_level %in% c("0", "1", "2", "3", "4", "5", "6", "9"))
      stop("Nivel CINE inválido.", call. = FALSE)
    parts <- c(parts, paste0("cine_", x$education_level))
  }
  if (!is.null(x$occupational_status)) {
    if (!grepl("^[a-z0-9_]+$", x$occupational_status)) stop("CISO inválida.")
    parts <- c(parts, paste0("ciso_", x$occupational_status))
  }
  if (!is.null(x$occupation_group)) {
    if (!grepl("^[0-9]+$", x$occupation_group)) stop("CIUO inválido.")
    parts <- c(parts, paste0("ciuo_", x$occupation_group))
  }
  adjustment <- if (is.null(x$adjustment)) "original" else x$adjustment
  if (identical(adjustment, "sa")) {
    parts <- c(parts, "sa")
  } else if (!identical(adjustment, "original")) {
    stop("Ajuste estacional no reconocido.", call. = FALSE)
  }
  paste(parts, collapse = ".")
}

v2_label <- function(x, concept, branches, dimension_labels = list()) {
  details <- c(unname(.v2_regions[x$region]), unname(.v2_sexes[x$sex]))
  if (!is.null(x$age_group)) {
    age <- x$age_group
    details <- c(details, if (endsWith(age, "+")) {
      paste0(sub("[+]$", "", age), " años o más")
    } else paste0(sub("-", "–", age, fixed = TRUE), " años"))
  }
  if (!is.null(x$branch)) {
    branch <- branches[[x$branch]]
    if (is.null(branch)) stop("Rama sin etiqueta: ", x$branch, call. = FALSE)
    details <- c(details, branch)
  }
  for (dim in c("education_level", "occupational_status", "occupation_group")) {
    if (!is.null(x[[dim]])) {
      label <- dimension_labels[[dim]][[x[[dim]]]]
      if (is.null(label)) stop("Dimensión sin etiqueta: ", dim)
      details <- c(details, label)
    }
  }
  if (identical(x$adjustment, "sa")) details <- c(details, "desestacionalizada")
  paste0(concept$label, " — ", paste(details, collapse = ", "))
}

v2_concepts <- function(datasets, rules) {
  concepts <- list()
  for (entry in datasets) {
    specs <- if (is.null(entry$config$public_indicators)) {
      entry$config$indicators
    } else entry$config$public_indicators
    specs <- Filter(function(x) x$id %in% entry$data$indicator, specs)
    for (spec in specs) {
      next_spec <- ip_analisis_indicador(spec, entry$data, rules)
      old <- concepts[[spec$id]]
      if (is.null(old)) {
        concepts[[spec$id]] <- next_spec
        next
      }
      if (!identical(old$unit, next_spec$unit) ||
          !identical(old$analysis$measurement_type, next_spec$analysis$measurement_type)) {
        stop("Conceptos incompatibles: ", spec$id, call. = FALSE)
      }
      if (!is.null(old$definition) && !is.null(next_spec$definition) &&
          !identical(old$definition, next_spec$definition)) {
        stop("Definiciones incompatibles: ", spec$id, call. = FALSE)
      }
      if (is.null(old$definition)) old$definition <- next_spec$definition
      aliases <- unique(c(old$aliases, next_spec$aliases,
                          if (!identical(old$label, next_spec$label)) next_spec$label))
      if (length(aliases)) old$aliases <- aliases
      for (key in c("allowed", "warnings")) {
        old$analysis[[key]] <- unique(c(old$analysis[[key]], next_spec$analysis[[key]]))
      }
      concepts[[spec$id]] <- old
    }
  }
  # Mantener los campos multivaluados como arrays, incluso con una entrada.
  concepts <- lapply(concepts, function(x) {
    if (!is.null(x$aliases)) x$aliases <- as.list(x$aliases)
    x$analysis$allowed <- as.list(x$analysis$allowed)
    x$analysis$warnings <- as.list(x$analysis$warnings)
    x
  })
  concepts[sort(names(concepts), method = "radix")]
}

v2_json <- function(x, pretty = FALSE) {
  jsonlite::toJSON(x, auto_unbox = TRUE, digits = NA, na = "null",
                   null = "null", pretty = pretty)
}

v2_observations <- function(data) {
  data <- dplyr::arrange(data, .data$period)
  flags <- data$quality_code
  expected <- dplyr::case_when(
    is.na(data$value) ~ "sin_dato",
    is.na(flags) ~ "sin_advertencia",
    flags == "a" ~ "poco_fiable",
    flags == "b" ~ "no_fiable"
  )
  if (!nrow(data) || anyNA(data$period) ||
      any(!grepl(.v2_period, data$period)) || anyDuplicated(data$period) ||
      any(!is.na(data$value) & !is.finite(data$value)) ||
      any(!is.na(flags) & !flags %in% c("a", "b")) ||
      !identical(as.character(data$quality), expected)) {
    stop("Observaciones v2 inválidas.", call. = FALSE)
  }
  lapply(seq_len(nrow(data)), function(i) {
    obs <- list(period = data$period[[i]], value = data$value[[i]])
    if (!is.na(flags[[i]])) obs$flag <- flags[[i]]
    obs
  })
}

v2_write_history <- function(path, id, label, obs) {
  encoded <- as.character(v2_json(obs))
  rows <- substring(encoded, 2L, nchar(encoded) - 1L)
  rows <- gsub("},{", "},\n    {", rows, fixed = TRUE)
  writeLines(c("{",
    paste0('  "series_id": ', v2_json(id), ","),
    paste0('  "label": ', v2_json(label), ","),
    '  "observations": [',
    paste0("    ", rows),
    "  ]", "}"), path, useBytes = TRUE)
}

# Validador independiente del Excel, de la API v1 y del orden de escritura.
v2_read <- function(root = "api/v2") {
  list(catalog = jsonlite::fromJSON(file.path(root, "catalog.json"), simplifyVector = FALSE),
       sources = jsonlite::fromJSON(file.path(root, "sources.json"), simplifyVector = FALSE))
}

v2_validate <- function(root = "api/v2") {
  published <- v2_read(root)
  catalog <- published$catalog
  sources <- published$sources$sources
  ids <- vapply(catalog$series, function(x) x$series_id, character(1))
  paths <- vapply(catalog$series, function(x) x$path, character(1))
  source_ids <- vapply(sources, function(x) x$source_id, character(1))
  indicator_ids <- vapply(catalog$indicators, function(x) x$id, character(1))
  if (!identical(catalog$schema_version, 3L) ||
      !identical(published$sources$schema_version, 1L) ||
      !identical(catalog$series_count, length(ids)) ||
      !length(ids) || anyDuplicated(ids) || anyDuplicated(source_ids) ||
      anyDuplicated(indicator_ids) || anyDuplicated(paths) ||
      !identical(paths, paste0("series/", ids, ".json")) ||
      !setequal(paths, paste0("series/", list.files(file.path(root, "series"),
                                                    pattern = "\\.json$", recursive = TRUE)))) {
    stop("Inventario v2 inconsistente.", call. = FALSE)
  }
  total <- 0L
  for (meta in catalog$series) {
    id <- meta$series_id
    if (!identical(v2_id(meta), id) || !meta$indicator %in% indicator_ids ||
        !meta$origin$source_id %in% source_ids ||
        !all(c("sheet", "value_column", "flag_column") %in% names(meta$origin)) ||
        any(!nzchar(unlist(meta$origin[c("sheet", "value_column")]))) ||
        (!is.null(meta$origin$flag_column) && !nzchar(meta$origin$flag_column))) {
      stop("Metadata de serie inválida: ", id, call. = FALSE)
    }
    history <- jsonlite::fromJSON(file.path(root, meta$path), simplifyVector = FALSE)
    if (!setequal(names(history), c("series_id", "label", "observations")) ||
        !identical(history$series_id, id) || !identical(history$label, meta$label)) {
      stop("Cabecera v2 inválida: ", id, call. = FALSE)
    }
    observations <- history$observations
    if (!length(observations)) stop("Serie vacía: ", id, call. = FALSE)
    for (obs in observations) {
      if (!all(c("period", "value") %in% names(obs)) ||
          length(setdiff(names(obs), c("period", "value", "flag"))) ||
          !grepl(.v2_period, obs$period) ||
          (!is.null(obs$value) && (!is.numeric(obs$value) || !is.finite(obs$value))) ||
          ("flag" %in% names(obs) && (is.null(meta$origin$flag_column) || is.null(obs$flag) || !obs$flag %in% c("a", "b")))) {
        stop("Observación publicada inválida: ", id, call. = FALSE)
      }
    }
    periods <- vapply(observations, function(x) x$period, character(1))
    valid <- periods[!vapply(observations, function(x) is.null(x$value), logical(1))]
    first_valid <- if (length(valid)) valid[[1L]] else NULL
    last_valid <- if (length(valid)) tail(valid, 1L) else NULL
    if (is.unsorted(periods, strictly = TRUE) ||
        !identical(length(periods), meta$observations) ||
        !identical(periods[[1L]], meta$first_period) ||
        !identical(tail(periods, 1L), meta$last_period) ||
        !identical(length(valid), meta$valid_observations) ||
        !identical(first_valid, meta$first_valid_period) ||
        !identical(last_valid, meta$last_valid_period)) {
      stop("Cobertura publicada inconsistente: ", id, call. = FALSE)
    }
    total <- total + length(periods)
  }
  if (!identical(total, catalog$observation_count)) {
    stop("Cantidad de observaciones v2 inconsistente.", call. = FALSE)
  }
  for (source in sources) {
    entries <- Filter(function(s) identical(s$origin$source_id, source$source_id), catalog$series)
    if (!length(entries) ||
        !identical(max(vapply(entries, function(s) s$last_period, character(1))), source$last_period)) {
      stop("Cobertura de archivo original inconsistente: ", source$source_id, call. = FALSE)
    }
  }
  message("API v2 validada: ", length(ids), " series, ", total, " observaciones.")
  invisible(published)
}

ip_publish_v2 <- function(datasets, root = "api/v2",
                          updated_at = format(Sys.time(), "%Y-%m-%dT%H:%M:%SZ", tz = "UTC")) {
  concepts <- v2_concepts(datasets, yaml::read_yaml("config/analisis.yml"))
  index <- list()
  sources <- list()
  stage <- tempfile("laboral-v2-")
  dir.create(file.path(stage, "series"), recursive = TRUE)
  on.exit(unlink(stage, recursive = TRUE), add = TRUE)
  total <- 0L

  for (id in names(datasets)) {
    entry <- datasets[[id]]
    data <- entry$data
    config <- entry$config
    sources[[id]] <- list(source_id = id, title = entry$title,
      source = "Instituto Nacional de Estadísticas (Chile)",
      source_file = entry$source_file, source_url = entry$source_url,
      source_sha256 = entry$hash, build_sha256 = entry$build_sha256,
      parser_version = 6L, first_period = min(data$period), last_period = max(data$period))
    if (!is.null(config$methodology)) sources[[id]]$methodology <- config$methodology
    branches <- stats::setNames(lapply(config$indicators, function(x) x$label),
      vapply(config$indicators, function(x) x$id, character(1)))
    dims <- intersect(c(.v2_dims, "adjustment"), names(data))
    inventory <- if ("value_column" %in% names(data)) mapped_inventory(data, dims) else
      ip_series_catalogo(data, config, id)
    groups <- data |>
      dplyr::group_by(dplyr::across(dplyr::all_of(dims))) |>
      dplyr::group_nest(.key = "rows")
    inventory <- dplyr::left_join(inventory, groups, by = dims, relationship = "one-to-one")
    for (i in seq_len(nrow(inventory))) {
      meta <- as.list(inventory[i, setdiff(names(inventory), "rows"), drop = FALSE])
      series_id <- v2_id(meta)
      if (!is.null(index[[series_id]])) {
        stop("Identificador canónico duplicado: ", series_id, call. = FALSE)
      }
      concept <- concepts[[meta$indicator]]
      if (is.null(concept) || !identical(meta$unit, concept$unit)) {
        stop("Concepto o unidad inconsistente: ", series_id, call. = FALSE)
      }
      label <- v2_label(meta, concept, branches, config$dimension_labels)
      relative <- paste0("series/", series_id, ".json")
      obs <- v2_observations(inventory$rows[[i]])
      v2_write_history(file.path(stage, relative), series_id, label, obs)
      index[[series_id]] <- c(list(series_id = series_id, label = label, path = relative),
        meta[intersect(.v2_dims, names(meta))],
        list(unit = meta$unit, frequency = "rolling_quarter", adjustment = if (is.null(meta$adjustment)) "original" else meta$adjustment),
        meta[c("first_period", "last_period", "first_valid_period",
               "last_valid_period", "observations", "valid_observations")],
        list(origin = list(source_id = id, sheet = meta$source_sheet,
                           value_column = meta$value_column, flag_column = meta$note_column)))
      if (!is.null(meta$value_multiplier) && meta$value_multiplier != 1) {
        index[[series_id]]$origin$value_multiplier <- meta$value_multiplier
      }
      total <- total + length(obs)
    }
  }
  if (total != sum(vapply(datasets, function(x) nrow(x$data), integer(1)))) {
    stop("No se publicaron todas las observaciones normalizadas.", call. = FALSE)
  }
  catalog <- list(schema_version = 3L, updated_at = updated_at,
    period_definition = "central_month_of_rolling_quarter",
    flags = list(a = "Estimación poco fiable según el INE",
                 b = "Estimación no fiable según el INE"),
    flag_absent = "Sin nota de advertencia en la fuente; value=null indica ausencia de dato.",
    series_count = length(index), observation_count = total, sources_path = "sources.json",
    analysis_note = "Las comparaciones requieren series con las dimensiones correspondientes.",
    indicators = unname(concepts), series = unname(index[sort(names(index), method = "radix")]))
  writeLines(v2_json(catalog, pretty = TRUE), file.path(stage, "catalog.json"), useBytes = TRUE)
  writeLines(v2_json(list(schema_version = 1L, updated_at = updated_at,
    sources = unname(sources[sort(names(sources), method = "radix")])), pretty = TRUE),
    file.path(stage, "sources.json"), useBytes = TRUE)
  v2_validate(stage)

  # No tocar la API publicada hasta que la transformación completa sea válida.
  dir.create(file.path(root, "series"), recursive = TRUE, showWarnings = FALSE)
  next_files <- list.files(file.path(stage, "series"), pattern = "\\.json$")
  old_files <- list.files(file.path(root, "series"), pattern = "\\.json$", recursive = TRUE)
  for (file in next_files) {
    if (!file.copy(file.path(stage, "series", file), file.path(root, "series", file),
                   overwrite = TRUE)) stop("No se pudo publicar: ", file)
  }
  stale <- setdiff(old_files, next_files)
  if (length(stale)) unlink(file.path(root, "series", stale))
  if (!all(file.copy(file.path(stage, c("catalog.json", "sources.json")), root, overwrite = TRUE))) {
    stop("No se pudo publicar el catálogo o las fuentes.")
  }
  invisible(catalog)
}
