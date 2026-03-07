EXE := deed

all: install

hooks:
	git config core.hooksPath .githooks

tidy:
	perltidy -b $(EXE).pl deed.t

readme:
	podselect $(EXE).pl > README.pod

readme-html: readme
	pod2html README.pod > README.html

install: test man
	mkdir -p $$HOME/bin && \
	cp $(EXE).pl $$HOME/bin/$(EXE) && \
	chmod 755 $$HOME/bin/$(EXE) && \
	mv $(EXE).1 $(HOME)/local/share/man/man1

man: readme
	pod2man README.pod > $(EXE).1

critique:
	perlcritic $(EXE).pl

podcheck:
	podchecker $(EXE).pl

bat:
	pl2bat $(EXE).pl

winstall: bat
	mv $(EXE).pl.bat $(HOME)/bin/ 

test:
	prove -lv deed.t

clean:
	@rm *{.tdy,~,.bak,.patch} >/dev/null 2>&1 || true
	@rm deed.t.bak >/dev/null 2>&1 || true

# eof
