"""Draw the CareCarousel breadboard schematic (page 1) as SVG.

Usage: python make_schematic.py <out.svg>

Everything is placed by hand on an A3-landscape canvas of 3360 x 2376
units (8 units per mm). Net flags (blue tags) with the same name are one
wire, so the PIC's pins do not need long wires to every part.
"""
import html
import sys

W, H = 3360, 2376
SW = 2.5
BLUE = "#1f4e9c"
RED = "#c0392b"
ORANGE = "#b35900"
GREY = "#555"
out = []


def esc(t):
    return html.escape(str(t), quote=True)


# ------------------------------------------------------------ primitives
def line(x1, y1, x2, y2, w=SW, c="#000"):
    out.append('<line x1="%g" y1="%g" x2="%g" y2="%g" stroke="%s" '
               'stroke-width="%g" stroke-linecap="round"/>' % (x1, y1, x2, y2, c, w))


def wire(*pts, w=SW, c="#000"):
    p = " ".join("%g,%g" % xy for xy in pts)
    out.append('<polyline points="%s" fill="none" stroke="%s" stroke-width="%g" '
               'stroke-linejoin="round" stroke-linecap="round"/>' % (p, c, w))


def poly(pts, fill="none", c="#000", w=SW):
    p = " ".join("%g,%g" % xy for xy in pts)
    out.append('<polygon points="%s" fill="%s" stroke="%s" stroke-width="%g" '
               'stroke-linejoin="round"/>' % (p, fill, c, w))


def text(x, y, t, size=20, anchor="start", c="#000", weight="normal"):
    out.append('<text x="%g" y="%g" font-size="%g" text-anchor="%s" fill="%s" '
               'font-weight="%s" xml:space="preserve">%s</text>' % (x, y, size, anchor, c, weight, esc(t)))


def ltext(x, y, lines, size=20, anchor="start", c="#000", gap=1.3, weight="normal"):
    for i, t in enumerate(lines):
        text(x, y + i * size * gap, t, size, anchor, c, weight)


def rect(x, y, w, h, sw=SW, c="#000", fill="none"):
    out.append('<rect x="%g" y="%g" width="%g" height="%g" fill="%s" stroke="%s" '
               'stroke-width="%g"/>' % (x, y, w, h, fill, c, sw))


def circle(x, y, r, fill="#fff", sw=SW):
    out.append('<circle cx="%g" cy="%g" r="%g" fill="%s" stroke="#000" '
               'stroke-width="%g"/>' % (x, y, r, fill, sw))


def dot(x, y):
    circle(x, y, 5.5, fill="#000", sw=0)


def nc(x, y):
    line(x - 8, y - 8, x + 8, y + 8)
    line(x - 8, y + 8, x + 8, y - 8)


# --------------------------------------------------------------- symbols
def gnd(x, y):
    line(x, y, x, y + 14)
    line(x - 15, y + 14, x + 15, y + 14)
    line(x - 9, y + 20, x + 9, y + 20)
    line(x - 3, y + 26, x + 3, y + 26)


def supply(x, y, label="+5V"):
    c = ORANGE if "3" in label else RED
    line(x, y, x, y - 16)
    line(x - 13, y - 16, x + 13, y - 16, w=3)
    text(x, y - 24, label, 18, "middle", c)


def flag(x, y, name, side="L"):
    """Net flag touching (x, y); its body points away from the wire."""
    w = 26 + len(name) * 11.3
    h = 28
    s = -1 if side == "L" else 1
    poly([(x, y), (x + s * 12, y - h / 2), (x + s * w, y - h / 2),
          (x + s * w, y + h / 2), (x + s * 12, y + h / 2)], fill="#fff", c=BLUE, w=2)
    text(x + s * (12 + (w - 12) / 2), y + 6, name, 17, "middle", BLUE)


def zigzag(a, b, fixed, horizontal):
    n, amp = 6, 9
    pts = []
    for i in range(n + 1):
        t = a + (b - a) * i / n
        o = 0 if i in (0, n) else (amp if i % 2 else -amp)
        pts.append((t, fixed + o) if horizontal else (fixed + o, t))
    wire(*pts)


def resistor(x1, y1, x2, y2, ref, val, lab="above"):
    if y1 == y2:
        m = (x1 + x2) / 2
        wire((x1, y1), (m - 30, y1))
        zigzag(m - 30, m + 30, y1, True)
        wire((m + 30, y1), (x2, y1))
        if lab == "above":
            text(m, y1 - 18, "%s %s" % (ref, val), 17, "middle")
        else:
            text(m, y1 + 34, "%s %s" % (ref, val), 17, "middle")
    else:
        m = (y1 + y2) / 2
        wire((x1, y1), (x1, m - 30))
        zigzag(m - 30, m + 30, x1, False)
        wire((x1, m + 30), (x1, y2))
        if lab == "right":
            ltext(x1 + 18, m - 4, [ref, val], 17)
        else:
            ltext(x1 - 18, m - 4, [ref, val], 17, "end")


def cap(x, y1, y2, ref, val, polar=False, lab="right"):
    """Vertical capacitor between (x, y1) and (x, y2)."""
    m = (y1 + y2) / 2
    wire((x, y1), (x, m - 5))
    wire((x, m + 5), (x, y2))
    line(x - 16, m - 5, x + 16, m - 5, w=3)
    line(x - 16, m + 5, x + 16, m + 5, w=3)
    if polar:
        text(x - 20, m - 10, "+", 17, "end")
    if lab == "right":
        ltext(x + 22, m - 2, [ref, val], 16)
    elif lab == "left":
        ltext(x - 24, m - 2, [ref, val], 16, "end")


def led(x, y1, y2, ref, colour):
    """Vertical LED, anode at the top."""
    m = (y1 + y2) / 2
    wire((x, y1), (x, m - 12))
    wire((x, m + 12), (x, y2))
    poly([(x - 14, m - 12), (x + 14, m - 12), (x, m + 12)])
    line(x - 14, m + 12, x + 14, m + 12)
    for dy in (-4, 8):
        line(x + 18, m + dy - 6, x + 32, m + dy - 18, w=2)
        poly([(x + 32, m + dy - 18), (x + 24, m + dy - 16), (x + 29, m + dy - 11)],
             fill="#000", w=1)
    ltext(x - 22, m - 2, [ref, colour], 17, "end")


def diode(x, y1, y2, ref, val):
    """Vertical diode, cathode (band) at the top."""
    m = (y1 + y2) / 2
    wire((x, y1), (x, m - 12))
    wire((x, m + 12), (x, y2))
    poly([(x - 13, m + 12), (x + 13, m + 12), (x, m - 12)])
    line(x - 13, m - 12, x + 13, m - 12)
    ltext(x + 20, m - 2, [ref, val], 16)


def push(x1, x2, y, label):
    """Horizontal push button (normally open)."""
    m = (x1 + x2) / 2
    wire((x1, y), (m - 24, y))
    wire((m + 24, y), (x2, y))
    circle(m - 22, y, 5)
    circle(m + 22, y, 5)
    line(m - 30, y - 16, m + 30, y - 16)
    line(m, y - 16, m, y - 30)
    line(m - 9, y - 30, m + 9, y - 30)
    text(m, y - 40, label, 17, "middle")


def push_v(x, y1, y2, label):
    """Vertical push button (normally open)."""
    m = (y1 + y2) / 2
    wire((x, y1), (x, m - 24))
    wire((x, m + 24), (x, y2))
    circle(x, m - 22, 5)
    circle(x, m + 22, 5)
    line(x - 16, m - 30, x - 16, m + 30)
    line(x - 16, m, x - 30, m)
    line(x - 30, m - 9, x - 30, m + 9)
    ltext(x + 16, m - 4, label, 17)


def toggle(x1, x2, y, label):
    """Horizontal switch (limit / reed), shown open."""
    m = (x1 + x2) / 2
    wire((x1, y), (m - 24, y))
    wire((m + 24, y), (x2, y))
    circle(m - 22, y, 5)
    circle(m + 22, y, 5)
    line(m - 18, y - 3, m + 22, y - 22)
    ltext(m, y - 34 - 21 * (len(label) - 1), label, 16, "middle")


def fuse(x1, x2, y, label):
    m = (x1 + x2) / 2
    wire((x1, y), (m - 24, y))
    wire((m + 24, y), (x2, y))
    rect(m - 24, y - 8, 48, 16)
    line(m - 24, y, m + 24, y, w=1.5)
    text(m, y + 34, label, 17, "middle")


def pot(x, y1, y2, wx, ref, val):
    """Vertical potentiometer; the wiper arrow comes in from x = wx."""
    m = (y1 + y2) / 2
    wire((x, y1), (x, m - 30))
    zigzag(m - 30, m + 30, x, False)
    wire((x, m + 30), (x, y2))
    line(wx, m, x - 14, m)
    poly([(x - 12, m), (x - 24, m - 6), (x - 24, m + 6)], fill="#000", w=1)
    ltext(x + 18, m - 6, [ref, val, "contrast"], 16)


def box(x, y, w, h, title, pins, title_at=None, stub=32, title_size=19):
    """A part drawn as a box. pins: (side, offset, name, number).
    Returns {name: (x, y)} at the outer end of each pin."""
    rect(x, y, w, h)
    ends = {}
    for side, off, name, num in pins:
        if side == "L":
            px, py = x, y + off
            line(px - stub, py, px, py)
            ends[name] = (px - stub, py)
            text(px + 8, py + 6, name, 17)
            if num:
                text(px - 6, py - 6, num, 13, "end")
        elif side == "R":
            px, py = x + w, y + off
            line(px, py, px + stub, py)
            ends[name] = (px + stub, py)
            text(px - 8, py + 6, name, 17, "end")
            if num:
                text(px + 6, py - 6, num, 13)
        elif side == "T":
            px, py = x + off, y
            line(px, py - stub, px, py)
            ends[name] = (px, py - stub)
            text(px, py + 22, name, 17, "middle")
            if num:
                text(px + 5, py - 8, num, 13)
        else:
            px, py = x + off, y + h
            line(px, py, px, py + stub)
            ends[name] = (px, py + stub)
            text(px, py - 10, name, 17, "middle")
            if num:
                text(px + 5, py + 18, num, 13)
    tx, ty = title_at if title_at else (x + w / 2, y + h / 2 - 12 * (len(title) - 1))
    ltext(tx, ty, title, title_size, "middle", gap=1.2)
    return ends


def heading(x, y, t):
    text(x, y, t, 20, "start", GREY, "bold")


# ================================================================ drawing
def draw():
    # ---------------------------------------------------------- U1 PIC
    PX, PY, PW = 1400, 520, 300
    left = ["MCLR/RE3", "RA0/AN0", "RA1", "RA2", "RA3", "RA4", "RA5", "RE0",
            "RE1", "RE2", "VDD", "VSS", "RA7", "RA6", "RC0", "RC1", "RC2/CCP1",
            "RC3", "RD0", "RD1"]
    right = ["RB7/PGD", "RB6/PGC", "RB5", "RB4", "RB3", "RB2", "RB1", "RB0/INT",
             "VDD ", "VSS ", "RD7", "RD6", "RD5", "RD4", "RC7/RX", "RC6/TX",
             "RC5", "RC4", "RD3", "RD2"]
    pins = [("L", 40 + 56 * i, n, str(i + 1)) for i, n in enumerate(left)]
    pins += [("R", 40 + 56 * i, n, str(40 - i)) for i, n in enumerate(right)]
    u1 = box(PX, PY, PW, 1144, ["U1", "PIC16F887", "40-pin DIP", "(pin 1 is next",
                                "to the notch)"], pins, stub=32, title_size=21)
    lflags = ["MCLR", "DHT11", "LED_G", "LED_R", "RFID_MISO", "IR_OUT", "LID_SW",
              "LCD_RS", "LCD_E", "RFID_NSS", None, None, "RFID_MOSI", "RFID_SCK",
              "IN1", "IN2", "IN3", "IN4", "ROW1", "ROW2"]
    rflags = ["PGD", "PGC", "HOME", "COL4", "COL3", "COL2", "COL1", "HELP_BTN",
              None, None, "LCD_D7", "LCD_D6", "LCD_D5", "LCD_D4", "RC7_RX",
              "RC6_TX", None, "SERVO", "ROW4", "ROW3"]
    for n, f in zip(left, lflags):
        if f:
            flag(*u1[n], f, "L")
    for n, f in zip(right, rflags):
        if f:
            flag(*u1[n], f, "R")
    # power pins with their decoupling capacitors
    (x, y11), (_, y12) = u1["VDD"], u1["VSS"]
    wire((x, y11), (1200, y11))
    wire((x, y12), (1200, y12))
    supply(1200, y11)
    gnd(1200, y12)
    cap(1285, y11, y12, "", "", lab=None)
    text(1302, (y11 + y12) / 2 + 6, "C2 100 nF", 15)
    dot(1285, y11)
    dot(1285, y12)
    (x, y32), (_, y31) = u1["VDD "], u1["VSS "]
    wire((x, y32), (1900, y32))
    wire((x, y31), (1900, y31))
    supply(1900, y32)
    gnd(1900, y31)
    cap(1815, y32, y31, "", "", lab=None)
    text(1832, (y32 + y31) / 2 + 6, "C3 100 nF", 15)
    dot(1815, y32)
    dot(1815, y31)
    x, y = u1["RC5"]
    wire((x, y), (1790, y))
    circle(1800, y, 10)
    ltext(1820, y + 6, ["TP1", "ISR timing"], 16)

    # ---------------------------------------------------------- power
    heading(80, 80, "Power: 5 V for everything, 3.3 V for the RFID reader only")
    j1 = box(80, 115, 150, 140, ["J1", "5 V 2 A", "adapter"],
             [("R", 35, "+", ""), ("R", 105, "−", "")], title_at=(140, 160))
    wire(j1["+"], (330, 150))
    fuse(330, 430, 150, "F1 PTC 1 A")
    wire((430, 150), (688, 150))
    wire(j1["−"], (280, 220), (280, 290), (1060, 290))
    diode(500, 150, 290, "D1", "1N5819")
    supply(600, 150)
    cap(650, 150, 290, "C7", "10 µF", polar=True)
    u6 = box(720, 95, 170, 130, ["U6", "LD1117V33"],
             [("L", 55, "IN", "3"), ("R", 55, "OUT", "2"), ("B", 85, "GND", "1")],
             title_at=(805, 120), title_size=16)
    wire(u6["GND"], (805, 290))
    wire(u6["OUT"], (1060, 150))
    cap(960, 150, 290, "C8", "10 µF", polar=True)
    supply(1060, 150, "+3.3V")
    gnd(1060, 290)
    for p in [(500, 150), (600, 150), (650, 150), (960, 150), (500, 290),
              (650, 290), (805, 290), (960, 290)]:
        dot(*p)
    ltext(80, 340, ["F1, D1: optional reverse-plug protection.",
                    "LD1117V33 pins: 1 GND, 2 OUT, 3 IN. Check the pinout of your regulator."],
          15, c=GREY)

    # ---------------------------------------------------------- reset + ICSP
    heading(80, 430, "Reset and programming")
    j2 = box(520, 450, 560, 80, ["J2 ICSP header (PICkit 3 / 4)"],
             [("B", 50, "VPP", "1"), ("B", 140, "VDD", "2"), ("B", 230, "GND", "3"),
              ("B", 320, "PGD", "4"), ("B", 410, "PGC", "5"), ("B", 500, "LVP", "6")],
             title_at=(800, 482))
    wire(j2["VPP"], (570, 690), (330, 690))
    wire((570, 690), (640, 690))
    flag(640, 690, "MCLR", "R")
    resistor(430, 600, 430, 690, "R1", "10 kΩ", lab="left")
    supply(430, 600)
    dot(430, 690)
    dot(570, 690)
    push_v(330, 690, 790, ["SW1", "RESET"])
    gnd(330, 790)
    wire(j2["VDD"], (660, 600))
    text(660, 624, "+5V", 18, "middle", RED)
    gnd(*j2["GND"])
    wire(j2["PGD"], (840, 700), (900, 700))
    flag(900, 700, "PGD", "R")
    wire(j2["PGC"], (930, 640), (990, 640))
    flag(990, 640, "PGC", "R")
    nc(*j2["LVP"])

    # ---------------------------------------------------------- DHT11 + LEDs
    heading(80, 860, "Temperature and LEDs")
    u2 = box(260, 890, 170, 140, ["U2", "DHT11"],
             [("L", 30, "VCC", "1"), ("L", 110, "GND", "4"), ("R", 50, "NC", "3"),
              ("R", 110, "DATA", "2")],
             title_at=(322, 945))
    wire(u2["VCC"], (170, 920))
    wire(u2["GND"], (170, 1000))
    cap(170, 920, 1000, "C5", "100 nF", lab="left")
    supply(200, 920)
    dot(200, 920)
    gnd(200, 1000)
    dot(200, 1000)
    nc(*u2["NC"])
    # DATA needs a pull-up to +5 V (R13); 3-pin modules have it built in
    wire(u2["DATA"], (500, 1000))
    dot(500, 1000)
    resistor(500, 1000, 660, 1000, "R13", "10 kΩ")
    supply(660, 1000)
    wire((500, 1000), (500, 1060))
    flag(500, 1060, "DHT11", "R")
    text(80, 1120, "U2 pins 1–4 from the left, grille facing you. A 3-pin DHT11 module "
         "(S, +, −) has R13 built in.", 15, c=GREY)
    for fx, rx, lx, net, ref, rref, col in [(560, 600, 760, "LED_G", "D2", "R2", "green"),
                                            (900, 940, 1100, "LED_R", "D3", "R3", "red")]:
        flag(fx, 920, net, "L")
        wire((fx, 920), (rx, 920))
        resistor(rx, 920, rx + 100, 920, rref, "330 Ω")
        wire((rx + 100, 920), (lx, 920))
        led(lx, 920, 1020, ref, col)
        gnd(lx, 1020)

    # ---------------------------------------------------------- keypad
    heading(80, 1160, "Keypad")
    kp = [("R", 40 + 56 * i, n, str(i + 1)) for i, n in
          enumerate(["R1", "R2", "R3", "R4", "C1", "C2", "C3", "C4"])]
    k = box(160, 1190, 260, 460, ["KP1", "4×4 keypad", "", "1 2 3 A", "4 5 6 B",
                                  "7 8 9 C", "* 0 # D"], kp, title_at=(280, 1330))
    for n, f in zip(["R1", "R2", "R3", "R4", "C1", "C2", "C3", "C4"],
                    ["ROW1", "ROW2", "ROW3", "ROW4", "COL1", "COL2", "COL3", "COL4"]):
        flag(*k[n], f, "R")
    text(160, 1690, "Pin 1 is on the left with the keys facing you.", 15, c=GREY)

    # ---------------------------------------------------------- stepper
    heading(80, 1760, "Carousel motor")
    u3 = box(520, 1820, 230, 300, ["U3", "ULN2003", "driver board"],
             [("L", 50, "IN1", ""), ("L", 100, "IN2", ""), ("L", 150, "IN3", ""),
              ("L", 200, "IN4", ""), ("T", 115, "+", ""), ("B", 115, "−", ""),
              ("R", 150, "motor", "")], title_at=(625, 1915))
    for n in ("IN1", "IN2", "IN3", "IN4"):
        flag(*u3[n], n, "L")
    wire(u3["+"], (635, 1770), (370, 1770))
    supply(635, 1770)
    dot(635, 1770)
    cap(370, 1770, 1830, "C1", "100 µF", polar=True)
    gnd(370, 1830)
    gnd(*u3["−"])
    wire(u3["motor"], (880, 1970))
    text(830, 1958, "5-wire plug", 14, "middle", GREY)
    box(880, 1910, 190, 120, ["M1", "28BYJ-48", "stepper"], [])
    ltext(80, 2220, ["U3 gets its own + and − wires from J1, so motor current stays",
                     "off the PIC's wires. IN3 also carries the alarm hum",
                     "(CCP1 PWM, 500 Hz) while the motor is stopped."], 15, c=GREY)

    # ---------------------------------------------------------- USB-TTL
    heading(1330, 1770, "PC link")
    j3 = box(1350, 1800, 260, 200, ["J3", "USB-TTL", "CP2102 /", "CH340"],
             [("L", 40, "TXD", ""), ("L", 90, "RXD", ""), ("L", 140, "GND", ""),
              ("L", 190, "5V", "")], title_at=(1520, 1850))
    flag(*j3["TXD"], "RC7_RX", "L")
    flag(*j3["RXD"], "RC6_TX", "L")
    wire(j3["GND"], (1290, 1940))
    gnd(1290, 1940)
    nc(*j3["5V"])
    ltext(1330, 2060, ["9600 baud, 8N1. TXD of the adapter goes to RX of the PIC."],
          15, c=GREY)

    # ---------------------------------------------------------- RFID
    dx = 40
    heading(1960 + dx, 80, "RFID reader (a 3.3 V part)")
    u5 = box(2480 + dx, 130, 230, 560, ["U5", "RFID-RC522", "(MFRC522)"],
             [("L", 50, "SDA", "1"), ("L", 160, "SCK", "2"), ("L", 270, "MOSI", "3"),
              ("L", 380, "MISO", "4"), ("R", 100, "IRQ", "5"), ("R", 220, "GND", "6"),
              ("R", 340, "RST", "7"), ("R", 460, "3.3V", "8")],
             title_at=(2610 + dx, 370))
    for pin, net, rt, rb in [("SDA", "RFID_NSS", "R7", "R8"),
                             ("SCK", "RFID_SCK", "R9", "R10"),
                             ("MOSI", "RFID_MOSI", "R11", "R12")]:
        px, py = u5[pin]
        flag(2010 + dx, py, net, "L")
        wire((2010 + dx, py), (2040 + dx, py))
        resistor(2040 + dx, py, 2160 + dx, py, rt, "2.2 kΩ")
        wire((2160 + dx, py), (px, py))
        resistor(2260 + dx, py, 2260 + dx, py + 70, rb, "3.3 kΩ", lab="right")
        gnd(2260 + dx, py + 70)
        dot(2260 + dx, py)
    px, py = u5["MISO"]
    wire((px, py), (2010 + dx, py))
    flag(2010 + dx, py, "RFID_MISO", "L")
    ltext(2040 + dx, py + 34, ["3.3 V straight in: RA3 is a TTL input", "(above 2.0 V reads as 1)"],
          15, c=GREY)
    nc(*u5["IRQ"])
    gnd(*u5["GND"])
    (rx, ry), (vx, vy) = u5["RST"], u5["3.3V"]
    wire((rx, ry), (rx + 48, ry), (vx + 48, vy), (vx, vy))
    supply(rx + 48, ry, "+3.3V")
    dot(rx + 48, ry)
    text(rx + 56, (ry + vy) / 2 + 6, "RST high = run", 14, c=GREY)
    ltext(2000 + dx, 740, ["Dividers: 5 V × 3.3 / (2.2 + 3.3) = 3.0 V at the reader."],
          15, c=GREY)

    # ---------------------------------------------------------- lid lock
    heading(1960 + dx, 800, "Lid lock")
    m2 = box(2480 + dx, 820, 300, 200, ["M2 servo", "SG90 /", "MG90S"],
             [("L", 40, "signal (orange)", ""), ("L", 100, "+5V (red)", ""),
              ("L", 160, "GND (brown)", "")], title_at=(2710 + dx, 900))
    sx, sy = m2["signal (orange)"]
    flag(2010 + dx, sy, "SERVO", "L")
    wire((2010 + dx, sy), (2040 + dx, sy))
    resistor(2040 + dx, sy, 2160 + dx, sy, "R6", "220 Ω")
    wire((2160 + dx, sy), (sx, sy))
    (px, py), (gx, gy) = m2["+5V (red)"], m2["GND (brown)"]
    wire((px, py), (2290 + dx, py))
    wire((gx, gy), (2290 + dx, gy))
    supply(2290 + dx, py)
    gnd(2290 + dx, gy)
    cap(2350 + dx, py, gy, "", "", polar=True, lab=None)
    text(2372 + dx, (py + gy) / 2 + 6, "C6 470 µF", 15)
    dot(2350 + dx, py)
    dot(2350 + dx, gy)
    ly = 1110
    flag(2010 + dx, ly, "LID_SW", "L")
    wire((2010 + dx, ly), (2200 + dx, ly))
    dot(2120 + dx, ly)
    resistor(2120 + dx, ly - 80, 2120 + dx, ly, "R5", "10 kΩ", lab="left")
    supply(2120 + dx, ly - 80)
    toggle(2200 + dx, 2320 + dx, ly, ["SW4 lid switch", "(reed + magnet)"])
    gnd(2320 + dx, ly)
    ltext(1960 + dx, 1170, ["Lid shut: the magnet closes SW4, RA5 = 0. A cut wire reads 1",
                            "(lid open), so a fault sounds the tamper alarm."], 15, c=GREY)

    # ---------------------------------------------------------- inputs
    heading(1960 + dx, 1250, "IR pill sensor and buttons")
    u4 = box(2240 + dx, 1270, 200, 120, ["U4 IR module", "(FC-51 type)"],
             [("L", 30, "OUT", ""), ("R", 45, "VCC", ""), ("R", 95, "GND", "")],
             title_at=(2320 + dx, 1335), title_size=17)
    flag(2010 + dx, u4["OUT"][1], "IR_OUT", "L")
    wire((2010 + dx, u4["OUT"][1]), u4["OUT"])
    vx, vy = u4["VCC"]
    wire((vx, vy), (vx + 36, vy))
    supply(vx + 36, vy)
    gx, gy = u4["GND"]
    wire((gx, gy), (gx + 36, gy))
    gnd(gx + 36, gy)
    text(2010 + dx, 1335, "OUT = 0 while a pill", 15, c=GREY)
    text(2010 + dx, 1355, "passes (check yours)", 15, c=GREY)
    hy = 1460
    flag(2010 + dx, hy, "HOME", "L")
    wire((2010 + dx, hy), (2100 + dx, hy))
    toggle(2100 + dx, 2220 + dx, hy, ["SW3 home limit switch"])
    wire((2220 + dx, hy), (2240 + dx, hy))
    gnd(2240 + dx, hy)
    by = 1560
    flag(2010 + dx, by, "HELP_BTN", "L")
    wire((2010 + dx, by), (2100 + dx, by))
    dot(2070 + dx, by)
    push(2100 + dx, 2220 + dx, by, "SW2 HELP (big button)")
    wire((2220 + dx, by), (2240 + dx, by))
    gnd(2240 + dx, by)
    cap(2070 + dx, by, by + 70, "C4", "100 nF")
    gnd(2070 + dx, by + 70)

    # ---------------------------------------------------------- LCD
    lcd = box(2800, 1290, 220, 480, ["LCD1", "16×2", "HD44780"],
              [("L", 40 + 56 * i, n, num) for i, (n, num) in enumerate(
                  [("D7", "14"), ("D6", "13"), ("D5", "12"), ("D4", "11"),
                   ("D3", "10"), ("D2", "9"), ("D1", "8"), ("D0", "7")])] +
              [("R", 40, "A", "15"), ("R", 96, "K", "16"), ("R", 152, "VDD", "2"),
               ("R", 208, "VSS", "1"), ("R", 270, "V0", "3"), ("R", 320, "RW", "5"),
               ("R", 376, "RS", "4"), ("R", 432, "E", "6")], title_at=(2910, 1500))
    for n in ("D7", "D6", "D5", "D4"):
        flag(*lcd[n], "LCD_" + n, "L")
    for n in ("D3", "D2", "D1", "D0"):
        nc(*lcd[n])
    ax, ay = lcd["A"]
    resistor(ax, ay, ax + 100, ay, "R4", "100 Ω")
    wire((ax + 100, ay), (ax + 140, ay))
    supply(ax + 140, ay)
    for n in ("K", "VSS", "RW"):
        x, y = lcd[n]
        wire((x, y), (x + 40, y))
        gnd(x + 40, y)
    x, y = lcd["VDD"]
    wire((x, y), (x + 140, y))
    supply(x + 140, y)
    x, y = lcd["V0"]
    wire((x, y), (x + 120, y))
    pot(x + 170, y - 50, y + 50, x + 120, "RV1", "10 kΩ")
    supply(x + 170, y - 50)
    gnd(x + 170, y + 50)
    flag(*lcd["RS"], "LCD_RS", "R")
    flag(*lcd["E"], "LCD_E", "R")
    text(2700, 1830, "R4: use a plain wire if your LCD board already has a backlight resistor.",
         15, c=GREY)

    # ---------------------------------------------------------- notes
    nx, ny = 2930, 80
    text(nx, ny, "How to read this", 22, weight="bold")
    notes = [
        "• Every +5V symbol goes to the + rail and every",
        "  ground symbol to the − rail.",
        "• +3.3V (orange) is a separate strip fed by U6.",
        "  Only the RFID reader uses it. Never put 5 V on it.",
        "• Blue flags with the same name are joined by one",
        "  wire, e.g. ROW1: U1 pin 19 to KP1 pin 1.",
        "• Small numbers are pin numbers. × = unconnected.",
        "• Put C2 and C3 right at the PIC power pins",
        "  (11/12 and 32/31).",
        "• RB0–RB5 use the PIC's internal pull-ups.",
        "  RA0, RA4 and RA5 have none: R13 serves the",
        "  DHT11, U4 has its own and R5 serves SW4.",
        "• U3 and M2 get their own wires from J1.",
        "  All grounds are common.",
        "• J2 pin 1 (VPP) lines up with the PICkit arrow.",
        "• Flash hex/carecarousel_c.hex. Never flash the",
        "  _sim build: it lets the PC fake a card tap.",
    ]
    ltext(nx, ny + 40, notes, 17, gap=1.45)
    by = ny + 40 + len(notes) * 17 * 1.45 + 20
    text(nx, by, "Power budget (5 V, about)", 19, weight="bold")
    budget = [("M2 servo, starting / stalled", "650 mA"),
              ("M1 stepper, two coils on", "240 mA"),
              ("LCD backlight", "40 mA"),
              ("U5 RFID reader", "30 mA"),
              ("U4 IR module", "20 mA"),
              ("PIC + LEDs", "30 mA"),
              ("Worst case together", "≈ 1 A")]
    for i, (a, b) in enumerate(budget):
        yy = by + 30 + i * 25
        text(nx, yy, a, 16, weight="bold" if i == len(budget) - 1 else "normal")
        text(nx + 390, yy, b, 16, "end", weight="bold" if i == len(budget) - 1 else "normal")
    ltext(nx, by + 30 + len(budget) * 25 + 6,
          ["The 2 A adapter has room to spare. C6 at the", "servo catches its start-up spikes."],
          15, c=GREY)

    # ---------------------------------------------------------- title block
    rect(2450, 2150, 860, 180, sw=2)
    text(2475, 2200, "CareCarousel (PIC16F887): breadboard schematic", 26)
    text(2475, 2250, "ELE3614 portfolio · matches src/c/ (C version) · 5 Dec 2026 · rev C",
         17, c=GREY)
    text(2475, 2290, "rev C: DHT11 replaces the LM35. rev A (27 Nov 2026) was the vending "
         "machine (git tag archive/vending-machine).", 15, c=GREY)


def main():
    draw()
    svg = ('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 %d %d" width="%d" height="%d" '
           'font-family="Inter, \'Segoe UI\', Arial, sans-serif">\n'
           '<rect width="100%%" height="100%%" fill="#fff"/>\n%s\n</svg>\n'
           % (W, H, W, H, "\n".join(out)))
    with open(sys.argv[1], "w", encoding="utf-8") as f:
        f.write(svg)


if __name__ == "__main__":
    main()
