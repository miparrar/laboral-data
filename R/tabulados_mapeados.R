# Lectura declarativa de hojas/columnas: conserva la identidad, el origen y la unidad.
mapped_normalize <- function(x) stringr::str_squish(as.character(x))

mapped_process <- function(path, config) {
  expected <- unlist(lapply(config$groups, function(g) names(g$sheets)), use.names = FALSE)
  available <- readxl::excel_sheets(path)
  if (anyDuplicated(expected) || !setequal(available[-1L], expected)) {
    stop("Inventario de hojas distinto al mapa: ", basename(path), call. = FALSE)
  }
  specs <- stats::setNames(config$indicators, vapply(config$indicators, function(x) x$id, character(1)))
  result <- purrr::map_dfr(config$groups, function(g) {
    purrr::imap_dfr(g$sheets, function(sheet_dim, sheet) {
      end_col <- max(vapply(g$columns, function(x) as.integer(x$value_column), integer(1)))
      raw <- readxl::read_excel(path, sheet = sheet,
        range = readxl::cell_limits(c(g$header_row, 1L), c(NA, end_col)),
        col_names = FALSE, col_types = "text", .name_repair = "minimal")
      if (!identical(mapped_normalize(unlist(raw[1L, 1:2], use.names = FALSE)), c("Año", "Trimestre"))) {
        stop("Encabezado temporal inesperado: ", sheet, call. = FALSE)
      }
      # Las notas y pies no son observaciones; el año identifica las filas de datos.
      first_data <- 8L - g$header_row + 1L
      values <- raw[seq.int(first_data, nrow(raw)), , drop = FALSE]
      values <- values[!is.na(values[[1L]]) & grepl("^[0-9]{4}(\\.0+)?$", values[[1L]]), , drop = FALSE]
      if (!nrow(values)) stop("Hoja sin períodos: ", sheet)
      periods <- ip_period(values[[1L]], values[[2L]])
      if (anyDuplicated(periods)) stop("Períodos duplicados: ", sheet)
      purrr::map_dfr(g$columns, function(col) {
        spec <- specs[[col$indicator]]
        value_col <- col$value_column
        flag_col <- col$flag_column
        h_col <- if (is.null(flag_col)) value_col else flag_col
        if (!identical(mapped_normalize(raw[[h_col]][1L]), mapped_normalize(col$header))) {
          stop("Encabezado cambiado: ", sheet, "/", ip_col_excel(h_col),
               " (", raw[[h_col]][1L], ")", call. = FALSE)
        }
        if (!is.null(g$unit_row)) {
          unit_row <- g$unit_row - g$header_row + 1L
          expected_unit <- if (!is.null(col$source_unit)) col$source_unit else
            switch(spec$unit, thousand_persons = "en miles", percent = "tasa (%)", hours = "en horas")
          if (!identical(mapped_normalize(raw[[value_col]][unit_row]), expected_unit) ||
              (!is.null(flag_col) && !identical(mapped_normalize(raw[[flag_col]][unit_row]), "nota"))) {
            stop("Unidad/nota cambiada: ", sheet, "/", ip_col_excel(value_col))
          }
        }
        flag <- if (is.null(flag_col)) rep(NA_character_, nrow(values)) else
          trimws(values[[flag_col]])
        flag[is.na(flag) | flag == ""] <- NA_character_
        if (any(!is.na(flag) & !flag %in% c("a", "b"))) stop("Flag desconocido: ", sheet)
        raw_value <- trimws(values[[value_col]])
        missing <- is.na(raw_value) | raw_value %in% c("", "-")
        value <- suppressWarnings(as.numeric(raw_value))
        if (any(!missing & !is.finite(value))) stop("Valor no numérico: ", sheet)
        value[missing] <- NA_real_
        scale <- if (is.null(col$scale)) 1 else col$scale
        tibble::tibble(period = periods, region = sheet_dim$region,
          sex = if (is.null(col$sex)) sheet_dim$sex else col$sex,
          indicator = col$indicator, unit = spec$unit, source_sheet = sheet,
          value_column = ip_col_excel(value_col),
          note_column = if (is.null(flag_col)) NA_character_ else ip_col_excel(flag_col),
          value_multiplier = scale, value = value * scale,
          education_level = col$education_level,
          occupational_status = col$occupational_status,
          occupation_group = col$occupation_group,
          adjustment = if (is.null(col$adjustment)) "original" else col$adjustment,
          quality_code = flag,
          quality = dplyr::case_when(missing ~ "sin_dato", is.na(flag) ~ "sin_advertencia",
                                    flag == "a" ~ "poco_fiable", flag == "b" ~ "no_fiable"))
      })
    })
  })
  dims <- intersect(c("indicator", "region", "sex", "education_level", "occupational_status", "occupation_group",
                      "adjustment", "period"), names(result))
  if (anyDuplicated(result[dims])) stop("Claves duplicadas en ", basename(path))
  result
}

mapped_inventory <- function(data, dims) {
  result <- data |>
    dplyr::group_by(dplyr::across(dplyr::all_of(dims))) |>
    dplyr::summarise(
      source_sheet = dplyr::first(.data$source_sheet),
      value_column = dplyr::first(.data$value_column),
      note_column = dplyr::first(.data$note_column),
      value_multiplier = dplyr::first(.data$value_multiplier),
      first_period = min(.data$period), last_period = max(.data$period),
      first_valid_period = if (all(is.na(.data$value))) NA_character_ else min(.data$period[!is.na(.data$value)]),
      last_valid_period = if (all(is.na(.data$value))) NA_character_ else max(.data$period[!is.na(.data$value)]),
      observations = dplyr::n(), valid_observations = sum(!is.na(.data$value)),
      unit = dplyr::first(.data$unit),
      origins = dplyr::n_distinct(.data$source_sheet, .data$value_column, .data$note_column, .data$value_multiplier, .data$unit),
      .groups = "drop"
    )
  if (any(result$origins != 1L)) stop("Origen ambiguo de una serie")
  dplyr::select(result, -"origins")
}

