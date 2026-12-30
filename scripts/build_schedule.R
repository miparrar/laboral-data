#!/usr/bin/env Rscript
# El calendario anual vigente es la fuente única de la planificación.
# GitHub usa cron sin campo año; versionar y regenerar al cambiar de agenda.
paths <- sort(list.files("config/calendario_ene",
                        pattern = "^[0-9]{4}\\.yaml$", full.names = TRUE))
if (!length(paths)) stop("No hay calendarios ENE.", call. = FALSE)
path <- tail(paths, 1L)
cal <- yaml::read_yaml(path)
year <- as.integer(tools::file_path_sans_ext(basename(path)))
tz <- cal$zona_horaria
if (!identical(cal$anio, year) ||
    !identical(tz, "America/Santiago") ||
    !identical(cal$producto, "EMPLEO NACIONAL") ||
    length(cal$publicaciones) != 12L) {
  stop("Calendario ENE inválido: ", path, call. = FALSE)
}

dates <- vapply(cal$publicaciones, function(p) p$fecha, character(1))
hours <- vapply(cal$publicaciones, function(p) p$hora, character(1))
if (any(!grepl("^[0-9]{4}-[0-9]{2}-[0-9]{2}$", dates)) ||
    any(!grepl("^([01][0-9]|2[0-3]):[0-5][0-9]$", hours)) ||
    !identical(substr(dates, 1, 7), sprintf("%d-%02d", year, 1:12))) {
  stop("Fechas u horas ENE inválidas o desordenadas.", call. = FALSE)
}
publication <- as.POSIXct(paste(dates, hours), format = "%Y-%m-%d %H:%M",
                         tz = tz)
if (anyNA(publication) ||
    !identical(format(publication, "%Y-%m-%d %H:%M", tz = tz),
               paste(dates, hours))) {
  stop("Fecha/hora ENE inexistente.", call. = FALSE)
}
# Dejar 2 minutos para que estén disponibles los tabulados y un reintento
# tres horas después. Ambos se derivan de la hora de publicación del INE.
schedule <- unlist(lapply(seq_along(publication), function(i) {
  times <- publication[i] + c(2, 182) * 60
  minute <- format(times, "%M", tz = tz)
  day <- format(times, "%d", tz = tz)
  month <- format(times, "%m", tz = tz)
  hour <- format(times, "%H", tz = tz)
  if (length(unique(paste(minute, day, month))) == 1L) {
    cron <- sprintf("%d %s %d %d *", as.integer(minute[1]),
                    paste(as.integer(hour), collapse = ","),
                    as.integer(day[1]), as.integer(month[1]))
  } else {
    cron <- sprintf("%d %d %d %d *", as.integer(minute),
                    as.integer(hour), as.integer(day), as.integer(month))
  }
  unlist(lapply(cron, function(expr) c(
    sprintf('    - cron: "%s"', expr),
    sprintf('      timezone: "%s"', tz)
  )), use.names = FALSE)
}), use.names = FALSE)

workflow <- ".github/workflows/update-data.yml"
lines <- readLines(workflow, warn = FALSE)
begin <- which(lines == "    # BEGIN GENERATED ENE SCHEDULE")
end <- which(lines == "    # END GENERATED ENE SCHEDULE")
if (length(begin) != 1L || length(end) != 1L || begin >= end) {
  stop("No se encontró el bloque cron generado.", call. = FALSE)
}
rendered <- c(lines[seq_len(begin)], schedule, lines[seq.int(end, length(lines))])
if ("--check" %in% commandArgs(trailingOnly = TRUE)) {
  if (!identical(lines, rendered)) {
    stop("Cron desactualizado: ejecutar make schedule y versionar el workflow.",
         call. = FALSE)
  }
  message("Cron ENE validado contra ", path)
} else {
  writeLines(rendered, workflow, useBytes = TRUE)
  message("Cron ENE generado desde ", path)
}
