RSCRIPT ?= Rscript

.PHONY: deps update test audit schedule

deps:
	$(RSCRIPT) -e 'install.packages(c("readxl","dplyr","tidyr","purrr","stringr","tibble","jsonlite","yaml","digest"), repos="https://cloud.r-project.org")'

update:
	$(RSCRIPT) scripts/update_data.R

schedule:
	$(RSCRIPT) scripts/build_schedule.R

test:
	$(RSCRIPT) scripts/build_schedule.R --check
	$(RSCRIPT) tests/test_calendario.R
	$(RSCRIPT) tests/test_indicadores_principales.R
	$(RSCRIPT) tests/test_cliente_api.R
	$(RSCRIPT) tests/test_redundancias.R

audit:
	$(RSCRIPT) scripts/auditar_redundancias.R
