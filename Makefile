RSCRIPT ?= Rscript
PYTHON ?= python3

.PHONY: deps update test audit schedule api-v2

deps:
	$(RSCRIPT) -e 'install.packages(c("readxl","dplyr","tidyr","purrr","stringr","tibble","jsonlite","yaml","digest"), repos="https://cloud.r-project.org")'

update:
	$(RSCRIPT) scripts/update_data.R
	$(MAKE) api-v2

api-v2:
	$(PYTHON) scripts/build_api_v2.py

schedule:
	$(RSCRIPT) scripts/build_schedule.R

test:
	$(PYTHON) -m unittest discover -s tests -p 'test_api_v2.py'
	$(PYTHON) scripts/build_api_v2.py --check
	$(RSCRIPT) scripts/build_schedule.R --check
	$(RSCRIPT) tests/test_calendario.R
	$(RSCRIPT) tests/test_indicadores_principales.R
	$(RSCRIPT) tests/test_cliente_api.R
	$(RSCRIPT) tests/test_redundancias.R

audit:
	$(RSCRIPT) scripts/auditar_redundancias.R
