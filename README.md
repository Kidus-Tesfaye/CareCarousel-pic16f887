# PIC16F887 Carousel Vending Machine

Assembly firmware for an 8-slot carousel vending machine on a PIC16F887
(ELE3614 portfolio project).

## Features

- Homes the carousel at power-up using a home sensor (error shown if not found)
- Coin button on RB0/INT adds 1 credit (max 9), debounced in the ISR
- Keys 1-8 rotate the carousel to that slot and vend it (1 credit each)
- 28BYJ-48 / ULN2003 stepper driven by a non-blocking Timer2 ISR (one half-step every 2 ms)
- LM35 temperature on AN0, read every second and shown on a 16x2 LCD
- USART at 9600 baud logs coins, sales, refunds and temperature to a PC
- 10 s timeout with credit and no selection, then the credit is refunded

## Hardware

| Pin       | Function                                      |
|-----------|-----------------------------------------------|
| RB0/INT   | Coin button to GND (weak pull-up)             |
| RB1-RB4   | Keypad columns C1-C4                          |
| RB5       | Home sensor (0 = at home)                     |
| RD0-RD3   | Keypad rows R1-R4                             |
| RD4-RD7   | LCD D4-D7 (4-bit mode)                        |
| RE0 / RE1 | LCD RS / E (RW tied to GND)                   |
| RC0-RC3   | ULN2003 IN1-IN4                               |
| RC6 / RC7 | USART TX / RX                                 |
| RA0/AN0   | LM35 output                                   |
| RA1 / RA2 | Green / red LED                               |

Clock: internal 8 MHz oscillator (Fcy = 2 MHz).

## Schematic

![Breadboard schematic](docs/schematic.png)

The breadboard wiring checklist and parts list are in [`docs/wiring_checklist.png`](docs/wiring_checklist.png).
Both pages are also in [`docs/breadboard_schematic.pdf`](docs/breadboard_schematic.pdf).

## Repository layout

```
src/vending.asm          firmware source (MPASM syntax)
hex/vending_proteus.hex  build for the Proteus KEYPAD-SMALLCALC (PROTEUS_KEYPAD = 1)
hex/vending_membrane.hex build for a real 4x4 membrane keypad (PROTEUS_KEYPAD = 0)
docs/                    schematic (PDF + PNG) and wiring checklist
```

## Building

Assemble with MPASM (MPLAB X 5.35 or older) or `gpasm`.

The `PROTEUS_KEYPAD` define selects the keypad layout:

- `1` (default): Proteus KEYPAD-SMALLCALC (`7 8 9 /` on the top row)
- `0`: 4x4 membrane keypad (`1 2 3 A` on the top row)

```bash
gpasm -p16f887 src/vending.asm -o hex/vending_proteus.hex
gpasm -p16f887 -DPROTEUS_KEYPAD=0 src/vending.asm -o hex/vending_membrane.hex
```
