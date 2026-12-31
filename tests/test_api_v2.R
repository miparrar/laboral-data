source("R/indicadores_principales.R")
source("R/api_v2.R")

# Una fuente normalizada, sin archivos v1 ni dependencia del generador anterior.
data <- tibble::tibble(indicator = "tasa_desocupacion", region = "nacional",
  sex = "total", age_group = "65+", source_sheet = "65-Más", unit = "percent",
  period = c("2026-08", "2026-09", "2026-10"),
  value = c(9.80675321234567, 0, NA_real_),
  quality_code = c(NA_character_, "b", "a"),
  quality = c("sin_advertencia", "no_fiable", "sin_dato"))
entry <- list(data = data,
  config = list(indicators = list(list(id = "tasa_desocupacion",
    label = "Tasa de desocupación", unit = "percent"))),
  title = "Ejemplo", source_file = "edad.xlsx", source_url = "https://example.org/edad.xlsx",
  hash = "test", build_sha256 = "test")
root <- tempfile("v2-test-")
ip_publish_v2(list(edad = entry), root)
published <- v2_validate(root)
meta <- published$catalog$series[[1L]]
id <- "tasa_desocupacion.nacional.total.edad_65_mas"
stopifnot(identical(meta$series_id, id),
          identical(meta$origin, list(source_id = "edad", sheet = "65-Más",
            value_column = "D", flag_column = "C")))
hist <- jsonlite::fromJSON(file.path(root, meta$path), simplifyVector = FALSE)
stopifnot(identical(names(hist), c("series_id", "label", "observations")),
          identical(hist$observations[[1L]]$period, "2026-08"),
          isTRUE(all.equal(hist$observations[[1L]]$value, data$value[[1L]], tolerance = 1e-14)),
          !"flag" %in% names(hist$observations[[1L]]),
          identical(hist$observations[[2L]]$flag, "b"),
          hist$observations[[2L]]$value == 0,
          is.null(hist$observations[[3L]]$value),
          identical(hist$observations[[3L]]$flag, "a"))
stopifnot(identical(v2_id(list(indicator = "ocupados", region = "nacional",
  sex = "total", branch = "construccion")), "ocupados.nacional.total.rama_construccion"),
  identical(v2_id(list(indicator = "ocupados", region = "nacional",
    sex = "total", adjustment = "sa")), "ocupados.nacional.total.sa"))
# Reubicar el insumo no modifica la identidad.
ip_publish_v2(list(otra_fuente = entry), root)
stopifnot(identical(v2_read(root)$catalog$series[[1L]]$series_id, id))
stopifnot(inherits(try(ip_publish_v2(list(a = entry, b = entry), root),
  silent = TRUE), "try-error"))
invalid <- entry
invalid$data$quality_code[[1L]] <- "z"
stopifnot(inherits(try(ip_publish_v2(list(a = invalid), root), silent = TRUE), "try-error"))
unlink(root, recursive = TRUE)
v2_validate()
message("Pruebas de publicación directa v2 correctas.")
