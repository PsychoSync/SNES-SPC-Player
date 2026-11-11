CC = cc
CFLAGS = -O2 -Wall -fobjc-exceptions
FRAMEWORKS = -framework Cocoa
APP = build/ROMBankBuilder.app
SOURCES = Layout Song ROMGenerator BankStore BankBoxView MainController main
OBJECTS = $(addprefix build/,$(addsuffix .o,$(SOURCES)))
LIBOBJECTS = build/Layout.o build/Song.o build/ROMGenerator.o build/BankStore.o

all: $(APP)/Contents/MacOS/ROMBankBuilder $(APP)/Contents/Info.plist

build/%.o: src/%.m $(wildcard src/*.h)
	@mkdir -p build
	$(CC) $(CFLAGS) -c $< -o $@

$(APP)/Contents/MacOS/ROMBankBuilder: $(OBJECTS)
	@mkdir -p $(APP)/Contents/MacOS
	$(CC) $(OBJECTS) $(FRAMEWORKS) -o $@

$(APP)/Contents/Info.plist: Info.plist
	@mkdir -p $(APP)/Contents
	cp Info.plist $@

test: build/selftest
	./build/selftest

build/selftest: tests/selftest.m $(LIBOBJECTS)
	$(CC) $(CFLAGS) -Isrc tests/selftest.m $(LIBOBJECTS) $(FRAMEWORKS) -o $@

clean:
	rm -rf build

.PHONY: all test clean
