"""Write the CareCarousel breadboard wiring checklist (page 2) and the
two-page HTML that Chrome prints to PDF.

Usage: python make_checklist.py <schematic.svg> <checklist.html> <both.html>
"""
import html
import sys

E = html.escape

PARTS = [
    ("U1", "PIC16F887, 40-pin DIP (+ socket)", 1),
    ("U2", "DHT11 temperature sensor (or a 3-pin DHT11 module)", 1),
    ("U3", "ULN2003 stepper driver board", 1),
    ("U4", "IR obstacle module, FC-51 type (OUT, GND, VCC)", 1),
    ("U5", "RFID-RC522 module (MFRC522) + cards or tags", "1 + 2"),
    ("U6", "LD1117V33 3.3 V regulator, TO-220", 1),
    ("M1", "28BYJ-48 5 V stepper motor", 1),
    ("M2", "SG90 or MG90S micro servo", 1),
    ("LCD1", "16x2 LCD, HD44780", 1),
    ("KP1", "4x4 membrane keypad", 1),
    ("J1", "5 V 2 A adapter + DC jack to screw terminals", 1),
    ("J2", "PICkit 3 or 4 (6-pin header)", 1),
    ("J3", "USB-TTL adapter, CP2102 or CH340", 1),
    ("SW1, SW2", "Push buttons (reset; large HELP button)", 2),
    ("SW3", "Limit switch (or IR / Hall module), home", 1),
    ("SW4", "Reed switch + magnet (or microswitch), lid", 1),
    ("TP1", "Header pin (test point)", 1),
    ("R1, R5", "10 kΩ", 2),
    ("R13", "10 kΩ (not needed with a 3-pin DHT11 module)", 1),
    ("R2, R3", "330 Ω", 2),
    ("R4", "100 Ω", 1),
    ("R6", "220 Ω", 1),
    ("R7, R9, R11", "2.2 kΩ", 3),
    ("R8, R10, R12", "3.3 kΩ", 3),
    ("RV1", "10 kΩ potentiometer", 1),
    ("C1", "100 µF electrolytic", 1),
    ("C6", "470 µF electrolytic", 1),
    ("C7, C8", "10 µF electrolytic or tantalum", 2),
    ("C2–C5", "100 nF ceramic", 4),
    ("D2, D3", "LED, green and red", 2),
    ("F1, D1", "PTC fuse 1 A + 1N5819 diode (optional)", "1 + 1"),
    ("", "Breadboard, jumper wires (red, black, orange for 3.3 V, colours)", ""),
]

# stage: (title, note, groups, test). groups: (subheading or None, rows)
# row: (part, from, to, note)
STAGES = [
    ("Stage 1: power, 3.3 V and the PIC", None, [
        ("Rails", [
            ("Adapter +", "J1 +", "→ F1, then the + rail", "or J1 + straight to + rail"),
            ("Adapter –", "J1 –", "→ – rail", ""),
            ("D1 (optional)", "band (cathode)", "→ + rail", "plain leg to – rail"),
        ]),
        ("3.3 V strip (for the RFID reader)", [
            ("Wire", "U6 pin 3 (IN)", "→ + rail", ""),
            ("Wire", "U6 pin 1 (GND)", "→ – rail", ""),
            ("Wire", "U6 pin 2 (OUT)", "→ a free strip: the 3.3 V strip", "label it"),
            ("C7 10 µF", "+ leg at U6 pin 3", "→ – rail", ""),
            ("C8 10 µF", "+ leg at U6 pin 2", "→ – rail", "U6 needs it"),
        ]),
        ("PIC power", [
            ("Wire", "U1 pin 11 (VDD)", "→ + rail", ""),
            ("Wire", "U1 pin 12 (VSS)", "→ – rail", ""),
            ("Wire", "U1 pin 32 (VDD)", "→ + rail", ""),
            ("Wire", "U1 pin 31 (VSS)", "→ – rail", ""),
            ("C2 100 nF", "U1 pin 11", "→ U1 pin 12", "short legs"),
            ("C3 100 nF", "U1 pin 32", "→ U1 pin 31", "short legs"),
        ]),
        ("Reset", [
            ("R1 10 kΩ", "U1 pin 1", "→ + rail", ""),
            ("SW1 reset", "U1 pin 1", "→ – rail", ""),
        ]),
        ("PICkit header J2", [
            ("Wire", "J2 pin 1 (VPP)", "→ U1 pin 1", "pin 1 = PICkit arrow"),
            ("Wire", "J2 pin 2 (VDD)", "→ + rail", ""),
            ("Wire", "J2 pin 3 (GND)", "→ – rail", ""),
            ("Wire", "J2 pin 4 (PGD)", "→ U1 pin 40", ""),
            ("Wire", "J2 pin 5 (PGC)", "→ U1 pin 39", ""),
            ("—", "J2 pin 6 (LVP)", "→ nothing", ""),
        ]),
        ("LEDs", [
            ("R2 330 Ω", "U1 pin 3", "→ D2 green, long leg", "short leg to – rail"),
            ("R3 330 Ω", "U1 pin 4", "→ D3 red, long leg", "short leg to – rail"),
        ]),
        ("USB-TTL J3", [
            ("Wire", "U1 pin 25 (TX)", "→ J3 RXD", ""),
            ("Wire", "U1 pin 26 (RX)", "→ J3 TXD", ""),
            ("Wire", "J3 GND", "→ – rail", ""),
            ("—", "J3 5V", "→ nothing", "board runs on J1"),
        ]),
    ], "Before U1 goes in: the + rail reads about 5 V and the 3.3 V strip 3.2–3.4 V. "
       "Then flash hex/carecarousel_c.hex. A terminal at 9600 baud 8N1 shows "
       "RESET,POWER and READY (and EEPROM,DEFAULTS on the very first run). "
       "Ignore RFID lines until Stage 3."),
    ("Stage 2: LCD", "R4: use a plain wire instead if your LCD board already has a backlight resistor.", [
        (None, [
            ("Wire", "LCD1 pin 1 (VSS)", "→ – rail", ""),
            ("Wire", "LCD1 pin 2 (VDD)", "→ + rail", ""),
            ("Wire", "LCD1 pin 3 (V0)", "→ RV1 middle pin", ""),
            ("RV1 10 kΩ", "RV1 outer pins", "→ + rail and – rail", ""),
            ("Wire", "LCD1 pin 4 (RS)", "→ U1 pin 8", "net LCD_RS"),
            ("Wire", "LCD1 pin 5 (RW)", "→ – rail", ""),
            ("Wire", "LCD1 pin 6 (E)", "→ U1 pin 9", "net LCD_E"),
            ("—", "LCD1 pins 7–10", "→ nothing", "D0–D3 unused"),
            ("Wire", "LCD1 pin 11 (D4)", "→ U1 pin 27", ""),
            ("Wire", "LCD1 pin 12 (D5)", "→ U1 pin 28", ""),
            ("Wire", "LCD1 pin 13 (D6)", "→ U1 pin 29", ""),
            ("Wire", "LCD1 pin 14 (D7)", "→ U1 pin 30", ""),
            ("R4 100 Ω", "LCD1 pin 15 (A)", "→ + rail", ""),
            ("Wire", "LCD1 pin 16 (K)", "→ – rail", ""),
        ]),
    ], "Press SW1: CARECAROUSEL / STARTING..., then SETUP: TAP THE / CARER CARD. "
       "Turn RV1 until the text appears."),
    ("Stage 3: RFID reader", "The RC522 is a 3.3 V part. Its supply comes from the "
     "3.3 V strip only, and each PIC output reaches it through a divider "
     "(2.2 kΩ from the PIC, 3.3 kΩ to the – rail).", [
        (None, [
            ("Wire", "U5 pin 8 (3.3V)", "→ 3.3 V strip", "never the + rail"),
            ("Wire", "U5 pin 7 (RST)", "→ 3.3 V strip", "high = run"),
            ("Wire", "U5 pin 6 (GND)", "→ – rail", ""),
            ("—", "U5 pin 5 (IRQ)", "→ nothing", ""),
            ("Wire", "U5 pin 4 (MISO)", "→ U1 pin 5 (RA3)", "no divider"),
            ("R7 2.2 kΩ", "U1 pin 10 (RE2)", "→ U5 pin 1 (SDA)", ""),
            ("R8 3.3 kΩ", "U5 pin 1", "→ – rail", ""),
            ("R9 2.2 kΩ", "U1 pin 14 (RA6)", "→ U5 pin 2 (SCK)", ""),
            ("R10 3.3 kΩ", "U5 pin 2", "→ – rail", ""),
            ("R11 2.2 kΩ", "U1 pin 13 (RA7)", "→ U5 pin 3 (MOSI)", ""),
            ("R12 3.3 kΩ", "U5 pin 3", "→ – rail", ""),
        ]),
    ], "Press SW1: the terminal shows RFID,92 or RFID,91 (copies of the chip may "
       "give another number). RFID,00 or RFID,FF means no answer: check the 3.3 V "
       "strip and the dividers. Tap a card: CARER CARD SAVED / PIN IS 1234."),
    ("Stage 4: keypad", "Pin 1 is on the left with the keys facing you. "
     "Row 1 = keys 1 2 3 A, column 1 = keys 1 4 7 *.", [
        (None, [
            ("Wire", "KP1 pin 1 (row 1)", "→ U1 pin 19", "ROW1"),
            ("Wire", "KP1 pin 2 (row 2)", "→ U1 pin 20", "ROW2"),
            ("Wire", "KP1 pin 3 (row 3)", "→ U1 pin 21", "ROW3"),
            ("Wire", "KP1 pin 4 (row 4)", "→ U1 pin 22", "ROW4"),
            ("Wire", "KP1 pin 5 (col 1)", "→ U1 pin 34", "COL1"),
            ("Wire", "KP1 pin 6 (col 2)", "→ U1 pin 35", "COL2"),
            ("Wire", "KP1 pin 7 (col 3)", "→ U1 pin 36", "COL3"),
            ("Wire", "KP1 pin 8 (col 4)", "→ U1 pin 37", "COL4"),
        ]),
    ], "Tap the carer card: ENTER PIN #=OK. Type 1 2 3 4 #: the menu "
       "1 OPEN LID / 2 REFILL D EXIT appears. Press D to leave."),
    ("Stage 5: DHT11", "Grille toward you, legs down: pins 1–4 from the left; pin 3 unused.", [
        (None, [
            ("Wire", "U2 pin 1 (VCC)", "→ + rail", ""),
            ("Wire", "U2 pin 2 (DATA)", "→ U1 pin 2", ""),
            ("R13 10 kΩ", "U2 pin 2", "→ + rail", "pull-up"),
            ("Wire", "U2 pin 4 (GND)", "→ – rail", ""),
            ("C5 100 nF", "U2 pin 1", "→ U2 pin 4", ""),
        ]),
    ], "Wait 30 s, then send S: the STATUS line shows e.g. 23C. --C means no "
       "answer: check pin 2 and R13. 3-pin module: S = pin 2, no R13."),
    ("Stage 6: carousel motor and home switch", None, [
        (None, [
            ("Wire", "U3 IN1", "→ U1 pin 15", ""),
            ("Wire", "U3 IN2", "→ U1 pin 16", ""),
            ("Wire", "U3 IN3", "→ U1 pin 17", ""),
            ("Wire", "U3 IN4", "→ U1 pin 18", ""),
            ("Wire", "U3 +", "→ + rail", "own wire from J1"),
            ("Wire", "U3 –", "→ – rail", "own wire from J1"),
            ("C1 100 µF", "+ leg at U3 +", "→ stripe leg at U3 –", ""),
            ("Plug", "M1 cable", "→ U3 white socket", ""),
            ("SW3", "COM", "→ U1 pin 38", ""),
            ("SW3", "NO", "→ – rail", "pressed = at home"),
        ]),
    ], "Carer card, 1234#, then 2: HOMING... and the motor turns. Press SW3: "
       "REFILL DONE / NEXT: SLOT 1. Nothing pressed for a full turn: HOME NOT FOUND."),
    ("Stage 7: lid lock", "Servo wires: orange = signal, red = +, brown = –.", [
        (None, [
            ("R6 220 Ω", "U1 pin 23 (RC4)", "→ M2 orange", ""),
            ("Wire", "M2 red", "→ + rail", "own wire from J1"),
            ("Wire", "M2 brown", "→ – rail", ""),
            ("C6 470 µF", "+ leg at M2 red", "→ stripe leg at M2 brown", ""),
            ("SW4", "one leg", "→ U1 pin 7 (RA5)", ""),
            ("SW4", "other leg", "→ – rail", "closed = lid shut"),
            ("R5 10 kΩ", "U1 pin 7", "→ + rail", ""),
        ]),
    ], "Carer session, then 1: the servo turns and the LCD shows LID UNLOCKED. "
       "D ends the session and the log shows LID,LOCKED. Open the lid with no "
       "session: TAMPER ALARM / LID FORCED OPEN. Adjust SRV_LOCK and SRV_UNLOCK "
       "in the source until the arm latches."),
    ("Stage 8: IR sensor and HELP button", None, [
        (None, [
            ("Wire", "U4 OUT", "→ U1 pin 6 (RA4)", ""),
            ("Wire", "U4 VCC", "→ + rail", ""),
            ("Wire", "U4 GND", "→ – rail", ""),
            ("SW2 HELP", "U1 pin 33", "→ – rail", ""),
            ("C4 100 nF", "U1 pin 33", "→ – rail", "across SW2"),
        ]),
    ], "Turn U4's pot until its LED lights with a pill in the chute and goes "
       "out when the chute is empty. Hold SW2 for about 2.5 s: HELP SENT. "
       "A short press shows the next dose time."),
]

FINAL = [
    "Carer card, 1234#. Send LU, then tap a second card: the user's card.",
    "Send D,0800 and N,3 (08:00, three pills). Press D to end the session.",
    "Send T,075900,1 (Monday 07:59), then F (demo clock: 1 s = 1 min).",
    "At 08:00: green LED, TAP YOUR CARD / FOR YOUR PILLS.",
    "Tap the user's card: DISPENSING..., one slot turns, COUNTED 3 OF 3.",
]

CSS = """
@page { size: 420mm 297mm; margin: 0; }
* { box-sizing: border-box; }
body { margin: 0; font-family: "DejaVu Sans", "Segoe UI", Arial, sans-serif; color: #111; }
.page { width: 420mm; height: 297mm; overflow: hidden; position: relative;
        page-break-after: always; break-after: page; }
.page:last-child { page-break-after: auto; break-after: auto; }
.page svg { width: 420mm; height: 297mm; display: block; }
.sheet { padding: 12mm 12mm 10mm 12mm; column-count: 4; column-gap: 9mm;
         column-fill: auto; height: 283mm; font-size: 7.75pt; line-height: 1.25; }
h1 { font-size: 20pt; margin: 0 0 2mm 0; }
h2 { color: #1f4e9c; font-size: 12.5pt; margin: 3.5mm 0 1mm 0; break-after: avoid; }
h3 { font-size: 9.5pt; margin: 2mm 0 0.5mm 0; break-after: avoid; }
p.lead, p.note { color: #555; margin: 0 0 1.5mm 0; }
p.test { color: #1f4e9c; margin: 1mm 0 2mm 0; }
ul, ol { margin: 0 0 2mm 0; padding-left: 5mm; }
li { margin-bottom: 0.8mm; }
table { width: 100%; border-collapse: collapse; }
td, th { padding: 0.55mm 1mm; border-bottom: 0.25mm solid #ddd; vertical-align: top; text-align: left; }
th { border-bottom: 0.4mm solid #111; font-weight: normal; }
td.box { width: 4mm; }
td.n { color: #666; }
td.q { text-align: right; }
.grp, .keep { break-inside: avoid-column; }
h2 + p.note { break-after: avoid; }
.foot { position: absolute; right: 12mm; bottom: 6mm; color: #666; font-size: 8pt; }
"""


def stage_html(title, note, groups, test):
    h = ['<div class="stage"><div class="keep"><h2>%s</h2>' % E(title)]
    if note:
        h.append('<p class="note">%s</p>' % E(note))
    for i, (sub, rows) in enumerate(groups):
        if i:
            h.append('<div class="grp">')
        if sub:
            h.append('<h3>%s</h3>' % E(sub))
        h.append("<table>")
        for part, a, b, n in rows:
            h.append('<tr><td class="box">☐</td><td>%s</td><td>%s</td><td>%s</td>'
                     '<td class="n">%s</td></tr>' % (E(part), E(a), E(b), E(n)))
        h.append("</table></div>")
    h.append('<p class="test">Test: %s</p></div>' % E(test))
    return "\n".join(h)


def checklist_body():
    h = ['<div class="page"><div class="sheet">',
         "<h1>Breadboard wiring checklist</h1>",
         '<p class="lead">Tick each wire as you place it. "U1 pin 11" is the PIC\'s '
         'physical pin 11; "+ rail" and "– rail" are the breadboard power rails. '
         "The stages follow the build order: pass each test before the next stage.</p>",
         "<h2>Breadboard tips</h2><ul>",
         "<li>Put the PIC across the centre gap with the notch and pin 1 at the top left, like the drawing.</li>",
         "<li>Long breadboards often split each rail in the middle. Bridge the halves, and join the rails on both sides.</li>",
         "<li>Red wires for +5 V, black for ground, orange for 3.3 V, other colours for signals.</li>",
         "<li>Keep the legs of C2 and C3 short, right at the PIC power pins.</li>",
         "<li>The servo and the motor board get their own wires from J1, so their current spikes do not run through the PIC's wires.</li>",
         "<li>Wire one stage at a time and run its test before starting the next.</li>",
         "</ul><h2>Parts list</h2><table><tr><th>Ref</th><th>Part</th><th>Qty</th></tr>"]
    for ref, part, q in PARTS:
        h.append('<tr><td>%s</td><td>%s</td><td class="q">%s</td></tr>' % (E(ref), E(part), E(str(q))))
    h.append("</table>")
    for st in STAGES:
        h.append(stage_html(*st))
    h.append('<div class="stage"><h2>Final test: one whole dose</h2><ol>')
    h += ["<li>%s</li>" % E(t) for t in FINAL]
    h.append("</ol></div>")
    h.append('</div><div class="foot">CareCarousel (PIC16F887) · breadboard wiring · '
             "page 2 of 2 · matches src/c/ (C version) · rev C</div></div>")
    return "\n".join(h)


def doc(body, title):
    return ('<!DOCTYPE html><html><head><meta charset="utf-8"><title>%s</title>'
            "<style>%s</style></head><body>%s</body></html>" % (E(title), CSS, body))


def main():
    svg = open(sys.argv[1], encoding="utf-8").read()
    cl = checklist_body()
    with open(sys.argv[2], "w", encoding="utf-8") as f:
        f.write(doc(cl, "CareCarousel wiring checklist"))
    with open(sys.argv[3], "w", encoding="utf-8") as f:
        f.write(doc('<div class="page">%s</div>' % svg + cl,
                    "CareCarousel (PIC16F887): breadboard schematic and wiring checklist"))


if __name__ == "__main__":
    main()
