RSCRIPT ?= Rscript
LEGACY_V1 ?=

.PHONY: deps update test audit schedule api-v2 test-v2

deps:
	$(RSCRIPT) -e 'install.packages(c("readxl","dplyr","tidyr","purrr","stringr","tibble","jsonlite","yaml","digest"), repos="https://cloud.r-project.org")'

update:
	$(RSCRIPT) scripts/update_data.R $(LEGACY_V1)

api-v2:
	$(RSCRIPT) scripts/update_data.R --local --force

schedule:
	$(RSCRIPT) scripts/build_schedule.R

test-v2:
	$(RSCRIPT) tests/test_api_v2.R
	$(RSCRIPT) tests/test_tabulados_mapeados.R

test: test-v2
	$(RSCRIPT) scripts/build_schedule.R --check
	$(RSCRIPT) tests/test_calendario.R
	$(RSCRIPT) tests/test_indicadores_principales.R
	$(RSCRIPT) tests/test_cliente_api.R
	$(RSCRIPT) tests/test_redundancias.R

audit:
	$(RSCRIPT) scripts/auditar_redundancias.R
