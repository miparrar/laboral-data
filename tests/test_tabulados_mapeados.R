source("R/indicadores_principales.R")
source("R/tabulados_mapeados.R")
source("R/api_v2.R")

# La publicación extendida conserva procedencia y no depende de v1.
catalog <- v2_read()$catalog
expected_counts <- c(ajuste_estacional = 12L, ocupados_cine = 152L,
  desocupados_cine = 24L, categoria_ciso = 171L, informalidad = 153L)
for (id in names(expected_counts)) {
  series <- Filter(function(x) identical(x$origin$source_id, id), catalog$series)
  stopifnot(length(series) == expected_counts[[id]])
}
ids <- vapply(catalog$series, function(x) x$series_id, character(1))
stopifnot(all(c("tasa_desocupacion.nacional.total.sa", "ocupados.nacional.total.cine_4",
  "desocupados.nacional.total.cine_4", "ocupados.nacional.total.ciso_asalariados_privados",
  "tasa_ocupacion_informal.nacional.total", "tasa_ocupacion_informal.metropolitana.mujer") %in% ids))
sa <- catalog$series[[match("ocupados.nacional.total.sa", ids)]]
stopifnot(identical(sa$adjustment, "sa"), is.null(sa$origin$flag_column),
          sa$origin$value_multiplier == 0.001, identical(sa$origin$value_column, "G"))
for (id in names(expected_counts)) {
  source <- yaml::read_yaml("config/fuentes.yml")$sources[[id]]
  path <- file.path("data_raw", source$file)
  if (!file.exists(path)) next
  data <- mapped_process(path, yaml::read_yaml(paste0("config/", id, ".yml")))
  stopifnot(max(data$period) >= "2026-10")
  for (meta in Filter(function(x) identical(x$origin$source_id, id), catalog$series)) {
    selected <- data
    for (dim in intersect(c(.v2_dims, "adjustment"), names(data))) {
      selected <- selected[selected[[dim]] == meta[[dim]], , drop = FALSE]
    }
    selected <- dplyr::arrange(selected, .data$period)
    history <- jsonlite::fromJSON(file.path("api/v2", meta$path), simplifyVector = FALSE)$observations
    values <- vapply(history, function(x) if (is.null(x$value)) NA_real_ else as.numeric(x$value), numeric(1))
    flags <- vapply(history, function(x) if (is.null(x$flag)) NA_character_ else x$flag, character(1))
    stopifnot(identical(vapply(history, function(x) x$period, character(1)), selected$period),
      isTRUE(all.equal(values, selected$value, tolerance = 1e-13)), identical(flags, selected$quality_code))
  }
}
message("Fuentes ampliadas verificadas contra Excel.")
