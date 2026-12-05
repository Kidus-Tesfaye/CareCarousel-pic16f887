# CareCarousel: PIC16F887 Medication Dispenser

Firmware for a once-a-day pill dispenser for older adults (ELE3614
portfolio project). An 8-compartment carousel turns one slot per dose. An
IR sensor checks that the pills actually fell. A servo latch keeps the lid
locked.

The team presents and uses the **C version** (chosen on 5 Dec 2026 because
it is easier to read and explain). The firmware also exists in an assembly
version that behaves the same (same pins, register settings, LCD text and
serial log); both give the same log in the full-day simulator test:

- **C (main version)** in [`src/c/`](src/c/), for the MPLAB XC8 compiler: 13
  small `.c` files plus `carecarousel.h`, one file per part of the system.
- **Assembly (original version, kept as a reference and cross-check)** in
  [`src/carecarousel.asm`](src/carecarousel.asm), for pic-as, in the style
  of the course activity codes.

> The earlier vending-machine version of this project is kept under the git
> tag `archive/vending-machine` (`git checkout archive/vending-machine`).

## Who does what

| Person             | How they identify       | What they can do                                            |
|--------------------|-------------------------|-------------------------------------------------------------|
| Elderly user       | RFID card only          | Tap in the dose window to take the dose                     |
| Carer              | RFID card + 4-digit PIN | `1` unlock the lid · `2` refill (home the carousel) · `D` done |
| Anyone             | Big button (RB0)        | Short press: next dose time · hold about 2.5 s: HELP alert  |

During a carer session, the PC sets the dose time, the pill count, the PIN
and the cards (see [PC commands](#pc-commands)).

## Features

- Dose window: the green LED and LCD show DOSE READY for 30 minutes from the set time
- Stepper carousel (28BYJ-48 / ULN2003), 512 half-steps per slot, driven by a 2 ms Timer2 interrupt
- IR pill check after each dose: the count is logged and shown (`COUNTED 3 OF 3`); if nothing passes the beam, the device raises an alert and stays locked until a carer logs in
- A dose not taken within the window is logged as MISSED
- Servo lid latch on RC4 (Timer1 + CCP2 pulse); opening the lid without a carer session raises a tamper alert
- PIN lockout that gets longer after repeated wrong PINs, and survives a reset
- Settings, slot position and cards are stored in EEPROM with a checksum
- Write-ahead flag: a reset in the middle of a dose cannot cause a double dose
- LM35 storage temperature on AN0 (HEAT at 30 °C, COLD at 15 °C)
- Watchdog timer and 4.0 V brown-out reset; the reset cause is logged
- USART log at 9600 8N1; every line ends in `*hh`, an XOR checksum

## Hardware

| Pin       | Function                          | Pin       | Function                      |
|-----------|-----------------------------------|-----------|-------------------------------|
| RA0/AN0   | LM35 temperature                  | RB0/INT   | Big button to GND (HELP)      |
| RA1 / RA2 | Green (DOSE READY) / red (ALERT) LED | RB1-RB4 | Keypad columns C1-C4          |
| RA3       | RFID MISO                         | RB5       | Home switch (0 = at home)     |
| RA4       | IR sensor (0 = pill passing)      | RC0-RC3   | ULN2003 IN1-IN4               |
| RA5       | Lid switch (1 = open)             | RC2       | Also CCP1 PWM (alarm hum)     |
| RA6 / RA7 | RFID SCK / MOSI (via divider)     | RC4       | Servo signal (lid latch)      |
| RD0-RD3   | Keypad rows R1-R4                 | RC6 / RC7 | USART TX / RX                 |
| RD4-RD7   | LCD D4-D7 (4-bit mode)            | RE0 / RE1 | LCD RS / E                    |
| RE2       | RFID chip select (SDA pin)        |           |                               |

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
| `T,hhmmss,d`   | always          | Set the clock; `d` = 1 (Mon) to 7 (Sun)    |
| `S`            | always          | Status line                                |
| `F`            | always          | Fast demo clock on/off (1 s = 1 min)       |
| `D,hhmm`       | carer session   | Dose time                                  |
| `N,n`          | carer session   | Pills per dose (1-9)                       |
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

The assembly version (original, reference) is built with pic-as:

```bash
pic-as -mcpu=16F887 -xassembler-with-cpp src/carecarousel.asm -o carecarousel.hex
pic-as -mcpu=16F887 -xassembler-with-cpp -DSIM_CARDS=1 src/carecarousel.asm -o carecarousel_sim.hex
```

The compilers write the hex files into the folder you run them from; copy
them into `hex/` to replace the committed ones.

The automated checks (hardware stack depth, program-memory pages, and the
full-day MPLAB SIM test) were run with helper scripts that are not included
in this repository. Results on 5 Dec 2026:

| Check                                   | C build        | Assembly build |
|-----------------------------------------|----------------|----------------|
| Program memory used                     | 6,376 of 8,192 words | 4,345 of 8,192 words |
| Worst-case hardware stack               | 7 of 8 levels  | 7 of 8 levels  |
| Full-day MPLAB SIM test (30 log lines)  | all 30 match   | all 30 match   |

If the compiler cannot find the device, add
`-mdfp="<MPLAB X>/packs/Microchip/PIC16Fxxx_DFP/<version>/xc8"`.
`-mresetbits` keeps the STATUS register's watchdog flag for the reset log.
In an MPLAB X project, add the files in `src/c/`, choose XC8 and the
PIC16F887, set optimisation level 2, and add `SIM_CARDS=1` to the
preprocessor macros for the simulation build.

**Never flash `carecarousel_sim.hex` to the real device.** In that build,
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
| U2 LM35                      | dial voltage source, 0–0.5 V (0.25 V = 25 °C)         |
| U4 IR module                 | push button `U4 IR`: each press is one pill           |
| SW4 lid switch               | toggle switch, starts closed (lid shut)               |
| SW3 home switch, SW2 HELP    | push buttons (hold HELP for 2.5 s)                    |
| PORTB pull-ups               | 10 kΩ resistors, top right (the board uses the PIC's own) |
| ULN2003 board                | ULN2803 (the same Darlington driver, 8 channels)      |

The watchdog is off in the simulation (`Wdt_enabled="false"`); the hardware
build has it on.
