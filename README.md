# CareCarousel: PIC16F887 Medication Dispenser

Firmware for a once-a-day pill dispenser for older adults (ELE3614
portfolio project). An 8-compartment carousel turns one slot per dose. An
IR sensor checks that the pills actually fell. A servo latch keeps the lid
locked.

The team presents and uses the **C version** (chosen on 5 Dec 2026 because
it is easier to read and explain). The firmware also exists in an assembly
version that behaves the same (same pins, register settings, LCD text and
serial log); both give the same log in the full-day simulator test. The one
difference: the C board build reads a DHT11 temperature sensor, while the
assembly version (and both simulation builds) read an LM35:

- **C (main version)** in [`src/c/`](src/c/), for the MPLAB XC8 compiler: 13
  small `.c` files plus `carecarousel.h`, one file per part of the system.
- **Assembly (original version, kept as a reference and cross-check)** in
  [`src/carecarousel.asm`](src/carecarousel.asm), for pic-as, in the style
  of the course activity codes.

## Basic version (start here)

[`src/basic/basic.c`](src/basic/basic.c) is a small dispenser in one file,
built up step by step towards the full version. Step 10 does this:

**No clock needed.** There is no clock chip and no PC link, so the PIC doesn't
know the time of day. It counts from the refill instead: the **first dose
comes 1 minute after the refill**, then **one every 2 minutes** until the 6
doses are used up (`FIRST_MIN`, `EVERY_MIN` and `WINDOW_MIN` in the
code). The caretaker can restart the count with menu `4`: "first dose in N
minutes from now".

**The user.** Between doses the LCD counts down and shows the storage
temperature: `NEXT DOSE IN` / `01:45 25C LEFT 5`. When a dose is due the LCD shows `TAP YOUR CARD` and the
green LED blinks for 2 minutes (the dose window). The user taps their card:
only a registered card works (any other shows `UNKNOWN CARD`). The carousel
turns one compartment and the pills fall past the IR sensor at the bottom.
The sensor only checks that something fell (no counting): the LCD shows
`TAKE YOUR PILLS` / `PILLS DISPENSED`. If nothing passes it, the LCD shows
`NO PILLS SEEN` and the red LED stays on until the caretaker logs in. A tap between doses shows `NOT YET`
with the time left, or `DOSE ALREADY TAKEN`. No tap within a window: `DOSE
MISSED`, and the red LED stays on until the caretaker logs in. The red LED
also means no pills were seen, or the carousel needs a refill. There is no
buzzer or hum: the reminders are the LEDs and the screen.

**HELP button.** Holding the big button (RB0) for **2 seconds** calls for help:
the LCD shows `HELP CALLED` / `CARER COMING` and the red LED blinks fast until
the caretaker logs in with the PIN. A short press shows `FOR HELP, HOLD` /
`THE BUTTON 2 S`. If a dose is due at the same time, `TAP YOUR CARD` still
shows first. In the simulation a short press of SW2 is the card tap (counted
when you let go), and holding it 2 s is HELP.

**The carousel** has 6 compartments: the blank one and 5 for pills, so a
refill gives 5 doses (`COMPARTMENTS` in the code). There is **no home
switch**: the PIC remembers which compartment is over the drop hole (slot 0 =
the blank) and keeps it in the EEPROM, so it survives switching off. The
motor always turns the same way, **anticlockwise** (`CCW` in the code: if
yours turns clockwise, set it to 0). One turn of the 28BYJ-48 is 4096
half-steps, which doesn't divide by 6, so each move is 682 or 683 steps and 6
moves make exactly one turn.

**After programming the PIC** (which erases the EEPROM) it assumes the blank
compartment is over the hole: turn the carousel there by hand before the
first refill.

**Temperature.** A DHT11 on RA0 is read every 5 seconds. The 3-pin DHT11
board (`+`, `OUT`, `−`) has its pull-up on it: `OUT` straight to RA0 (pin 2).
A bare 4-pin DHT11 needs a 1k-47k resistor from its data pin to +5 V. At **30 °C or more** the LCD shows
`MEDS TOO HOT`, at **15 °C or less** `MEDS TOO COLD`, and the red LED stays on
until the temperature is back in range (`HEAT_C`, `COLD_C` in the code). To
demo it, hold the DHT11 in your hand or breathe on it for a minute. If the
DHT11 doesn't answer, the screen shows `--C` and `TEMP SENSOR` / `NOT
ANSWERING` once: menu `5` then says why (see below). The simulation has no DHT11, so it always shows `--C`.

**The caretaker** uses the keypad, not a card: type the PIN (at first `1234`)
and `#`. The menu (`1ADD 2CLR 3FILL` / `4TIM 5TST 6PIN D`):

| Key | What it does |
|-----|--------------|
| `1` | Register a new card: tap it on the reader |
| `2` | Remove every registered card (`#` to confirm) |
| `3` | Refill: the carousel turns on anticlockwise (`TURNING TO THE START...`) until the blank compartment is back over the hole; pills still left fall into the cup. Then `LOAD SLOTS 1-5`: load compartments 1-5 in order (slot 1 is the next one anticlockwise) and press `#` |
| `4` | First dose in how many minutes from now: 1 or 2 digits, then `#`. The next doses follow every 2 minutes |
| `5` | Sensor test: line 1 shows the IR sensor (`IR CLEAR`/`IR BLOCK`) live and the compartment over the hole (`SLOT 0` = the blank); line 2 reads the DHT11 every 2 s. Any key ends it |
| `6` | Change the PIN: type the new one, `#`, then again, `#`. Kept after switching off. Forgot it? Programming the PIC again erases it, and the PIN is `1234` again |
| `D` | Done (30 s without a key also ends it) |

Until the first refill the screen shows `REFILL NEEDED`. The countdown waits while the carousel is empty. A Timer2 interrupt
counts the seconds, so the countdown keeps going during motor moves and the
menu. The registered cards, the PIN, the compartment over the hole and the doses
left are kept in the PIC's EEPROM (programming the PIC erases them); after
switching on, the doses left carry on and the first dose comes 1 minute later.
**Lid:** the servo on RC4 locks the lid at power-on, unlocks it when the
caretaker logs in with the PIN (`LID UNLOCKED` / `D = LOCK + EXIT`), and
locks it again on `D` or after 30 s without a key. There is no lid switch,
so shut the lid before pressing `D`. The servo runs from the same 5 V rail as the
PIC (not 3.3 V: hobby servos need 4.8-6 V), so it moves slowly (about 1 s)
to keep its current low, and the brown-out reset is set to 2.1 V so a small
dip on the rail doesn't restart the PIC. A 470-1000 µF capacitor across the
servo's + and − helps further. If the arm goes the wrong way or not
far enough, change `SRV_LOCK` (2000) / `SRV_UNLOCK` (2500, about 45° to the left; each 100 µs is about 9°, servo range 500-2500) in
the code. No reset button (pin 1 is not used as a reset). Same
pins as the full version, so the same breadboard runs both.

**Demo (about 8 minutes):** switch on; type `1234#`; `1` and tap the user's
card; `3`, load slots 1-5, `#`; `D`. One minute later the green LED blinks:
tap the card for dose 1; tap again for `DOSE ALREADY TAKEN`. Two minutes
later take dose 2. Let dose 3 pass without a tap: when its window ends it
shows `DOSE MISSED` and the red LED stays on.

**IR sensor not seeing the pills?** Use menu `5`. Covering the sensor must show
`IR BLOCK` and light the module's own LED. If the module LED lights but the
screen stays `IR CLEAR`, check the wire from its OUT pin to RA4 (pin 6). If the
module LED doesn't light, turn its blue potentiometer until it does with a
finger about 1 cm away.

**DHT11 not answering?** Menu `5`, line 2:

| Shows | Meaning | Check |
|-------|---------|-------|
| `DHT11: 25C OK` | it works | |
| `DHT11: NO REPLY` | RA0 is high but nothing answers | `OUT` is on pin 2 (RA0), not pin 3 or another pin; `+` on +5 V |
| `DHT11: LINE LOW` | RA0 is held low | `OUT` and `−` swapped, or `OUT` touching GND; a bare 4-pin DHT11 without its pull-up |
| `DHT11: BAD BITS` / `BAD SUM` | it answers, but garbled | a long or loose data wire: keep it short and push it in firmly |

| File | What it is |
|------|------------|
| `hex/carecarousel_basic.hex` | for the board (real RFID reader) |
| `hex/carecarousel_basic_sim.hex` | simulation build: a short press of the big button (SW2) stands in for the card; hold it 2 s for HELP |
| `sim/care_carousel_basic.sim1` | SimulIDE circuit that runs the simulation build |

```bash
xc8-cc -mcpu=16F887 -O2 -o carecarousel_basic.hex src/basic/basic.c
xc8-cc -mcpu=16F887 -O2 -DSIM_CARDS=1 -o carecarousel_basic_sim.hex src/basic/basic.c
```

> The earlier vending-machine version of this project is kept under the git
> tag `archive/vending-machine` (`git checkout archive/vending-machine`).

## Who does what

| Person             | How they identify       | What they can do                                            |
|--------------------|-------------------------|-------------------------------------------------------------|
| Elderly user       | RFID card only          | Tap in the dose window to take the dose                     |
| Carer              | 4-digit PIN on the keypad (or card, then PIN) | `1` unlock the lid · `2` refill (home the carousel) · `3` set the clock · `4` set the dose time · `D` done |
| Anyone             | Big button (RB0)        | Short press: next dose time · hold about 2.5 s: HELP alert  |

The carer just types the PIN (`1234` at first) on the keypad: it is checked
on the 4th digit, no `#` needed, and `*` clears. In the menu, `3` sets the
clock and `4` the dose time: type `HHMM` (e.g. `0755`), accepted on the 4th
digit. Until the clock is set the LCD says `SET THE CLOCK` / `CARER: PIN, 3`.
In the simulation build, `#` while a dose is due stands in for the user's
card. The PIN and the cards can still be changed from the PC during a carer
session (see [PC commands](#pc-commands)).

## Features

- Dose window: the green LED and LCD show DOSE READY for 30 minutes from the set time
- Stepper carousel (28BYJ-48 / ULN2003), 512 half-steps per slot, driven by a 2 ms Timer2 interrupt
- IR pill check after each dose (the sensor sits at the bottom where the pills land; it only checks that something fell, no counting): `PILLS DISPENSED`; if nothing passes the beam, the device raises an alert and stays locked until a carer logs in
- A dose not taken within the window is logged as MISSED
- Servo lid latch on RC4 (Timer1 + CCP2 pulse); opening the lid without a carer session raises a tamper alert
- PIN lockout that gets longer after repeated wrong PINs, and survives a reset
- Settings, slot position and cards are stored in EEPROM with a checksum
- Write-ahead flag: a reset in the middle of a dose cannot cause a double dose
- DHT11 storage temperature on RA0, read every 30 s (HEAT at 30 °C, COLD at 15 °C;
  `TEMP,ERR` if the sensor stops answering). The simulation builds and the
  assembly version use an LM35 on AN0 instead
- Watchdog timer and 4.0 V brown-out reset; the reset cause is logged
- USART log at 9600 8N1; every line ends in `*hh`, an XOR checksum

## Hardware

| Pin       | Function                          | Pin       | Function                      |
|-----------|-----------------------------------|-----------|-------------------------------|
| RA0/AN0   | DHT11 data (LM35 in sim / asm)    | RB0/INT   | Big button to GND (HELP)      |
| RA1 / RA2 | Green (DOSE READY) / red (ALERT) LED | RB1-RB4 | Keypad columns C1-C4          |
| RA3       | RFID MISO                         | RB5       | Home switch (0 = at home)     |
| RA4       | IR sensor (0 = pill passing)      | RC0-RC3   | ULN2003 IN1-IN4               |
| RA5       | Lid switch (1 = open)             | RC2       | Also CCP1 PWM (alarm hum)     |
| RA6 / RA7 | RFID SCK / MOSI (via divider)     | RC4       | Servo signal (lid latch)      |
| RD0-RD3   | Keypad rows R1-R4                 | RC6 / RC7 | USART TX / RX                 |
| RD4-RD7   | LCD D4-D7 (4-bit mode)            | RE0 / RE1 | LCD RS / E                    |
| RE2       | RFID chip select (SDA pin)        |           |                               |

DHT11: pin 1 to +5 V, pin 2 (data) to RA0 with a 10 kΩ pull-up to +5 V, pin 4
to GND (a 3-pin DHT11 module has the pull-up built in).

RFID reader: RFID-RC522 (MFRC522), bit-banged SPI. The module runs on 3.3 V,
so the PIC's 5 V outputs go through resistor dividers.

Clock: 4 MHz internal oscillator (1 µs per instruction), the same as the
course activity codes.

## Schematic

![Breadboard schematic](docs/schematic.png)

The wiring checklist (parts list, eight build stages, each with a test) is in
[`docs/wiring_checklist.png`](docs/wiring_checklist.png). Both pages are also
in [`docs/breadboard_schematic.pdf`](docs/breadboard_schematic.pdf).
The pages are drawn by the scripts in [`docs/source/`](docs/source/):

```bash
python docs/source/make_schematic.py schematic.svg
python docs/source/make_checklist.py schematic.svg checklist.html both.html
```

then open `both.html` in Chrome and print it to PDF (A3 landscape).

## PC commands

Each command is one line ending in Enter (CR).

| Command        | When            | Meaning                                    |
|----------------|-----------------|--------------------------------------------|
| `S`            | always          | Status line                                |
| `F`            | always          | Fast demo clock on/off (1 s = 1 min)       |
| `D,hhmm`       | carer session   | Dose time                                  |
| `P,nnnn`       | carer session   | New PIN                                    |
| `LU` / `LC`    | carer session   | The next card tapped is a user / carer card |
| `X`            | carer session   | Remove every card                          |
| `K,U` / `K,C`  | simulation only | Tap the user / carer card                  |
| `Y,k`          | simulation only | Press keypad key `k`                       |

The first card tapped on a new device becomes the carer card. The default
PIN is `1234`.

## Repository layout

```
src/c/                       C version (XC8, main version): carecarousel.h + one .c file per part
hex/carecarousel_c.hex       C version, real board (real RFID reader)
hex/carecarousel_c_sim.hex   C version, simulation build (cards and keys from the serial port)
sim/care_carousel_c.sim1     SimulIDE 1.1.0-SR2 circuit running the C simulation build
src/carecarousel.asm         assembly version (original, reference; pic-as, course template style)
hex/carecarousel.hex         assembly version, real board
hex/carecarousel_sim.hex     assembly version, simulation build
sim/care_carousel.sim1       the same circuit running the assembly simulation build
docs/                        schematic, wiring checklist, and the scripts that draw them
```

The helper scripts used during development (build script, stack and page
checkers, the MPLAB simulator test, and the script that writes the
`.sim1` circuits) are not in this repository.

## Building

Install MPLAB X and the MPLAB XC8 compiler (v2.32 or later; tested with
v4.00 and MPLAB X v6.35), then from the repo folder build the C version
(the main version):

```bash
xc8-cc -mcpu=16F887 -O2 -mresetbits -o carecarousel_c.hex src/c/*.c
xc8-cc -mcpu=16F887 -O2 -mresetbits -DSIM_CARDS=1 -o carecarousel_c_sim.hex src/c/*.c
```

The board build reads a DHT11 on RA0. To use an LM35 on AN0 instead, add
`-DTEMP_LM35=1`. The simulation build always uses the LM35, because the
SimulIDE circuit feeds AN0 from a dial voltage.

The assembly version (original, reference) is built with pic-as:

```bash
pic-as -mcpu=16F887 -xassembler-with-cpp src/carecarousel.asm -o carecarousel.hex
pic-as -mcpu=16F887 -xassembler-with-cpp -DSIM_CARDS=1 src/carecarousel.asm -o carecarousel_sim.hex
```

The compilers write the hex files into the folder you run them from; copy
them into `hex/` to replace the committed ones.

The automated checks (hardware stack depth, program-memory pages, and the
full-day MPLAB SIM test) were run with helper scripts that are not included
in this repository. Results on 5 Dec 2026 (the C program-memory figure is
for the DHT11 board build; the stack figure was checked again after the
DHT11 change, but the full-day test ran on the simulation build, which uses
the LM35):

| Check                                   | C build        | Assembly build |
|-----------------------------------------|----------------|----------------|
| Program memory used                     | 6,603 of 8,192 words | 4,345 of 8,192 words |
| Worst-case hardware stack               | 7 of 8 levels  | 7 of 8 levels  |
| Full-day MPLAB SIM test (30 log lines)  | all 30 match   | all 30 match   |

If the compiler cannot find the device, add
`-mdfp="<MPLAB X>/packs/Microchip/PIC16Fxxx_DFP/<version>/xc8"`.
`-mresetbits` keeps the STATUS register's watchdog flag for the reset log.
In an MPLAB X project, add the files in `src/c/`, choose XC8 and the
PIC16F887, set optimisation level 2, and add `SIM_CARDS=1` to the
preprocessor macros for the simulation build.

**Never flash `carecarousel_c_sim.hex` or `carecarousel_sim.hex` to the real device.** In that build,
anyone with a serial cable can "tap" the carer card, so it is a back door.

The assembly program uses all four program-memory pages. The comment block
above the `CALLP0` macro in the source explains the paging rule. In the C
version the compiler handles the pages itself.

## Simulation (SimulIDE)

Open [`sim/care_carousel_c.sim1`](sim/care_carousel_c.sim1) (C version, main)
or [`sim/care_carousel.sim1`](sim/care_carousel.sim1) (assembly version,
original) in SimulIDE 1.1.0-SR2 and press the power button. The circuit loads the
simulation build from `../hex/` and reloads it each time the simulation
starts, so a rebuilt hex is picked up without editing the circuit.

SimulIDE has no RFID reader, so the simulation build takes card taps and key
presses from the serial terminal (J3): open it, turn on its CR button, and
type the commands in the table above (`K,C`, `K,U`, `Y,1` ...). In the circuit:

| Part on the board            | In the simulation                                     |
|------------------------------|-------------------------------------------------------|
| U5 RFID reader               | none: `K,U` / `K,C` from the terminal                 |
| U2 (DHT11 on the board)      | LM35 input: dial voltage, 0–0.5 V (0.25 V = 25 °C)    |
| U4 IR module                 | push button `U4 IR`: press it during a dose = pills fell |
| SW4 lid switch               | toggle switch, starts closed (lid shut)               |
| SW3 home switch, SW2 HELP    | push buttons (hold HELP for 2.5 s)                    |
| PORTB pull-ups               | 10 kΩ resistors, top right (the board uses the PIC's own) |
| ULN2003 board                | ULN2803 (the same Darlington driver, 8 channels)      |

The watchdog is off in the simulation (`Wdt_enabled="false"`); the hardware
build has it on.
